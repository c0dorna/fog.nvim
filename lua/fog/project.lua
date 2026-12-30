---One directory of code and what has been seen of it.
---
---Nobody has seen a file until something is remembered about it. What is
---remembered is the state of each line next to a fingerprint of it, so the
---state can follow the line through later changes. A sync lists the directory
---and compares it with the last listing. Whatever differs is foreign, unless a
---save made in this editor explains it. Git adds authors when there is any.
local M = {}

local align = require('fog.align')
local authors = require('fog.authors')
local config = require('fog.config')
local git = require('fog.git')
local pool = require('fog.pool')
local shards = require('fog.shards')
local store = require('fog.store')
local timeline = require('fog.timeline')
local worker = require('fog.worker')

local uv = vim.uv

-- Enough to recognise a file across a handful of branches.
local MAX_VERSIONS = 6
-- New files read at once to say how much is in them. With more than that it is
-- enough to know that they are there until somebody opens one.
local FRESH = 200
local BLAME_JOBS = 4
-- Contributors of further files are looked up once those files are opened.
local BLAME_BACKGROUND = 300
-- How much is read after acknowledging files nobody opened, so that later
-- changes to them can be told line by line.
local BAKE_BYTES = 256 * 1024 * 1024
local BAKE_FLUSH = 200
-- How many acknowledgements can be taken back.
local UNDOABLE = 50
-- Nanoseconds of background work between two chances for the editor to react.
local BREATH = 8e6

---@class FogRecord
---@field gone? boolean not on disk right now
---@field versions { text: string, marks: table<integer, FogMark> }[] the last one is what is on disk

---@class FogState
---@field born? integer first visit
---@field surveyed? boolean whether the first listing is complete
---@field rules table<string, FogMark> what files without a record count as, by path or by directory/
---@field opened table<string, boolean> files with a record that would be undiscovered without it
---@field foggy table<string, table[]> hunks left in files with a record, `{ first, last, state, author|0, found|0 }`
---@field baked? boolean
---@field files? integer how many there were in the last listing
---@field acks FogAck[] the ones that can be taken back, latest last
---@field moment? number of the latest event, see `Project:moment`
---@field sweep? { t: number, prefix: string }[] acknowledgements being taken back from files nobody opened

---@class FogAck
---@field t number unique, lines acknowledged by it carry it
---@field files string[] files it changed lines of
---@field prefix? string what it said of files nobody opened, see `set_rule`, and what was said before
---@field rules? table<string, FogMark>
---@field opened? string[]
---@field unopened? integer files nobody had opened that it was about

---How far something is that happens in the background.
---@alias FogProgress { done: integer, total: integer|nil }

---@class FogProject
---@field root string
---@field flat boolean only the files directly in the root
---@field state FogState
---@field tx string|nil the announcement being written under
---@field work table<'walk'|'read'|'bake'|'sweep'|'blame', FogProgress> what is going on right now
---@field followed? { files: integer, whole: integer, cost: number } what the last `bake` came to
local Project = {}
Project.__index = Project

---@type table<string, FogProject>
M.all = {}

---Called with (project, changed_paths) whenever marks may have changed.
---@type fun(project: FogProject, paths: string[])[]
M.listeners = {}

---Where everything remembered about a directory lives.
---@param root string
---@param flat? boolean
---@return string
local function storage(root, flat)
  local name = vim.fs.basename(root):gsub('[^%w._-]', '_')
  return ('%s/worktrees/%s-%s%s'):format(
    config.options.data,
    name,
    vim.fn.sha256(root):sub(1, 12),
    flat and '.flat' or ''
  )
end

---Whether a rule for `prefix` speaks for a path.
---@param prefix string see `set_rule`
---@param path string
---@return boolean
local function speaks(prefix, path)
  return prefix == path or (prefix == '' or prefix:sub(-1) == '/') and vim.startswith(path, prefix)
end

---Hands out turns to the editor. There can be hundreds of thousands of files.
---@return fun() breathe awaits when it has been busy for too long
local function breather()
  local last = uv.hrtime()
  return function()
    if uv.hrtime() - last > BREATH then
      git.await(function(resume)
        vim.defer_fn(resume, 1)
      end)
      last = uv.hrtime()
    end
  end
end

---@param path string
---@param dir string
---@return boolean
local function inside(path, dir)
  return path == dir or vim.startswith(path, dir == '/' and dir or dir .. '/')
end

---The project around a directory, as far as one can be told: a git worktree, or
---a directory that has been a project before.
---@param dir string
---@param create? boolean take the directory itself otherwise, unless it is home or above
---@return string|nil root
function M.around(dir, create)
  dir = uv.fs_realpath(dir) or dir
  local root = uv.fs_stat(dir .. '/.git') and dir or vim.fs.root(dir, '.git')
  local parent = dir
  while not root do
    root = uv.fs_stat(storage(parent)) and parent or nil
    if parent == vim.fs.dirname(parent) then
      break
    end
    parent = vim.fs.dirname(parent)
  end
  local home = uv.fs_realpath(vim.env.HOME or '/') or '/'
  return root or create and not inside(home, dir) and dir or nil
end

---@param path string
---@return string|nil root
---@return string|nil rel nil when `path` is the root itself
---@return boolean|nil flat whether the project is nothing but the directory of the file
function M.locate(path)
  -- A file that is yet to be written still has a directory to resolve.
  local dir = uv.fs_realpath(vim.fs.dirname(path))
  path = uv.fs_realpath(path) or (dir and vim.fs.joinpath(dir, vim.fs.basename(path))) or path
  if inside(path, uv.fs_realpath(config.options.data) or config.options.data) or path == '/' then
    return nil
  end
  local root = vim.fs.root(path, '.git')
  if root and inside(path, root .. '/.git') then
    return nil
  end
  dir = vim.fs.dirname(path)
  local cwd, flat = uv.fs_realpath(vim.fn.getcwd()), false
  root = root or M.around(dir) or cwd and inside(dir, cwd) and M.around(cwd, true) or nil
  if not root then
    root, flat = dir, true
  end
  return root, path ~= root and path:sub(root == '/' and 2 or #root + 2) or nil, flat
end

---@param root string
---@param flat? boolean
---@return FogProject
function M.get(root, flat)
  local key = root .. (flat and '//' or '')
  if not M.all[key] then
    local dir = storage(root, flat)
    vim.fn.mkdir(dir, 'p')
    uv.fs_chmod(config.options.data .. '/worktrees', 448)
    M.all[key] = setmetatable({
      root = root,
      flat = flat or false,
      dir = dir,
      state = { rules = {}, opened = {}, foggy = {}, acks = {} },
      index = shards.new(dir .. '/index', 64),
      records = shards.new(dir .. '/records', 256),
      timeline = timeline.new(dir .. '/timeline'),
      -- Records of open files that nothing has been seen of yet.
      virtual = {},
      decoded = setmetatable({}, { __mode = 'k' }),
      saves = {},
      open = {},
      blaming = {},
      own = {},
      work = {},
      -- Files per directory, next to the entries that were counted.
      sizes = {},
      -- What the next event in the timeline has to tell.
      dirty = {},
      ruled = {},
    }, Project)
    M.all[key]:reload()
  end
  return M.all[key]
end

function Project:notify(paths)
  for _, listener in ipairs(M.listeners) do
    listener(self, paths)
  end
end

---Hunks the way they are stored.
---@param record FogRecord
---@return table[]|nil
local function summary(record)
  local hunks = record.gone and {} or align.hunks(record.versions[#record.versions].marks)
  return #hunks > 0
      and vim.tbl_map(function(h)
        return { h.first, h.last, h.s, h.a or 0, h.n or 0 }
      end, hunks)
    or nil
end

---Picks up what another Neovim instance saved. Synchronous, so a change made
---right after it cannot lose somebody else's.
function Project:reload()
  local path = self.dir .. '/state'
  local stamp = store.stamp(path)
  if stamp ~= self.stamp then
    local raw, err = store.read(path, vim.mpack)
    if err then
      git.report(err)
    end
    self.stamp, self.counted = stamp, nil
    self.state = vim.tbl_extend('keep', raw or {}, { rules = {}, opened = {}, foggy = {}, acks = {} })
    -- An editor still running an older version writes hunks without when they
    -- were found, at any time, so this is checked on every read.
    for rel, hunks in pairs(self.state.foggy) do
      if vim.iter(hunks):any(function(h)
        return h[5] == nil
      end) then
        local record = self:record(rel)
        self.state.foggy[rel] = record and summary(record)
      end
    end
  end
  self.records:refresh()
  if self.index:refresh() then
    self.counted = nil
  end
end

---Writes everything changed since the last call, and what happened to the
---timeline.
---@param kind? string what to call it there, nil leaves it for the next event
---@param now? integer
---@param info? { c?: integer, l?: integer }
function Project:commit(kind, now, info)
  self.records:flush()
  if kind and now then
    self.state.moment = math.max(self.state.moment or 0, now)
  end
  store.write(self.dir .. '/state', self.state, vim.mpack)
  self.stamp, self.counted = store.stamp(self.dir .. '/state'), nil
  if not kind then
    return
  end
  local event = vim.tbl_extend('force', { k = kind, t = now or os.time() }, info or {})
  if kind ~= 'seen' and kind ~= 'hide' and kind ~= 'edit' and kind ~= 'blame' then
    event.u = self:unopened().count
  end
  for rel in pairs(self.dirty) do
    event.f = event.f or {}
    event.f[rel] = self.state.foggy[rel] or 0
  end
  for prefix in pairs(self.ruled) do
    event.r = event.r or {}
    event.r[prefix] = self.state.rules[prefix] or 0
  end
  self.dirty, self.ruled = {}, {}
  self.timeline:append(event)
end

---What a file nobody opened counts as.
---@param rel string
---@return FogMark
function Project:rule(rel)
  local rules = self.state.rules
  while not rules[rel] and rel ~= '' do
    rel = rel:match('^(.*/)[^/]+/?$') or ''
  end
  return rules[rel] or { s = align.UNSEEN, n = self.state.born }
end

---@param prefix string a file, a directory with a trailing slash, or '' for everything
---@param rule FogMark|nil
function Project:set_rule(prefix, rule)
  local rules, opened = self.state.rules, self.state.opened
  for below in pairs(rules) do
    rules[below] = (below == prefix or not speaks(prefix, below)) and rules[below] or nil
  end
  if rules[prefix] ~= rule then
    rules[prefix], self.ruled[prefix] = rule, true
  end
  for rel in pairs(rule and rule.s == align.KNOWN and opened or {}) do
    opened[rel] = not speaks(prefix, rel) and opened[rel] or nil
  end
  self.counted = nil
end

---@param rel string
---@return FogRecord|nil
function Project:record(rel)
  local item = self.records:get(rel)
  if not item then
    return self.virtual[rel]
  end
  if not self.decoded[item] then
    self.decoded[item] = {
      gone = item.g,
      versions = vim.tbl_map(function(v)
        return { text = v[1], marks = align.decode(v[2]) }
      end, item.v),
    }
  end
  return self.decoded[item]
end

---Remembers a file. `commit` has to follow.
---@param rel string
---@param record FogRecord
function Project:put(rel, record)
  local item = {
    g = record.gone,
    v = vim.tbl_map(function(v)
      return { v.text, align.encode(v.marks) }
    end, record.versions),
  }
  self.records:set(rel, item)
  self.decoded[item], self.virtual[rel] = record, nil
  local state = self.state
  if self:rule(rel).s == align.UNSEEN then
    state.opened[rel] = true
  end
  local hunks = summary(record)
  if not vim.deep_equal(hunks, state.foggy[rel]) then
    state.foggy[rel], self.dirty[rel] = hunks, true
  end
end

---@param rel string
---@return { text: string, marks: table<integer, FogMark> }|nil version the one matching what is on disk
function Project:latest(rel)
  local record = self:record(rel)
  return record and not record.gone and record.versions[#record.versions] or nil
end

---@param rel string
---@return string dir
---@return string name
local function split(rel)
  local dir, name = rel:match('^(.*/)([^/]+)$')
  return dir or '', name or rel
end

---@param entries string|nil
---@return table<string, string> stamps by name
local function parse(entries)
  local out = {}
  for name, stamp in (entries or ''):gmatch('([^%z]+)%z([^%z]+)%z') do
    out[name] = stamp
  end
  return out
end

---How many files a directory has itself. Counting all of them takes a while, so
---it is done once, where possible by the thread that listed them.
---@param dir string
---@param entries string
---@return integer
function Project:size(dir, entries)
  local known = self.sizes[dir]
  if not known or known[1] ~= entries then
    local nulls, at = 0, entries:find('\0', 1, true)
    while at do
      nulls, at = nulls + 1, entries:find('\0', at + 1, true)
    end
    known = { entries, nulls / 2 }
    self.sizes[dir] = known
  end
  return known[2]
end

---What the last listing says about a file.
---@param rel string
---@return string|nil stamp
function Project:listed(rel)
  local dir, name = split(rel)
  local entries, at = self.index:get(dir) or '', 1
  -- Searched, not parsed: this is asked for many files of large directories.
  while true do
    local first, last = entries:find(name .. '\0', at, true)
    if not first then
      return nil
    elseif first == 1 or entries:byte(first - 1) == 0 then
      return entries:match('^[^%z]+', last + 1)
    end
    at = first + 1
  end
end

---@param rel string
---@param stamp string|nil
function Project:list(rel, stamp)
  local dir, name = split(rel)
  local entries = parse(self.index:get(dir))
  if entries[name] == stamp then
    return
  end
  entries[name] = stamp
  local out = {}
  for other, value in vim.spairs(entries) do
    vim.list_extend(out, { other, value })
  end
  out[#out + 1] = ''
  self.index:set(dir, #out > 1 and table.concat(out, '\0') or nil)
  self.counted = nil
end

---Several changes to the listing at once: each directory is parsed, sorted and written once,
---however many of its files changed. One file at a time made a build's thousands of changes
---cost the square of that.
---@param stamps table<string, string|false> by path, false for a file that is gone
function Project:list_many(stamps)
  local by_dir = {}
  for rel, stamp in pairs(stamps) do
    local dir, name = split(rel)
    by_dir[dir] = by_dir[dir] or {}
    by_dir[dir][name] = stamp
  end
  for dir, names in pairs(by_dir) do
    local entries, changed = parse(self.index:get(dir)), false
    for name, stamp in pairs(names) do
      local want = stamp or nil
      if entries[name] ~= want then
        entries[name], changed = want, true
      end
    end
    if changed then
      local out = {}
      for other, value in vim.spairs(entries) do
        out[#out + 1], out[#out + 2] = other, value
      end
      out[#out + 1] = ''
      self.index:set(dir, #out > 1 and table.concat(out, '\0') or nil)
      self.counted = nil
    end
  end
end

---Files nobody ever opened.
---@return { count: integer, dirs: table<string, integer> } unopened `dirs` leaves out subdirectories
function Project:unopened()
  if self.counted then
    return self.counted
  end
  local dirs, state = {}, self.state
  for dir, entries in self.index:each() do
    local files = self:rule(dir).s == align.UNSEEN and self:size(dir, entries) or 0
    dirs[dir] = files
  end
  -- Corrections for the files that are not what their directory says.
  local special = {}
  for rel in pairs(state.opened) do
    special[rel] = true
  end
  for rel in pairs(state.rules) do
    special[rel] = rel ~= '' and rel:sub(-1) ~= '/' or nil
  end
  local listings = {}
  for rel in pairs(special) do
    local dir, name = split(rel)
    listings[dir] = listings[dir] or parse(self.index:get(dir))
    if listings[dir][name] then
      local counted = self:rule(dir).s == align.UNSEEN
      local unopened = self:rule(rel).s == align.UNSEEN and not state.opened[rel]
      dirs[dir] = dirs[dir] + (unopened and 1 or 0) - (counted and 1 or 0)
    end
  end
  local count = 0
  for dir, files in pairs(dirs) do
    count = count + files
    dirs[dir] = files > 0 and files or nil
  end
  self.counted = { count = count, dirs = dirs }
  return self.counted
end

---@param dir string with a trailing slash, '' for the root
---@return string[] files nobody opened directly in a directory, in order
function Project:unopened_in(dir)
  local out = {}
  for name in (self.index:get(dir) or ''):gmatch('([^%z]+)%z[^%z]+%z') do
    local rel = dir .. name
    if not self.state.opened[rel] and self:rule(rel).s == align.UNSEEN then
      out[#out + 1] = rel
    end
  end
  return out
end

---Awaits what git knows about this directory, if anything.
function Project:init()
  if self.git or (self.git == false and not uv.fs_stat(self.root .. '/.git')) then
    return
  end
  self.git = false
  if not uv.fs_stat(self.root .. '/.git') then
    return
  end
  -- The worktree is the directory holding `.git`. Left to itself git would
  -- take `core.worktree`, or an enclosing repository when this one is broken.
  local dir = git.try(
    self.root,
    { 'rev-parse', '--path-format=absolute', '--absolute-git-dir' },
    { env = { GIT_CEILING_DIRECTORIES = vim.fs.dirname(self.root) } }
  )
  if not dir then
    return
  end
  local pin = { GIT_DIR = vim.trim(dir), GIT_WORK_TREE = self.root }
  local own = {}
  for _, email in
    ipairs(vim.list_extend({ git.try(self.root, { 'config', 'user.email' }, { env = pin }) }, config.options.me))
  do
    own[authors.normalize(vim.trim(email))] = true
  end
  self.own, self.git = own, pin
end

---Awaits the environment for a git call that looks at files. The configuration
---can change between two calls, so it is read every time.
---@return table
function Project:git_env()
  return vim.tbl_extend('force', self.git, git.disarm(self.root, self.git))
end

---Awaits the files git does not ignore.
---@return table<string, boolean>|nil nil without git
function Project:tracked()
  self:init()
  local raw = self.git
    and git.try(self.root, { 'ls-files', '-z', '--cached', '--others', '--exclude-standard' }, { env = self:git_env() })
  if not raw then
    return nil
  end
  local out = {}
  for rel in raw:gmatch('[^%z]+') do
    out[rel] = true
  end
  return out
end

---A worktree seen for the first time starts from what is known in the sibling
---used last. Otherwise everything would have to be explored again for every
---branch that gets a worktree.
---@return boolean
function Project:inherit()
  local newest, from = 0, nil
  for path in
    (self.git and git.try(self.root, { 'worktree', 'list', '--porcelain' }, { env = self.git }) or ''):gmatch(
      'worktree ([^\n]+)'
    )
  do
    local dir = storage(uv.fs_realpath(path) or path)
    local stat = dir ~= self.dir and uv.fs_stat(dir .. '/state')
    if stat and stat.mtime.sec >= newest then
      newest, from = stat.mtime.sec, dir
    end
  end
  if not from then
    return false
  end
  local copied = git.await(function(resume)
    vim.system({ 'cp', '-R', from .. '/records/.', self.dir .. '/records' }, resume)
  end)
  if copied.code ~= 0 or not uv.fs_copyfile(from .. '/state', self.dir .. '/state') then
    return false
  end
  self.records:unload()
  self:reload()
  self.state.foggy, self.state.acks = {}, {}
  return self.state.born ~= nil
end

---Records text saved in this editor, for the next sync to weigh.
---@param rel string
---@param text string fingerprints
---@param from string fingerprints of the text the edit started from
---@param tx? string the announcement it was written under
function Project:observe(rel, text, from, tx)
  local queue = self.saves[rel] or {}
  self.saves[rel] = queue
  local last = queue[#queue]
  if last and last.tx == tx then
    last.text = text
  else
    queue[#queue + 1] = { text = text, from = from, tx = tx }
  end
end

---Whether a save is waiting to be told apart from foreign content.
function Project:unsettled()
  return next(self.saves) ~= nil
end

---@param text string
---@return boolean
local function whole(text)
  return text:sub(1, 1) == worker.WHOLE
end

---Applies one changed file to what is remembered.
---@param change FogChange
---@param now integer
---@return boolean settled false when a save in the queue is newer than what was read
function Project:apply(change, now)
  local rel, state = change.path, self.state
  local record = self:record(rel)
  if change.status == 'D' then
    self.virtual[rel] = nil
    if record and self.records:get(rel) then
      record.gone = true
      self:put(rel, record)
    end
    if state.rules[rel] then
      self:set_rule(rel, nil)
    end
    return true
  end

  local queue, text = self.saves[rel] or {}, change.text
  local versions = record and vim.list_slice(record.versions) or {}
  if change.from then
    local origin = self:record(change.from)
    versions = vim.list_extend(versions, origin and origin.versions or {})
  end
  if record and not record.gone and not change.from and #queue == 0 and versions[#versions].text == text then
    if self.records:get(rel) and self:rule(rel).s == align.UNSEEN then
      state.opened[rel] = true
    end
    return true
  end

  local rule = self:rule(rel)
  local new = { s = align.UNSEEN, n = (state.surveyed or rule.s == align.KNOWN) and now or state.born }
  if change.status == 'O' and not record then
    new = rule
  elseif change.from and not self:record(change.from) then
    -- Moved as it was, and nothing is remembered but what it counted as.
    new = change.rule
  end
  local known = vim.list_slice(versions)
  for _, save in ipairs(queue) do
    local typed = save.tx and { s = align.UNSEEN, n = now, t = save.tx } or { s = align.KNOWN, w = now }
    known[#known + 1] = {
      text = save.text,
      marks = align.resolve(known, save.text, new, { from = save.from, mark = typed }),
    }
  end
  local last = queue[#queue]
  local marks
  if whole(text) and last then
    marks = { last.tx and { s = align.UNSEEN, n = now, t = last.tx } or { s = align.KNOWN, w = now } }
  else
    marks = align.resolve(known, text, new)
  end

  -- What this change adds to the fog, as opposed to what was in it already.
  local before, fresh = versions[#versions], {}
  local from = before and align.map(before.text, text) or {}
  for l, mark in pairs(marks) do
    local old = from[l] and before.marks[from[l]]
    fresh[l] = mark.s == align.UNSEEN and not (old and old.s == align.UNSEEN) and mark or nil
  end
  change.ranges = #align.hunks(fresh)
  change.own = last ~= nil and change.ranges == 0

  versions = vim.tbl_filter(function(v)
    return v.text ~= text
  end, versions)
  versions[#versions + 1] = { text = text, marks = marks }
  self:put(rel, { versions = vim.list_slice(versions, math.max(1, #versions - MAX_VERSIONS + 1)) })

  -- A save that outran the reading stays queued: the next one contains it.
  self.saves[rel] = nil
  if last and last.text ~= text and not whole(text) and (last.retries or 0) < 3 then
    last.retries = (last.retries or 0) + 1
    self.saves[rel] = { last }
    return false
  end
  return true
end

---@class FogChange
---@field status 'A'|'M'|'D'|'O' added, modified, deleted, or only saved here
---@field path string
---@field stamp? string
---@field old? string stamp before the change
---@field from? string the path it had before
---@field text? string
---@field rule? FogMark what it counted as before it was gone or moved
---@field ranges? integer places new to discover
---@field own? boolean nothing in it is foreign

---Finds where new files were before, by identity or by what is in them.
---@param gone FogChange[]
---@return fun(change: FogChange)
function Project:tracer(gone)
  local by_stamp, rules, by_line = {}, {}, nil
  for _, change in ipairs(gone) do
    by_stamp[change.old], rules[change.path] = change.path, change.rule
  end
  return function(change)
    if change.status ~= 'A' or #gone == 0 then
      return
    end
    local moved = by_stamp[change.stamp]
    if not moved and change.text and not whole(change.text) and #gone <= FRESH then
      if not by_line then
        by_line = {}
        for _, candidate in ipairs(gone) do
          local record = self:record(candidate.path)
          for line in (record and record.versions[#record.versions].text or ''):gmatch('[^\n]+') do
            -- A line found in several files says nothing about which one it was.
            by_line[line] = (by_line[line] == nil or by_line[line] == candidate.path) and candidate.path or false
          end
        end
      end
      local votes, count = {}, 0
      for line in change.text:gmatch('[^\n]+') do
        count = count + 1
        if by_line[line] then
          votes[by_line[line]] = (votes[by_line[line]] or 0) + 1
        end
      end
      for path, shared in pairs(votes) do
        moved = shared * 2 >= count and (not moved or shared > votes[moved]) and path or moved
      end
    end
    change.from, change.rule = moved, rules[moved]
  end
end

---Awaits reading what changed, and takes it in.
---@param changes FogChange[]
---@param now integer
function Project:take(changes, now)
  local read, bulk, gone, by_path = {}, {}, {}, {}
  for _, change in ipairs(changes) do
    by_path[change.path] = change
    if change.status == 'D' then
      gone[#gone + 1] = change
      change.rule = self:rule(change.path)
      self:apply(change, now)
    elseif self.saves[change.path] or self:record(change.path) then
      read[#read + 1] = change.path
    else
      bulk[#bulk + 1] = change
    end
  end
  local trace = self:tracer(gone)
  if #bulk <= FRESH then
    for _, change in ipairs(bulk) do
      read[#read + 1] = change.path
    end
    bulk = {}
  end

  -- Too many to read: it is enough to know where they are.
  local listed = {}
  for _, change in ipairs(bulk) do
    trace(change)
    if change.from and self.records:get(change.from) then
      self:put(change.path, { versions = vim.deepcopy(self:record(change.from).versions) })
    elseif change.from then
      self:set_rule(change.path, change.rule)
    else
      change.ranges = 1
      local prefix, rule = change.fresh_dir or change.path, { s = align.UNSEEN, n = now }
      if not vim.deep_equal(self.state.rules[prefix], rule) then
        self:set_rule(prefix, rule)
      end
    end
    listed[change.path] = change.stamp or false
  end
  for _, change in ipairs(gone) do
    listed[change.path] = false
  end
  self:list_many(listed)
  -- Nothing may be left half done while the reading is awaited.
  self:commit()
  self.index:flush()

  self.work.read = { done = 0, total = #read }
  pool.read(self.root, read, config.options.max_file_size, function(chunk, asked)
    self:reload()
    self.work.read.done = self.work.read.done + #asked
    local read_listed = {}
    for _, rel in ipairs(asked) do
      local change, found = by_path[rel], chunk[rel]
      if found then
        change.stamp, change.text = found[1], found[2]
        trace(change)
        if not self:apply(change, now) then
          self.again = true
        end
      else
        -- There, but not for us to read.
        self.saves[rel] = nil
        if not self:record(rel) and self:rule(rel).s == align.KNOWN then
          change.ranges = 1
          self:set_rule(rel, { s = align.UNSEEN, n = now })
        end
      end
      read_listed[rel] = change.stamp or false
    end
    self:list_many(read_listed)
    self:commit()
    self.index:flush()
  end)
  self.work.read = nil
end

---Writes down what a round of changes amounts to, if anything.
---@param changes FogChange[]
---@param now integer
function Project:settle(changes, now)
  local files, ranges = 0, 0
  for _, change in ipairs(changes) do
    files = files + ((change.ranges or 0) > 0 and 1 or 0)
    ranges = ranges + (change.ranges or 0)
  end
  self.index:flush()
  if files > 0 then
    self:commit('found', now, { c = files, l = ranges })
  elseif next(self.dirty) or next(self.ruled) then
    self:commit('edit', now)
  end
end

---Changes to the files somebody is looking at, found without a listing.
---@return FogChange[]
function Project:glance()
  local out, paths = {}, {}
  for rel in pairs(self.open) do
    paths[rel] = true
  end
  for rel in pairs(self.saves) do
    paths[rel] = true
  end
  for rel in vim.spairs(paths) do
    local stat, old = uv.fs_lstat(self.root .. '/' .. rel), self:listed(rel)
    if not stat or stat.type ~= 'file' then
      self.saves[rel] = nil
      if old then
        out[#out + 1] = { status = 'D', path = rel, old = old }
      end
    else
      local stamp = worker.stamp(stat)
      if not old and (self.state.surveyed or self.saves[rel]) then
        out[#out + 1] = { status = 'A', path = rel, stamp = stamp }
      elseif old and old ~= stamp then
        out[#out + 1] = { status = 'M', path = rel, stamp = stamp, old = old }
      elseif self.saves[rel] then
        -- Another instance may already have taken in a save of ours as foreign.
        out[#out + 1] = { status = 'O', path = rel, stamp = stamp }
      end
    end
  end
  return out
end

---@param listing table<string, string>
---@return FogChange[]
function Project:compare(listing)
  local out, known = {}, {}
  ---The listing is a moment old, a save may have come in since.
  local function add(change)
    local stat = uv.fs_lstat(self.root .. '/' .. change.path)
    local stamp = stat and stat.type == 'file' and worker.stamp(stat) or nil
    if stamp ~= change.old then
      change.stamp = stamp
      change.status = not stamp and 'D' or change.old and 'M' or 'A'
      out[#out + 1] = change
    end
  end
  for dir, entries in pairs(listing) do
    local old = self.index:get(dir)
    if old ~= entries then
      local before, after = parse(old), parse(entries)
      local fresh_dir
      if not old then
        -- The topmost directory that is new speaks for all below it.
        local at = dir
        while at ~= '' and not self.index:get(at) do
          fresh_dir, at = at, at:match('^(.*/)[^/]+/$') or ''
        end
        if fresh_dir and known[fresh_dir] == nil then
          known[fresh_dir] = self:has_below(fresh_dir)
        end
        fresh_dir = not known[fresh_dir or ''] and fresh_dir or nil
      end
      for name, stamp in pairs(after) do
        if before[name] ~= stamp then
          add({ path = dir .. name, old = before[name], fresh_dir = fresh_dir })
        end
      end
      for name, stamp in pairs(before) do
        if not after[name] then
          add({ path = dir .. name, old = stamp })
        end
      end
    end
  end
  -- A directory the walk now leaves out as a cache was walked before: it is forgotten, not looked
  -- at file by file on every sync.
  local cached = {}
  local function in_cache(dir)
    local at = dir
    while at ~= '' do
      if cached[at] == nil then
        cached[at] = uv.fs_lstat(self.root .. '/' .. at .. 'CACHEDIR.TAG') ~= nil
      end
      if cached[at] then
        return true
      end
      at = at:match('^(.*/)[^/]+/$') or ''
    end
    return false
  end
  local forget = {}
  for dir, entries in self.index:each() do
    if not listing[dir] then
      if in_cache(dir) then
        forget[#forget + 1] = dir
      else
        for name, stamp in pairs(parse(entries)) do
          add({ path = dir .. name, old = stamp })
        end
      end
    end
  end
  for _, dir in ipairs(forget) do
    self.index:set(dir, nil)
  end
  table.sort(out, function(a, b)
    return a.path < b.path
  end)
  return out
end

---Whether the last listing has anything below a directory without files of its own.
---@param dir string
---@return boolean
function Project:has_below(dir)
  for other in self.index:each() do
    if vim.startswith(other, dir) then
      return true
    end
  end
  return false
end

---@param scan boolean whether to look at everything, not only at what is open
---@return FogChange[]
function Project:run(scan)
  self:init()
  local all = {}

  ---Runs `fn` while no other instance changes anything.
  local function exclusive(fn)
    local release = store.lock(self.dir .. '/lock')
    local ok, err = xpcall(function()
      self:reload()
      if not self.state.born then
        local inherited = self:inherit()
        self.state.born = self.state.born or os.time()
        -- Everything in it is new, but what the sibling knows is recognised.
        self.state.surveyed = inherited or nil
        self.state.rules[''] = self.state.rules[''] or { s = align.UNSEEN, n = self.state.born }
        self.ruled[''] = true
        if self.state.baked == nil then
          self.state.baked = true
        end
        self:commit()
      end
      fn(self:moment())
    end, debug.traceback)
    release()
    if not ok then
      error(err, 0)
    end
  end

  exclusive(function(now)
    local changes = self:glance()
    if #changes > 0 then
      self:take(changes, now)
      if self.state.surveyed then
        self:settle(changes, now)
      end
      vim.list_extend(all, changes)
    end
  end)
  self:load_open()

  if scan or not self.state.surveyed then
    if #all > 0 then
      self:notify(vim.tbl_map(function(change)
        return change.path
      end, all))
    end
    local started, listing, walk = uv.hrtime(), {}, { done = 0, total = self.state.files }
    self.work.walk = walk
    pool.walk(self.root, self.flat, function(dir, entries, files)
      if entries ~= '' or dir == '' then
        listing[dir] = entries ~= '' and entries or nil
        walk.done = walk.done + files
        self.sizes[dir] = { entries, files }
      end
    end)
    self.work.walk, self.files = nil, walk.done
    self.scanned, self.scan_cost = uv.now(), (uv.hrtime() - started) / 1e6
    exclusive(function(now)
      self.state.files = self.files
      if not self.state.surveyed then
        local breathe = breather()
        for dir, entries in pairs(listing) do
          self.index:set(dir, entries)
          breathe()
        end
        self.index:flush(breathe)
        self.state.surveyed, self.first, self.counted = true, true, nil
        self:commit('visit', self.state.born, { c = self:unopened().count })
        return
      end
      local changes = self:compare(listing)
      if #changes > 0 then
        self:take(changes, now)
        self:settle(changes, now)
        vim.list_extend(all, changes)
      end
    end)
    self:load_open()
  end
  self.ready = true
  return all
end

---Awaits a record to show for an open file nothing is remembered about.
---@param rel string
function Project:load(rel)
  self:init()
  if self:record(rel) then
    return
  end
  pool.read(self.root, { rel }, config.options.max_file_size, function(chunk)
    local found, listed = chunk[rel], self:listed(rel)
    -- Content newer than the listing is for the next sync to judge.
    if found and not self:record(rel) and (found[1] == listed or not self.state.surveyed) then
      local marks, rule = {}, self:rule(rel)
      for l = 1, align.count(found[2]) do
        marks[l] = rule
      end
      self.virtual[rel] = { versions = { { text = found[2], marks = marks } } }
    end
  end)
end

function Project:load_open()
  for rel in pairs(self.virtual) do
    self.virtual[rel] = self.open[rel] and self.virtual[rel] or nil
  end
  for rel in pairs(vim.deepcopy(self.open)) do
    self:load(rel)
  end
end

---Compares the directory with the last listing. Calls made while one is
---running collapse into a single follow-up.
---`scan = false` only looks at open files.
---@param opts? { scan?: boolean, done?: fun(ok: boolean, changes: FogChange[]) }
function Project:sync(opts)
  opts = opts or {}
  local scan = opts.scan ~= false
  if self.busy then
    self.again = true
    local queued = self.queued or {}
    self.queued = {
      scan = scan or queued.scan or false,
      done = opts.done and queued.done and function(...)
        queued.done(...)
        opts.done(...)
      end or opts.done or queued.done,
    }
    return
  end
  self.busy, self.again = true, false
  local changes
  git.spawn(function()
    changes = self:run(scan)
  end, function(ok, err)
    self.busy, self.work.walk, self.work.read = false, nil, nil
    if not ok then
      if self.last_error ~= err then
        git.report(err)
      end
      self.last_error = err
    else
      self.last_error = nil
      self:notify(vim.tbl_map(function(change)
        return change.path
      end, changes))
      self:blame()
      self:bake()
      self:sweep()
    end
    if opts.done then
      opts.done(ok, changes or {})
    end
    if self.again and (ok or self.queued) then
      local queued = self.queued or { scan = false }
      self.queued = nil
      self:sync(queued)
    end
  end)
end

---Remembers the lines of files that were acknowledged without being opened, in
---the background. Until then a change to one of them makes all of it new.
function Project:bake()
  if self.baking or self.state.baked or not self.state.surveyed then
    return
  end
  self.baking, self.bake_again, self.work.bake = true, false, { done = 0 }
  git.spawn(function()
    local tracked = self:tracked()
    self:reload()
    local limit, rules = config.options.max_file_size, self.state.rules
    local started, breathe = uv.hrtime(), breather()
    local dirs = {}
    for dir, entries in self.index:each() do
      dirs[#dirs + 1] = { dir, entries }
    end
    -- What somebody wrote before what a tool put there, and shallow before deep.
    local groups, deepest, all, read = {}, 0, 0, 0
    for _, entry in ipairs(dirs) do
      local dir, rule = entry[1], self:rule(entry[1])
      local depth = select(2, dir:gsub('/', ''))
      deepest = math.max(deepest, depth)
      for name, stamp in entry[2]:gmatch('([^%z]+)%z([^%z]+)%z') do
        local rel = dir .. name
        if (rules[rel] or rule).s == align.KNOWN then
          local group = (tracked and not tracked[rel] and 1000 or 0) + math.min(depth, 999)
          all = all + 1
          groups[group] = groups[group] or {}
          table.insert(groups[group], { rel, math.min(limit, tonumber(stamp:match('^%x+'), 16)) })
        end
      end
      breathe()
    end
    local budget, by_shard = BAKE_BYTES, {}
    for group = 0, 1000 + deepest do
      for _, file in ipairs(groups[group] or {}) do
        budget = budget - file[2]
        if budget < 0 then
          break
        end
        read = read + 1
        if not self.records:get(file[1]) then
          local at = self.records:index(file[1])
          by_shard[at] = by_shard[at] or {}
          table.insert(by_shard[at], file[1])
        end
        breathe()
      end
    end
    -- Files stored together are read together, so each store is written once.
    local paths = {}
    for _, shard in vim.spairs(by_shard) do
      vim.list_extend(paths, shard)
    end

    local waiting, count, progress = {}, 0, { done = 0, total = #paths }
    self.work.bake = progress
    local function flush()
      self:reload()
      for rel, found in pairs(waiting) do
        local rule = self:rule(rel)
        if rule.s == align.KNOWN and not self.records:get(rel) and self:listed(rel) == found[1] then
          -- What `put` would come to, without going through every line.
          local run = align.encode({ rule })[1]
          run[2] = align.count(found[2])
          self.records:set(rel, { v = { { found[2], { run } } } })
        end
      end
      waiting, count = {}, 0
      self.records:flush()
    end
    pool.read(self.root, paths, limit, function(chunk, asked)
      progress.done = progress.done + #asked
      waiting, count = vim.tbl_extend('force', waiting, chunk), count + vim.tbl_count(chunk)
      if count >= BAKE_FLUSH then
        flush()
      end
    end)
    flush()
    -- Acknowledged more in the meantime: those files still have to follow.
    self.state.baked = not self.bake_again
    self:commit()
    self.records:unload()
    self.followed = { files = read, whole = all - read, cost = (uv.hrtime() - started) / 1e6 }
  end, function(ok, err)
    self.baking, self.work.bake = false, nil
    if not ok then
      git.report(err)
    elseif self.bake_again then
      self:bake()
    end
  end)
end

---Awaits the commits behind some lines of a file as it is on disk.
---@param rel string
---@param hunks { first: integer, last: integer }[]
---@return table<integer, FogCommit|false> lines see `git.parse_blame`
function Project:blame_lines(rel, hunks)
  if not self.git then
    return {}
  end
  local args = { 'blame', '--porcelain', '--no-textconv' }
  if #hunks <= 50 then
    for _, h in ipairs(hunks) do
      vim.list_extend(args, { '-L', h.first .. ',' .. h.last })
    end
  end
  -- Fails for a file git has never committed, which makes it ours.
  return git.parse_blame(git.try(self.root, vim.list_extend(args, { '--', rel }), { env = self:git_env() }) or '')
end

---Looks up who wrote the lines that have no author yet. Files on screen go
---first, the rest trickles in a few at a time.
function Project:blame()
  if not config.options.contributors.enabled then
    return
  end
  local queue, background = {}, 0
  local function add(rel, first)
    local version = not self.blaming[rel] and self:latest(rel)
    local pending = version
        and not whole(version.text)
        and vim.tbl_filter(function(h)
          return h.a == nil
        end, align.hunks(version.marks))
      or {}
    if #pending > 0 then
      table.insert(queue, first and 1 or #queue + 1, { rel = rel, text = version.text, hunks = pending })
      self.blaming[rel] = true
    end
    return #pending > 0
  end
  for rel in pairs(self.open) do
    add(rel, true)
  end
  for rel, hunks in vim.spairs(self.state.foggy) do
    local pending = vim.iter(hunks):any(function(h)
      return h[4] == 0
    end)
    if pending and background < BLAME_BACKGROUND and add(rel) then
      background = background + 1
    end
  end

  if #queue == 0 then
    return
  end
  local results, running, progress = {}, 0, self.work.blame or { done = 0, total = 0 }
  self.work.blame, progress.total = progress, progress.total + #queue
  local function settle()
    self:reload()
    local changed = {}
    for rel, result in pairs(results) do
      local record, version = self:record(rel), self:latest(rel)
      if version and version.text == result.text then
        local named = {}
        for l, mark in pairs(version.marks) do
          if mark.a == nil and mark.s ~= align.KNOWN then
            local by = result.lines[l]
            local key = by and by.email and authors.key(by.email, by.name, self.own) or authors.LOCAL
            named[mark] = named[mark] or {}
            named[mark][key] = named[mark][key] or align.with(mark, { a = key })
            version.marks[l] = named[mark][key]
          end
        end
        if not self.virtual[rel] then
          self:put(rel, record)
        end
        changed[#changed + 1] = rel
      end
      self.blaming[rel] = nil
    end
    results = {}
    if #changed > 0 then
      self:commit(next(self.dirty) and 'blame' or nil)
      self:notify(changed)
    end
  end

  local function work()
    while #queue > 0 do
      local job = table.remove(queue, 1)
      results[job.rel] = { text = job.text, lines = self:blame_lines(job.rel, job.hunks) }
      progress.done = progress.done + 1
      if vim.tbl_count(results) >= 25 then
        settle()
      end
    end
  end
  for _ = 1, math.min(BLAME_JOBS, #queue) do
    running = running + 1
    git.spawn(work, function(ok, err)
      running = running - 1
      if not ok then
        self.blaming = {}
        git.report(err)
      elseif running == 0 then
        settle()
      end
      if running == 0 and (not ok or progress.done == progress.total) then
        self.work.blame = nil
      end
    end)
  end
end

---Whether a file counts as a single place: binary, empty or very large.
---@param rel string
---@return boolean
function Project:is_whole(rel)
  local version = self:latest(rel)
  return version ~= nil and whole(version.text)
end

---Marks for text that may have drifted from what is on disk.
---@param rel string
---@param text string fingerprints
---@return table<integer, FogMark> marks known lines included, as far as there is something to tell
function Project:marks(rel, text)
  local version, marks = self:latest(rel), {}
  if not version then
    return marks
  elseif whole(version.text) then
    for l = 1, version.marks[1] and align.count(text) or 0 do
      marks[l] = version.marks[1]
    end
    return marks
  end
  return version.text == text and version.marks or align.resolve({ version }, text)
end

---A moment for something new, or for an acknowledgement. No two are the same, so
---batches can be told apart by it. Whole milliseconds survive being written as
---text.
---@return number
function Project:moment()
  return math.max(os.time(), math.floor((self.state.moment or 0) * 1000 + 1.5) / 1000)
end

---Tells the age of something in the fog by when it was found, compared to what
---else is in the fog.
---@return fun(time: number|nil): number, integer|nil shade see `FogTimeline:shades`
---@return integer[] batches with something left, latest first
function Project:shades()
  local list, cache = self.timeline:events(), self.shading
  if not cache or cache.stamp ~= self.stamp or cache.list ~= list or cache.count ~= #list then
    local times = {}
    for _, hunks in pairs(self.state.foggy) do
      for _, h in ipairs(hunks) do
        times[h[5] or 0] = (h[5] or 0) ~= 0 or nil
      end
    end
    for _, rule in pairs(self.state.rules) do
      if rule.s == align.UNSEEN and rule.n then
        times[rule.n] = true
      end
    end
    cache = { stamp = self.stamp, list = list, count = #list }
    cache.shade, cache.order = self.timeline:shades(times)
    self.shading = cache
  end
  return cache.shade, cache.order
end

---Where the changes of a batch are by now, acknowledged ones included.
---@param index integer
---@param rel? string a file to look at in any case
---@return { path: string, first: integer, last: integer, s: integer, a: string|nil, n: number }[] places by time
---@return integer unopened files of it nobody opened
function Project:places(index, rel)
  local locate, events, paths, out = self.timeline:locator(), self.timeline:events(), {}, {}
  local function within(time)
    local batch = locate(time)
    return batch ~= nil and batch.index == index
  end
  local left = FRESH
  local function look(path)
    if left > 0 and not paths[path] then
      paths[path], left = true, left - 1
    end
  end
  if rel then
    look(rel)
  end
  for path, hunks in vim.spairs(self.state.foggy) do
    if vim.iter(hunks):any(function(h)
      return within(h[5])
    end) then
      look(path)
    end
  end
  for _, batch in ipairs(self.timeline:batches()) do
    for _, at in ipairs(batch.index == index and batch.steps or {}) do
      for path in vim.spairs(events[at].f or {}) do
        look(path)
      end
    end
  end
  for path in pairs(paths) do
    local version = self:latest(path)
    for _, h in ipairs(version and align.hunks(version.marks, true) or {}) do
      if h.n and within(h.n) then
        out[#out + 1] = { path = path, first = h.first, last = h.last, s = h.s, a = h.a, n = h.n }
      end
    end
  end
  table.sort(out, function(a, b)
    if a.n ~= b.n then
      return a.n < b.n
    elseif a.path ~= b.path then
      return a.path < b.path
    end
    return a.first < b.first
  end)
  return out, self:unopened_of(within)
end

---@param wanted fun(time: number|nil): boolean
---@return integer files nobody opened, of those found at a wanted time
function Project:unopened_of(wanted)
  local count = 0
  for dir, files in pairs(self:unopened().dirs) do
    count = count + (wanted(self:rule(dir).n) and files or 0)
  end
  return count
end

---Makes an acknowledgement one that can be taken back. `commit` has to follow.
---@param ack FogAck
function Project:undoable(ack)
  local acks = self.state.acks
  acks[#acks + 1] = ack
  if #acks > UNDOABLE then
    table.remove(acks, 1)
  end
end

---Right now, more exact than the marks need to be about anything else.
---@return number
function M.clock()
  local seconds, micros = uv.gettimeofday()
  return seconds + micros / 1e6
end

---What becomes of a discovered line that is to be explored again.
---@return table fields for `align.with`
local function hidden()
  return { s = align.UNSEEN, d = false, u = M.clock() }
end

---Moves lines on: discovered, or acknowledged and out of the fog. Or back: what
---was discovered is undiscovered again.
---Applies to every remembered version, so it holds across branches.
---@param rel string
---@param text string fingerprints the rows refer to
---@param rows table<integer, boolean>
---@param state integer
---@return boolean changed
function Project:advance(rel, text, rows, state)
  self:reload()
  local record, now = self:record(rel), state == align.KNOWN and self:moment() or os.time()
  local fields = state == align.SEEN and { s = state, d = now, u = false }
    or state == align.KNOWN and { s = state, k = now }
    or hidden()
  local lines, moved = 0, {}
  for i, version in ipairs(record and record.versions or {}) do
    local map = {}
    if whole(version.text) then
      map[next(rows) or 0] = 1
    elseif next(version.marks) then
      map = align.map(version.text, text)
    end
    for l, from in pairs(map) do
      local mark = rows[l] and version.marks[from]
      if mark and mark.s ~= align.KNOWN and mark.s ~= state then
        moved[mark] = moved[mark] or align.with(mark, fields)
        version.marks[from] = moved[mark]
        lines = lines + (i == #record.versions and 1 or 0)
      end
    end
  end
  if next(moved) then
    self:put(rel, record)
    if state == align.KNOWN then
      self:undoable({ t = now, files = { rel } })
    end
    self:commit(({ [align.SEEN] = 'seen', [align.KNOWN] = 'ack' })[state] or 'hide', now, { c = 1, l = lines })
    self:notify({ rel })
  end
  return next(moved) ~= nil
end

---Acknowledges one hunk as it is on disk.
---@param rel string
---@param hunk FogHunk
---@param unseen boolean
---@return integer acknowledged
---@return integer left
function Project:acknowledge_lines(rel, hunk, unseen)
  local size = hunk.last - hunk.first + 1
  if hunk.s == align.UNSEEN and not unseen then
    return 0, size
  end
  local version, rows = self:latest(rel), {}
  for l = hunk.first, hunk.last do
    rows[l] = true
  end
  if version then
    self:advance(rel, version.text, rows, align.KNOWN)
  end
  return size, 0
end

---Undiscovers one hunk as it is on disk.
---@param rel string
---@param hunk FogHunk
function Project:undiscover_lines(rel, hunk)
  local version, rows = self:latest(rel), {}
  for l = hunk.first, hunk.last do
    rows[l] = true
  end
  if version then
    self:advance(rel, version.text, rows, align.UNSEEN)
  end
end

---Acknowledges whole files. The files it counts are those nobody opened.
---@param under string|nil a file, a directory, or nil for the project
---@param unseen boolean also what was never on screen
---@param batches? table<integer, boolean> only what was found in these
---@return { lines: integer, files: integer, left_lines: integer, left_files: integer }
function Project:acknowledge(under, unseen, batches)
  git.clock()
  self:reload()
  local out, now = { lines = 0, files = 0, left_lines = 0, left_files = 0 }, self:moment()
  local ack = { t = now }
  local function covers(rel)
    return not under or rel == under or vim.startswith(rel, under .. '/')
  end
  local locate = self.timeline:locator()
  ---@param time number|nil
  local function wanted(time)
    local batch = batches and locate(time)
    return not batches or batch ~= nil and batches[batch.index] == true
  end
  local touched = {}
  for rel in pairs(self.state.foggy) do
    touched[rel] = covers(rel) or nil
  end
  for rel in pairs(touched) do
    local record, moved = self:record(rel), {}
    for i, version in ipairs(record and record.versions or {}) do
      for l, mark in pairs(version.marks) do
        local latest = i == #record.versions and 1 or 0
        local state = wanted(mark.n) and mark.s or align.KNOWN
        if state == align.SEEN or unseen and state == align.UNSEEN then
          moved[mark] = moved[mark] or align.with(mark, { s = align.KNOWN, k = now })
          version.marks[l] = moved[mark]
          out.lines = out.lines + latest
        elseif state == align.UNSEEN then
          out.left_lines = out.left_lines + latest
        end
      end
    end
    if next(moved) then
      self:put(rel, record)
    else
      touched[rel] = nil
    end
  end

  local unopened = batches and self:unopened_of(wanted) or 0
  for dir, files in pairs(not batches and self:unopened().dirs or {}) do
    if not under or vim.startswith(dir, under .. '/') then
      unopened = unopened + files
    end
  end
  local listed = under and self:listed(under)
  if listed and self:rule(under).s == align.UNSEEN and not self.state.opened[under] then
    unopened = 1
  end
  if batches and unseen and unopened > 0 then
    -- Other batches have rules of their own below and between these.
    local rules, opened = self.state.rules, self.state.opened
    ack.prefix, ack.rules, ack.opened = '', vim.tbl_extend('force', {}, rules), {}
    for path, rule in pairs(ack.rules) do
      if rule.s == align.UNSEEN and wanted(rule.n) then
        rules[path] = { s = align.KNOWN, n = rule.n, k = now }
        for below in pairs(rules) do
          self.ruled[below] = speaks(path, below) or self.ruled[below]
        end
      end
    end
    for rel in pairs(opened) do
      if self:rule(rel).s == align.KNOWN then
        ack.opened[#ack.opened + 1], opened[rel] = rel, nil
      end
    end
    for rel, record in pairs(self.virtual) do
      for l in pairs(record.versions[1].marks) do
        record.versions[1].marks[l] = self:rule(rel)
      end
    end
    self.counted = nil
    self.state.baked, self.bake_again = false, true
    out.files = unopened
  elseif not batches and unseen and (unopened > 0 or not under and out.lines > 0) then
    local prefix = under and under .. (listed and '' or '/') or ''
    ack.prefix, ack.rules, ack.opened = prefix, {}, {}
    for path, rule in pairs(self.state.rules) do
      ack.rules[path] = speaks(prefix, path) and rule or nil
    end
    for rel in pairs(self.state.opened) do
      ack.opened[#ack.opened + 1] = speaks(prefix, rel) and rel or nil
    end
    self:set_rule(prefix, { s = align.KNOWN, n = self:rule(prefix).n, k = now })
    -- What is on screen of them goes by the new rule.
    for rel, record in pairs(self.virtual) do
      for l in pairs(covers(rel) and record.versions[1].marks or {}) do
        record.versions[1].marks[l] = self:rule(rel)
      end
    end
    self.state.baked, self.bake_again = false, true
    out.files = unopened
  else
    out.left_files = unopened
  end

  if out.lines + out.files > 0 then
    ack.files, ack.unopened = vim.tbl_keys(touched), out.files
    self:undoable(ack)
    self:commit('ack', now, { c = vim.tbl_count(touched) + out.files, l = out.lines })
    self:notify(vim.list_extend(vim.tbl_keys(touched), vim.tbl_keys(self.open)))
    self:bake()
  end
  git.held()
  return out
end

---Undiscovers whatever was discovered but not acknowledged.
---@param under string|nil a file, a directory, or nil for the project
---@return integer lines
---@return integer files
function Project:undiscover(under)
  self:reload()
  local lines, changed, fields = 0, {}, hidden()
  for rel in pairs(vim.deepcopy(self.state.foggy)) do
    local record, moved = (not under or inside(rel, under)) and self:record(rel), {}
    for i, version in ipairs(record and record.versions or {}) do
      for l, mark in pairs(version.marks) do
        if mark.s == align.SEEN then
          moved[mark] = moved[mark] or align.with(mark, fields)
          version.marks[l] = moved[mark]
          lines = lines + (i == #record.versions and 1 or 0)
        end
      end
    end
    if next(moved) then
      self:put(rel, record)
      changed[#changed + 1] = rel
    end
  end
  if #changed > 0 then
    self:commit('hide', os.time(), { c = #changed, l = lines })
    self:notify(changed)
  end
  return lines, #changed
end

---Takes an acknowledgement back in one file. `commit` has to follow.
---@param rel string
---@param time number which one
---@param touched boolean whether it was lines that were acknowledged, not the file unopened
---@return integer lines
function Project:unacknowledge(rel, time, touched)
  local record, rule, opened = self:record(rel), self:rule(rel), self.state.opened
  if not record then
    return 0
  elseif not self.records:get(rel) then
    for l in pairs(record.versions[1].marks) do
      record.versions[1].marks[l] = rule
    end
    return 0
  end
  local lines, moved = 0, {}
  for i, version in ipairs(record.versions) do
    for l, mark in pairs(version.marks) do
      if mark.k == time then
        moved[mark] = moved[mark]
          or not touched and rule.s == align.KNOWN and rule
          or align.with(mark, { s = mark.d and align.SEEN or align.UNSEEN, k = false })
        version.marks[l] = moved[mark]
        lines = lines + (i == #record.versions and 1 or 0)
      end
    end
  end
  if not next(moved) then
    opened[rel] = rule.s == align.UNSEEN or nil
    return 0
  end
  local version = record.versions[#record.versions]
  local explored = touched or opened[rel] or rule.s == align.KNOWN
  for _, mark in pairs(explored and {} or version.marks) do
    explored = explored or mark.s ~= align.UNSEEN
  end
  if explored then
    self:put(rel, record)
    return lines
  end
  -- Remembered only for having been acknowledged: nobody ever opened it.
  self.records:set(rel, nil)
  if self.state.foggy[rel] then
    self.state.foggy[rel], self.dirty[rel] = nil, true
  end
  if self.open[rel] then
    for l in pairs(version.marks) do
      version.marks[l] = rule
    end
    self.virtual[rel] = { versions = { version } }
  end
  self.counted = nil
  return 0
end

---Takes the last acknowledgement back. Lines are again what they were before
---it, wherever they are by now.
---@return { t: number, lines: integer, files: integer, left: integer }|nil result nil when there is none
function Project:undo()
  git.clock()
  self:reload()
  local state = self.state
  local ack = table.remove(state.acks)
  if not ack then
    return nil
  end
  local out, changed = { t = ack.t, lines = 0, files = ack.unopened or 0, left = #state.acks }, {}
  if ack.prefix then
    local rules = state.rules
    for path, rule in pairs(rules) do
      rules[path] = rule.k ~= ack.t and rule or nil
    end
    for path, rule in pairs(ack.rules) do
      rules[path] = rules[path] or rule
    end
    for _, rel in ipairs(ack.opened) do
      state.opened[rel] = self.records:get(rel) and true or nil
    end
    -- What changed since is a place of its own, whoever opened it.
    for rel in pairs(state.foggy) do
      state.opened[rel] = speaks(ack.prefix, rel) and self:rule(rel).s == align.UNSEEN or state.opened[rel]
    end
    for path in pairs(rules) do
      self.ruled[path] = speaks(ack.prefix, path) or self.ruled[path]
    end
    self.ruled[ack.prefix], self.counted = true, nil
    state.sweep = state.sweep or {}
    table.insert(state.sweep, { t = ack.t, prefix = ack.prefix })
  end
  for _, rel in ipairs(ack.files) do
    out.lines, changed[rel] = out.lines + self:unacknowledge(rel, ack.t, true), true
  end
  for rel in pairs(ack.prefix and self.open or {}) do
    if not changed[rel] and speaks(ack.prefix, rel) then
      self:unacknowledge(rel, ack.t, false)
      changed[rel] = true
    end
  end
  self:commit('undo', os.time(), { c = #ack.files + out.files, l = out.lines })
  self:notify(vim.tbl_keys(changed))
  self:sweep()
  git.held()
  return out
end

---Takes back what `bake` remembered for acknowledgements that were undone, in
---the background.
function Project:sweep()
  if self.sweeping or not (self.state.sweep and self.state.sweep[1]) then
    return
  end
  self.sweeping = true
  git.spawn(function()
    local breathe, count = breather(), self.records.count
    while self.state.sweep and self.state.sweep[1] do
      local job = self.state.sweep[1]
      self.work.sweep = { done = 0, total = count }
      for shard = 0, count - 1 do
        self:reload()
        local opened, reopened = self.state.opened, false
        for rel, item in pairs(self.records:load(shard).items) do
          if speaks(job.prefix, rel) then
            local hit = vim.iter(item.v):any(function(v)
              return align.acknowledged_at(v[2], job.t)
            end)
            if hit then
              local was = opened[rel]
              self:unacknowledge(rel, job.t, false)
              reopened = reopened or opened[rel] ~= was
            elseif not opened[rel] and self:rule(rel).s == align.UNSEEN then
              opened[rel], reopened = true, true
            end
          end
        end
        if reopened or next(self.dirty) then
          self:commit()
        end
        self.records:flush()
        self.work.sweep.done = shard + 1
        breathe()
      end
      self:reload()
      self.state.sweep = vim.tbl_filter(function(other)
        return other.t ~= job.t
      end, self.state.sweep or {})
      self:commit(next(self.dirty) and 'edit' or nil)
    end
    self.records:unload()
    self:load_open()
  end, function(ok, err)
    self.sweeping, self.work.sweep = false, nil
    if not ok then
      git.report(err)
    end
    self:notify(vim.tbl_keys(self.open))
  end)
end

---Takes back an announcement: what was written under it is known after all.
---@param tx string
---@return integer lines
function Project:rollback(tx)
  self:reload()
  local lines, changed, now = 0, {}, os.time()
  for _, queue in pairs(self.saves) do
    for _, save in ipairs(queue) do
      save.tx = save.tx ~= tx and save.tx or nil
    end
  end
  for rel in pairs(vim.deepcopy(self.state.foggy)) do
    local record, moved = self:record(rel), {}
    for i, version in ipairs(record and record.versions or {}) do
      for l, mark in pairs(version.marks) do
        if mark.t == tx and mark.s ~= align.KNOWN then
          moved[mark] = moved[mark] or { s = align.KNOWN, w = mark.n }
          version.marks[l] = moved[mark]
          lines = lines + (i == #record.versions and 1 or 0)
        end
      end
    end
    if next(moved) then
      self:put(rel, record)
      changed[#changed + 1] = rel
    end
  end
  if #changed > 0 then
    self:commit('rollback', now, { c = #changed, l = lines })
    self:notify(changed)
  end
  return lines
end

---Awaits starting over: everything is undiscovered, or what changed since a
---revision is and the rest is known.
---@param rev string|nil nil for everything
function Project:cover(rev)
  self:init()
  local changed = {}
  if rev then
    local env = self:git_env()
    local blobs = {}
    for sha, path in git.git(self.root, { 'ls-tree', '-r', '-z', rev }, { env = env }):gmatch('blob (%x+)\t([^%z]+)') do
      blobs[path] = sha
    end
    local raw = git.try(
      self.root,
      { 'diff-tree', '-r', '-M', '-z', '--raw', '--no-abbrev', rev, 'HEAD' },
      { env = env }
    )
    for _, change in ipairs(git.parse_raw(raw or '')) do
      changed[change.path] = blobs[change.from] or false
    end
    for rel in
      git.git(self.root, { 'ls-files', '-z', '-m', '-o', '--exclude-standard' }, { env = env }):gmatch('[^%z]+')
    do
      changed[rel] = changed[rel] or blobs[rel] or false
    end
  end

  local shas = {}
  for _, sha in pairs(changed) do
    if sha then
      shas[sha] = true
    end
  end
  local old = rev and git.blobs(self.root, self.git, vim.tbl_keys(shas), config.options.max_file_size) or {}
  local new = {}
  pool.read(self.root, vim.tbl_keys(changed), config.options.max_file_size, function(chunk)
    new = vim.tbl_extend('force', new, chunk)
  end)

  self:reload()
  local now = self:moment()
  for rel in pairs(self.state.foggy) do
    self.dirty[rel] = true
  end
  self.records:clear()
  self.virtual, self.state.opened, self.state.foggy = {}, {}, {}
  self.state.acks, self.state.sweep = {}, nil
  self:set_rule('', rev and { s = align.KNOWN } or { s = align.UNSEEN, n = now })
  self.state.baked, self.bake_again = not rev, rev ~= nil
  local files, ranges = 0, 0
  for rel, found in pairs(new) do
    local lines = changed[rel] and old[changed[rel]]
    local before = lines and #lines > 0 and { { text = pool.fingerprint(lines), marks = {} } } or {}
    local marks = align.resolve(before, found[2], { s = align.UNSEEN, n = now })
    self:put(rel, { versions = { { text = found[2], marks = marks } } })
    local hunks = #align.hunks(marks)
    files, ranges = files + (hunks > 0 and 1 or 0), ranges + hunks
  end
  self:commit('cover', now, { c = rev and files or self:unopened().count, l = ranges })
  self:load_open()
  self:blame()
  self:bake()
  self:notify(vim.tbl_keys(self.open))
end

---Everything still foggy in files somebody opened or that came in since the
---first visit, by path.
---@return { path: string, hunks: FogHunk[] }[]
function Project:fog()
  local out = {}
  for rel, hunks in vim.spairs(self.state.foggy) do
    out[#out + 1] = {
      path = rel,
      hunks = vim.tbl_map(function(h)
        return {
          first = h[1],
          last = h[2],
          s = h[3],
          a = h[4] ~= 0 and h[4] or nil,
          n = (h[5] or 0) ~= 0 and h[5] or nil,
        }
      end, hunks),
    }
  end
  return out
end

return M
