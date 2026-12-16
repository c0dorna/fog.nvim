local M = {}

local iris_ok = pcall(require, 'iris.color')
if not iris_ok then
  vim.notify('fog-of-war: iris.nvim is required', vim.log.levels.ERROR)
  return setmetatable({}, {
    __index = function()
      return function() end
    end,
  })
end

local align = require('fog-of-war.align')
local config = require('fog-of-war.config')
local git = require('fog-of-war.git')
local minimap = require('fog-of-war.minimap')
local paint = require('fog-of-war.paint')
local project = require('fog-of-war.project')
local status = require('fog-of-war.status')
local view = require('fog-of-war.view')
local writers = require('fog-of-war.writers')

local api = vim.api
local GROUP = 'fog-of-war'

local active = false
local sync_timer = assert(vim.uv.new_timer())
local edit_timer = assert(vim.uv.new_timer())
local last_idle_sync = 0

---@param message string
local function say(message)
  vim.notify('fog-of-war: ' .. message)
end

---The project of the current buffer, or of the working directory.
---@return FogProject|nil
function M.current()
  local attached = view.buffers[api.nvim_get_current_buf()]
  if attached then
    return attached.project
  end
  local root = project.locate(vim.fn.getcwd())
  return root and project.get(root) or nil
end

---Compares every known worktree with its last snapshot, soon.
---@param delay? integer
function M.sync(delay)
  if not active then
    return
  end
  sync_timer:stop()
  sync_timer:start(
    delay or 100,
    0,
    vim.schedule_wrap(function()
      M.current()
      for _, p in pairs(project.all) do
        p:sync()
      end
    end)
  )
end

---Looks for changes in the current project and reports them in one line.
function M.survey()
  local p = M.current()
  if not active or not p then
    return say(active and 'not in a git worktree' or 'off, :Fog enable switches it on')
  end
  p:sync({
    done = function(ok, changes)
      if not ok then
        return
      end
      local files, ranges, total, where = 0, 0, 0, 0
      for _, change in ipairs(changes) do
        files = files + ((change.own or change.status == 'O') and 0 or 1)
        ranges = ranges + (change.ranges or 0)
      end
      for _, file in ipairs(p:fog()) do
        local count = #vim.tbl_filter(function(hunk)
          return hunk.s == align.UNSEEN
        end, file.hunks)
        total, where = total + count, where + (count > 0 and 1 or 0)
      end
      say(
        (
          files == 0 and 'no changes found'
          or ('%s changed, %s'):format(status.plural(files, 'file'), status.plural(ranges, 'new range'))
        )
          .. ('. %s in %s undiscovered in total'):format(status.plural(total, 'range'), status.plural(where, 'file'))
      )
    end,
  })
end

---@param project_changed FogProject
---@param paths string[]
local function on_marks(project_changed, paths)
  if not active then
    return
  end
  local changed = {}
  for _, path in ipairs(paths) do
    changed[path] = true
  end
  for buf, attached in pairs(view.buffers) do
    if attached.project == project_changed then
      if changed[attached.rel] and vim.o.autoread and not vim.bo[buf].modified then
        pcall(vim.cmd.checktime, buf)
      end
      view.draw(buf)
    end
  end
  minimap.render()
  if project_changed.first then
    project_changed.first = nil
    say(
      ('first visit to %s, all of it is undiscovered. :Fog! ack all if you know it already'):format(
        vim.fs.basename(project_changed.root)
      )
    )
  end
end

---Content that came from disk.
---@param buf integer
local function on_read(buf)
  local attached = view.attach(buf)
  if not attached then
    return
  end
  attached.text, attached.steps = api.nvim_buf_get_lines(buf, 0, -1, false), {}
  attached.project:observe(attached.rel, 'read', attached.text)
  -- Paints from the last snapshot right away; the sync corrects it.
  git.spawn(function()
    attached.project:load(attached.rel)
    view.draw(buf)
    view.look()
  end)
  M.sync()
end

---Content that was made here.
---@param buf integer
---@param file string
local function on_write(buf, file)
  local lines = api.nvim_buf_get_lines(buf, 0, -1, false)
  local root, rel = project.locate(file)
  if not root or not rel then
    return
  end
  local attached = view.attach(buf)
  local own = attached and attached.rel == rel and attached.project.root == root
  local from, p = own and attached.text or {}, project.get(root)
  for _, step in ipairs(own and attached.steps or {}) do
    p:observe(rel, 'write', step.lines, from, step.writing)
    from = step.lines
  end
  p:observe(rel, 'write', lines, from)
  if own then
    attached.text, attached.steps = lines, {}
  end
  M.sync()
end

local function wire()
  local group = api.nvim_create_augroup(GROUP, { clear = true })
  local function on(events, callback, pattern)
    api.nvim_create_autocmd(events, { group = group, pattern = pattern, callback = callback })
  end

  on({ 'BufReadPost', 'FileChangedShellPost' }, function(args)
    on_read(args.buf)
  end)
  on('BufNewFile', function(args)
    view.attach(args.buf)
  end)
  on('BufWritePost', function(args)
    if vim.bo[args.buf].buftype == '' then
      on_write(args.buf, args.match)
    end
  end)
  on({ 'BufDelete', 'BufWipeout', 'BufUnload' }, function(args)
    view.detach(args.buf)
  end)

  on({ 'WinScrolled', 'BufWinEnter', 'TabEnter', 'WinNew' }, view.look)
  on({ 'TextChanged', 'TextChangedI' }, function(args)
    if view.buffers[args.buf] then
      edit_timer:stop()
      edit_timer:start(
        200,
        0,
        vim.schedule_wrap(function()
          view.draw(args.buf)
          view.look()
        end)
      )
    end
  end)

  on('FocusLost', function()
    view.set_focused(false)
  end)
  on({ 'FocusGained', 'VimResume' }, function()
    view.set_focused(true)
    M.sync()
  end)
  on({ 'TermLeave', 'ShellCmdPost', 'DirChanged' }, function()
    M.sync()
  end)
  on('User', function()
    M.sync()
  end, 'FugitiveChanged')
  -- Terminals without focus reporting still get a look now and then.
  on('CursorHold', function()
    if vim.uv.now() - last_idle_sync > 5000 then
      last_idle_sync = vim.uv.now()
      M.sync()
    end
  end)

  on('ColorScheme', function()
    paint.reset()
    paint.query_terminal()
    vim.schedule(view.draw_all)
  end)
  on('OptionSet', function()
    paint.reset()
    view.draw_all()
  end, 'background')
  on('TermResponse', function(args)
    local data = args.data
    if paint.on_response(type(data) == 'table' and data.sequence or data) then
      paint.reset()
      view.draw_all()
    end
  end)

  on('VimLeavePre', function()
    -- A save nobody has weighed yet would come back as foreign next time.
    local function settled()
      for _, p in pairs(project.all) do
        if p.busy or p:unsettled() then
          return false
        end
      end
      return true
    end
    for _, p in pairs(project.all) do
      if p:unsettled() then
        p:sync()
      end
    end
    vim.wait(3000, settled, 10)
  end)
end

function M.enable()
  if active then
    return
  end
  active = true
  project.listeners = { on_marks }
  wire()
  writers.start(function()
    M.sync(50)
  end)
  paint.query_terminal()
  for _, buf in ipairs(api.nvim_list_bufs()) do
    if api.nvim_buf_is_loaded(buf) and not vim.bo[buf].modified then
      on_read(buf)
    end
  end
  M.sync(10)
end

---Stops everything. Whatever is written from here on is found as new content
---the next time the fog is enabled.
function M.disable()
  if not active then
    return
  end
  active = false
  api.nvim_create_augroup(GROUP, { clear = true })
  project.listeners = {}
  sync_timer:stop()
  edit_timer:stop()
  writers.stop()
  minimap.close()
  view.stop()
end

function M.toggle()
  local flip = active and M.disable or M.enable
  flip()
  say(active and 'on' or 'off')
end

---@param options FogConfig|nil
function M.setup(options)
  M.disable()
  config.setup(options)
  project.all = {}
  paint.reset()
  if config.options.enabled then
    M.enable()
  end
end

---Declares that what is typed in this editor from now on is new content to
---explore, for when whoever is typing is not whoever will need to know the code.
---@param on? boolean nil toggles
function M.write(on)
  local p = M.current()
  if not p then
    return say('not in a git worktree')
  end
  if on == nil then
    on = not p.writing
  end
  if on ~= p.writing then
    -- Unsaved text belongs to the side of the announcement it was typed on.
    for buf, attached in pairs(view.buffers) do
      if attached.project == p and vim.bo[buf].modified then
        table.insert(attached.steps, { lines = api.nvim_buf_get_lines(buf, 0, -1, false), writing = p.writing })
      end
    end
  end
  p.writing = on
  say(on and 'writing: what you type from now on is new to discover, until :Fog write off' or 'done writing')
  minimap.render()
end

---Toggles the overlay.
function M.minimap()
  local p = M.current()
  if not p then
    return say('not in a git worktree')
  end
  M.sync()
  minimap.toggle(p)
end

---Explains a line or a selection: its state, where it came from, what is left.
---@param opts? { range?: integer[] } defaults to the visual selection, then to the cursor
function M.status(opts)
  local buf, range = api.nvim_get_current_buf(), opts and opts.range
  if not active then
    return say('off, :Fog enable switches it on')
  elseif not view.buffers[buf] then
    return say('this buffer is not a file in a git worktree')
  end
  if not range then
    local row = api.nvim_win_get_cursor(0)[1]
    range = { row, vim.fn.mode():match('^[vV\22]') and vim.fn.line('v') or row }
    table.sort(range)
  end
  status.show(buf, range[1], range[2])
end

---Acknowledges lines: they become part of the code and lose every indicator.
---@param scope? 'hunk'|'file'|'all' defaults to the block under the cursor
---@param opts? { unseen?: boolean, range?: integer[] } `unseen` includes what was never on screen
function M.ack(scope, opts)
  opts = opts or {}
  local buf, p = api.nvim_get_current_buf(), M.current()
  if not p then
    return say('not in a git worktree')
  end
  if opts.range or scope == nil or scope == 'hunk' then
    local rows = {}
    if opts.range then
      for row = opts.range[1], opts.range[2] do
        rows[row] = true
      end
    else
      rows = view.block(buf, api.nvim_win_get_cursor(0)[1])
    end
    if not view.acknowledge(buf, rows) then
      say('nothing to acknowledge here')
    end
    return
  end

  local attached = view.buffers[buf]
  if scope == 'file' and not attached then
    return say('this buffer is not a file in a git worktree')
  end
  local done, left = p:acknowledge(scope == 'file' and attached.rel or nil, opts.unseen == true)
  say(('acknowledged %d lines%s'):format(done, left > 0 and (', %d not seen yet'):format(left) or ''))
end

---Jumps to the closest place to explore, across files. Undiscovered places
---come first; once there are none, it walks the discovered ones.
---@param direction 1|-1
function M.jump(direction)
  local p = M.current()
  if not p then
    return say('not in a git worktree')
  end
  local attached = view.buffers[api.nvim_get_current_buf()]
  local here, row = attached and attached.rel or '', api.nvim_win_get_cursor(0)[1]
  local places = { {}, {} }
  for _, file in ipairs(p:fog()) do
    for _, hunk in ipairs(file.hunks) do
      table.insert(places[hunk.s], { path = file.path, line = hunk.first })
    end
  end
  local list = #places[align.UNSEEN] > 0 and places[align.UNSEEN] or places[align.SEEN]
  if #list == 0 then
    return say('nothing left to explore')
  end
  local target
  for i = direction == 1 and 1 or #list, direction == 1 and #list or 1, direction do
    local at = list[i]
    local order = at.path == here and at.line - row or (at.path > here and 1 or -1)
    if order * direction > 0 then
      target = at
      break
    end
  end
  target = target or list[direction == 1 and 1 or #list]
  minimap.go(p.root .. '/' .. target.path, target.line)
end

function M.next()
  M.jump(1)
end

function M.prev()
  M.jump(-1)
end

---Puts the fog back, over everything or over what changed since a revision.
---Replaces the current marks, so it asks first.
---@param target string 'all' or a revision
---@param opts? { force?: boolean } `force` does not ask
function M.cover(target, opts)
  local p = M.current()
  if not p then
    return say('not in a git worktree')
  elseif not target then
    return say("cover needs 'all' or a revision")
  end
  git.spawn(function()
    p:init()
    local base
    if target == 'all' then
      base = p:empty_tree()
    else
      base = git.try(
        p.root,
        { 'rev-parse', '--verify', '--quiet', '--end-of-options', target .. '^{tree}' },
        { env = p.pin }
      )
      if not base then
        return say('unknown revision ' .. target)
      end
    end
    local question = target == 'all' and 'Every line becomes undiscovered again.'
      or ('What changed since %s becomes undiscovered, everything else becomes known.'):format(target)
    if
      not (opts and opts.force)
      and vim.fn.confirm(
          ('Cover %s?\n%s\nWhat you discovered and acknowledged there is lost for good.'):format(
            vim.fs.basename(p.root),
            question
          ),
          '&Yes\n&No',
          2
        )
        ~= 1
    then
      return say('nothing was covered')
    end
    p:sync({
      base = vim.trim(base),
      done = function(ok)
        if ok then
          say(status.plural(#p:fog(), 'file') .. ' to explore')
        end
      end,
    })
  end)
end

---Absolute path of the `fog` command, for hooks and scripts.
---@return string
function M.cli()
  return vim.fs.dirname(vim.fs.dirname(vim.fs.dirname(debug.getinfo(1, 'S').source:sub(2)))) .. '/bin/fog'
end

return M
