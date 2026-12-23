---Git plumbing, and awaiting in general. Every call reads the repository, none
---of them writes to it.
local M = {}

---The longest the editor had to wait for any of this, in milliseconds.
M.longest = 0

local since

---Starts measuring how long the editor is kept waiting. Also called after
---asking a question, as that is no work.
function M.clock()
  since = vim.uv.hrtime()
end

---Ends what `clock` started.
function M.held()
  M.longest = math.max(M.longest, (vim.uv.hrtime() - since) / 1e6)
end

---Runs `fn` off the clock: a message may wait at a prompt for as long as the
---user takes, which is no work of the plugin.
---@param fn fun(...)
function M.aside(fn, ...)
  local start = vim.uv.hrtime()
  fn(...)
  since = since and since + vim.uv.hrtime() - start
end

---@param start fun(resume: fun(...))
---@return any ...
function M.await(start)
  local co = coroutine.running()
  start(vim.schedule_wrap(function(...)
    M.clock()
    coroutine.resume(co, ...)
    M.held()
  end))
  return coroutine.yield()
end

---Runs `fn` as a coroutine that may await.
---@param fn fun()
---@param done? fun(ok: boolean, err: any)
function M.spawn(fn, done)
  coroutine.wrap(function()
    local ok, err = xpcall(fn, debug.traceback)
    if done then
      done(ok, err)
    elseif not ok then
      M.report(err)
    end
  end)()
end

---@param err any
function M.report(err)
  vim.schedule(function()
    vim.notify('fog: ' .. tostring(err), vim.log.levels.ERROR)
  end)
end

-- Looking at a repository must not set off its hooks and monitors. `disarm` deals with those that have a name.
local PREFIX = { 'git' }
for _, setting in ipairs({
  'core.hooksPath=/dev/null',
  'core.fsmonitor=false',
  'core.quotePath=false',
}) do
  vim.list_extend(PREFIX, { '-c', setting })
end

---The environment without any inherited GIT_*: Neovim started by `git commit`
---carries an index path that would redirect every call here.
local function clean_env(extra)
  local env = {}
  for key, value in pairs(vim.fn.environ()) do
    if not vim.startswith(key, 'GIT_') then
      env[key] = value
    end
  end
  env.GIT_OPTIONAL_LOCKS = '0'
  -- A missing object must not start whatever transport a remote names.
  env.GIT_NO_LAZY_FETCH = '1'
  env.LC_ALL = 'C'
  return vim.tbl_extend('force', env, extra or {})
end

---How `vim.system` wants a cleared environment, false when no form reaches
---the process. Some releases hand it to the process as given, which takes
---`KEY=value` strings, so a table loses every variable, the ones that disarm
---the configuration included. Found out by trying, once, rather than trusting
---a release number.
---@type 'table'|'list'|false|nil
local shape

---@param form 'table'|'list'
---@return boolean
local function arrives(form)
  local result = M.await(function(resume)
    local ok = pcall(vim.system, { '/bin/sh', '-c', 'printf %s "$FOG_PROBE"' }, {
      clear_env = true,
      env = form == 'table' and { FOG_PROBE = 'on' } or { 'FOG_PROBE=on' },
    }, resume)
    if not ok then
      resume({ code = -1 })
    end
  end)
  return result.code == 0 and result.stdout == 'on'
end

---@param env table<string, string>
---@return table|nil env in the form `vim.system` takes, nil when none works
local function shaped(env)
  if shape == nil then
    shape = arrives('table') and 'table' or arrives('list') and 'list' or false
  end
  if shape ~= 'list' then
    return shape and env or nil
  end
  local listed = {}
  for key, value in pairs(env) do
    listed[#listed + 1] = key .. '=' .. value
  end
  return listed
end

---Awaits a git call. Returns stdout, or nil and stderr on failure.
---@param root string
---@param args string[]
---@param opts? { env?: table, stdin?: string }
---@return string|nil stdout
---@return string|nil stderr
function M.try(root, args, opts)
  opts = opts or {}
  local env = shaped(clean_env(opts.env))
  if not env then
    -- Without its environment git would follow the repository's configuration.
    return nil, 'this Neovim cannot start git with a clean environment'
  end
  local result = M.await(function(resume)
    local command = vim.list_extend(vim.list_slice(PREFIX), args)
    local ok, err = pcall(vim.system, command, {
      cwd = root,
      clear_env = true,
      env = env,
      stdin = opts.stdin,
    }, resume)
    if not ok then
      resume({ code = -1, stderr = err })
    end
  end)
  if result.code ~= 0 then
    return nil, result.stderr
  end
  return result.stdout
end

---Like `try`, but a failure is an error.
function M.git(root, args, opts)
  local out, err = M.try(root, args, opts)
  return out or error(('git %s: %s'):format(table.concat(args, ' '), vim.trim(err or 'failed')), 0)
end

---What makes a named driver harmless, by configuration section.
local HARMLESS = {
  filter = { clean = '', smudge = '', process = '', required = 'false' },
  hook = { enabled = 'false' },
}

---Environment that switches off every filter and hook the configuration names.
---Syncs run unasked, so a repository somebody unpacked must not get to pick a
---command for them. Passed as variables because a name may hold a `=`, which
---`-c` would cut it at.
---@param root string
---@param pin table<string, string> which repository to ask
---@return table<string, string> env
function M.disarm(root, pin)
  local env, count, seen = {}, 0, {}
  local names = M.try(root, { 'config', '--name-only', '-z', '--get-regexp', '^(filter|hook)\\.' }, { env = pin }) or ''
  for key in names:gmatch('[^%z]+') do
    local driver, section = key:match('^((%a+)%..*)%.[^.]+$')
    if driver and not seen[driver] then
      seen[driver] = true
      for setting, value in pairs(HARMLESS[section]) do
        env['GIT_CONFIG_KEY_' .. count] = driver .. '.' .. setting
        env['GIT_CONFIG_VALUE_' .. count] = value
        count = count + 1
      end
    end
  end
  env.GIT_CONFIG_COUNT = tostring(count)
  return env
end

---@param text string
---@return string[]
function M.to_lines(text)
  if text == '' then
    return {}
  end
  local lines = vim.split(text, '\n', { plain = true })
  if lines[#lines] == '' then
    lines[#lines] = nil
  end
  for i, line in ipairs(lines) do
    if line:byte(-1) == 13 then
      lines[i] = line:sub(1, -2)
    end
  end
  return lines
end

---Reads blobs in two calls however many there are. Anything missing, binary or
---over `max_size` comes back as false.
---@param root string
---@param env table
---@param shas string[]
---@param max_size integer
---@return table<string, string[]|false>
function M.blobs(root, env, shas, max_size)
  local out, wanted = {}, {}
  if #shas == 0 then
    return out
  end
  local check = M.git(root, { 'cat-file', '--batch-check' }, { env = env, stdin = table.concat(shas, '\n') .. '\n' })
  for line in check:gmatch('[^\n]+') do
    local sha, kind, size = line:match('^(%x+) (%S+) ?(%d*)$')
    if sha then
      out[sha] = false
      if kind == 'blob' and tonumber(size) <= max_size then
        wanted[#wanted + 1] = sha
      end
    end
  end
  if #wanted == 0 then
    return out
  end
  local data = M.git(root, { 'cat-file', '--batch' }, { env = env, stdin = table.concat(wanted, '\n') .. '\n' })
  local pos = 1
  while pos <= #data do
    local eol = assert(data:find('\n', pos, true))
    local sha, size = data:sub(pos, eol - 1):match('^(%x+) blob (%d+)$')
    if not sha then
      pos = eol + 1
    else
      local text = data:sub(eol + 1, eol + tonumber(size))
      out[sha] = not text:sub(1, 8000):find('\0', 1, true) and M.to_lines(text)
      pos = eol + tonumber(size) + 2
    end
  end
  return out
end

---@param raw string `diff-tree -r -M -z` output
---@return { status: string, path: string, from: string, old: string, new: string, file: boolean }[]
function M.parse_raw(raw)
  local fields, out, i = vim.split(raw, '\0', { plain = true }), {}, 1
  while fields[i] and fields[i] ~= '' do
    local old_mode, mode, old, new, status = fields[i]:match('^:(%d+) (%d+) (%x+) (%x+) (%a)')
    local renamed = status == 'R' or status == 'C'
    out[#out + 1] = {
      status = status,
      from = fields[i + 1],
      path = fields[i + (renamed and 2 or 1)],
      old = old,
      new = new,
      -- Symlinks and submodules have no lines to explore.
      file = vim.startswith(status == 'D' and old_mode or mode, '100'),
    }
    i = i + (renamed and 3 or 2)
  end
  return out
end

---@class FogCommit
---@field sha string
---@field name string
---@field email string
---@field time integer
---@field summary string

---@param raw string `blame --porcelain` output
---@return table<integer, FogCommit|false> lines false when not committed yet
function M.parse_blame(raw)
  local commits, out, sha = {}, {}, nil
  for line in raw:gmatch('[^\n]+') do
    if line:byte(1) ~= 9 then
      local id, final = line:match('^(%x+) %d+ (%d+)')
      if id and #id >= 40 then
        sha = id
        commits[sha] = commits[sha] or { sha = id, summary = '', committed = not id:match('^0+$') }
        out[tonumber(final)] = sha
      elseif sha then
        commits[sha].name = line:match('^author (.*)$') or commits[sha].name
        commits[sha].email = line:match('^author%-mail <(.*)>$') or commits[sha].email
        commits[sha].time = tonumber(line:match('^author%-time (%d+)$')) or commits[sha].time
        commits[sha].summary = line:match('^summary (.*)$') or commits[sha].summary
      end
    end
  end
  for l, id in pairs(out) do
    out[l] = commits[id].committed and commits[id] or false
  end
  return out
end

return M
