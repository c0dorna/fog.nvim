---One git worktree, the last state of it this editor accounted for, and what in
---it is still foggy.
---
---A sync snapshots the worktree into a private index and compares it with the
---previous snapshot. Whatever differs is foreign, unless a save made in this
---editor explains it.
local M = {}

local align = require('fog-of-war.align')
local authors = require('fog-of-war.authors')
local config = require('fog-of-war.config')
local git = require('fog-of-war.git')
local store = require('fog-of-war.store')

local uv = vim.uv

-- Enough to recognise a file across a handful of branches.
local MAX_VERSIONS = 6
-- Files handled between two chances for the editor to breathe.
local CHUNK = 200
local BLAME_JOBS = 4
-- Contributors of further files are looked up once those files are opened.
local BLAME_BACKGROUND = 300

---@class FogProject
---@field root string
---@field state { tree?: string, files: table<string, { gone?: boolean, versions: table[] }> }
---@field writing boolean saves from this editor count as new content
local Project = {}
Project.__index = Project

---@type table<string, FogProject>
M.all = {}

---Called with (project, changed_paths|nil) whenever marks may have changed.
---@type fun(project: FogProject, paths: string[]|nil)[]
M.listeners = {}

---@param path string
---@return string|nil root
---@return string|nil rel nil when `path` is the root itself
function M.locate(path)
  -- A file that is yet to be written still has a directory to resolve.
  local dir = uv.fs_realpath(vim.fs.dirname(path))
  path = uv.fs_realpath(path) or (dir and vim.fs.joinpath(dir, vim.fs.basename(path))) or path
  local root = vim.fs.root(path, '.git')
  if not root or vim.startswith(path, root .. '/.git/') then
    return nil
  end
  return root, path ~= root and path:sub(root == '/' and 2 or #root + 2) or nil
end

---Where everything remembered about a worktree lives.
---@param root string
---@return string
local function storage(root)
  local name = vim.fs.basename(root):gsub('[^%w._-]', '_')
  return ('%s/projects/%s-%s'):format(config.options.data, name, vim.fn.sha256(root):sub(1, 12))
end

---@param root string
---@return FogProject
function M.get(root)
  if not M.all[root] then
    local dir = storage(root)
    vim.fn.mkdir(dir .. '/objects', 'p')
    -- Snapshots hold file contents, whatever the permissions of the originals.
    uv.fs_chmod(config.options.data .. '/projects', 448)
    M.all[root] = setmetatable({
      root = root,
      dir = dir,
      state = { files = {} },
      blobs = {},
      saves = {},
      open = {},
      blaming = {},
      writing = false,
    }, Project)
    M.all[root]:reload()
  end
  return M.all[root]
end

function Project:notify(paths)
  for _, listener in ipairs(M.listeners) do
    listener(self, paths)
  end
end

---Picks up what another Neovim instance saved. Synchronous, so a change made
---right after it cannot lose somebody else's.
function Project:reload()
  local path = self.dir .. '/state.json'
  local stamp = store.stamp(path)
  if stamp == self.stamp then
    return
  end
  local raw, err = store.read(path)
  if err then
    git.report(err)
  end
  self.stamp = stamp
  self.state = { tree = raw and raw.tree, files = {} }
  for rel, entry in pairs(raw and raw.files or {}) do
    self.state.files[rel] = {
      gone = entry.gone,
      versions = vim.tbl_map(function(v)
        return { sha = v[1], marks = align.decode(v[2]) }
      end, entry.versions),
    }
  end
end

function Project:save()
  local path = self.dir .. '/state.json'
  local files = vim.empty_dict()
  for rel, entry in pairs(self.state.files) do
    files[rel] = {
      gone = entry.gone,
      versions = vim.tbl_map(function(v)
        return { v.sha, align.encode(v.marks) }
      end, entry.versions),
    }
  end
  store.write(path, { tree = self.state.tree, files = files })
  self.stamp = store.stamp(path)
end

---@param rel string
---@return table|nil version the one matching what is on disk
function Project:latest(rel)
  local entry = self.state.files[rel]
  return entry and not entry.gone and entry.versions[#entry.versions] or nil
end

---Versions of a file with their text, as far as it is in memory.
function Project:versions(rel)
  local entry = self.state.files[rel]
  return vim.tbl_map(function(v)
    return { lines = self.blobs[v.sha] or nil, marks = v.marks }
  end, entry and entry.versions or {})
end

---Awaits the text of every given blob.
function Project:fetch(shas)
  local missing = {}
  for sha in pairs(shas) do
    if self.blobs[sha] == nil then
      missing[#missing + 1] = sha
    end
  end
  for sha, lines in pairs(git.blobs(self.root, self.env, missing, config.options.max_file_size)) do
    self.blobs[sha] = lines
  end
  for _, sha in ipairs(missing) do
    self.blobs[sha] = self.blobs[sha] or false
  end
end

---Awaits everything needed to paint and edit the marks of one file.
function Project:load(rel)
  self:init()
  local shas = {}
  for _, v in ipairs((self.state.files[rel] or { versions = {} }).versions) do
    shas[v.sha] = true
  end
  self:fetch(shas)
end

function Project:init()
  if self.env then
    return
  end
  -- The worktree is the directory holding `.git`. Left to itself git would
  -- take `core.worktree`, or an enclosing repository when this one is broken.
  local paths = vim.split(
    git.git(self.root, {
      'rev-parse',
      '--path-format=absolute',
      '--git-path',
      'index',
      '--git-path',
      'objects',
      '--absolute-git-dir',
    }, { env = { GIT_CEILING_DIRECTORIES = vim.fs.dirname(self.root) } }),
    '\n'
  )
  self.pin = { GIT_DIR = paths[3], GIT_WORK_TREE = self.root }
  self.real_index = paths[1]
  self.own = {}
  for _, email in
    ipairs(vim.list_extend({ git.try(self.root, { 'config', 'user.email' }, { env = self.pin }) }, config.options.me))
  do
    self.own[authors.normalize(vim.trim(email))] = true
  end
  self.env = vim.tbl_extend('force', self.pin, {
    GIT_INDEX_FILE = self.dir .. '/index',
    GIT_OBJECT_DIRECTORY = self.dir .. '/objects',
    GIT_ALTERNATE_OBJECT_DIRECTORIES = paths[2],
  })
end

---Awaits the tree with nothing in it, whatever hash the repository uses.
---@return string sha
function Project:empty_tree()
  return vim.trim(git.git(self.root, { 'hash-object', '-t', 'tree', '--stdin' }, { env = self.env, stdin = '' }))
end

---A worktree seen for the first time starts from what is known in the sibling
---used last. Otherwise a branch somebody prepared in a fresh worktree would be
---taken as known just because nobody had opened it before.
function Project:inherit()
  local newest, from = 0, nil
  for path in
    (git.try(self.root, { 'worktree', 'list', '--porcelain' }, { env = self.pin }) or ''):gmatch('worktree ([^\n]+)')
  do
    local dir = storage(uv.fs_realpath(path) or path)
    local stat = dir ~= self.dir and uv.fs_stat(dir .. '/state.json')
    if stat and stat.mtime.sec >= newest then
      newest, from = stat.mtime.sec, dir
    end
  end
  if not from then
    return
  end
  -- Objects are copied, not referenced: the sibling may be removed any day.
  local copied = git.await(function(resume)
    vim.system({ 'cp', '-R', from .. '/objects/.', self.dir .. '/objects' }, resume)
  end)
  if copied.code == 0 and uv.fs_copyfile(from .. '/state.json', self.dir .. '/state.json') then
    self:reload()
  end
end

---Awaits a tree of the worktree as it is right now, gitignore respected.
---@return string sha
function Project:snapshot()
  -- Read every time: the configuration can change between two syncs.
  local env = vim.tbl_extend('force', self.env, git.disarm(self.root, self.pin))
  local opts = { env = env }
  if not uv.fs_stat(self.env.GIT_INDEX_FILE) and uv.fs_stat(self.real_index) then
    -- Starting from the real index brings its stat cache along, so nothing
    -- unchanged has to be read and hashed.
    uv.fs_copyfile(self.real_index, self.env.GIT_INDEX_FILE)
    if not git.try(self.root, { 'ls-files', '--error-unmatch', '--', '.' }, opts) then
      uv.fs_unlink(self.env.GIT_INDEX_FILE)
    end
  end

  ---@param flag string
  ---@param paths string[]
  local function update(flag, paths)
    if #paths > 0 then
      git.git(self.root, { 'update-index', flag, '--remove', '-z', '--stdin' }, {
        env = env,
        stdin = table.concat(paths, '\0') .. '\0',
      })
    end
  end

  -- Not `add -u`: that one, like anything built on a worktree diff, starts git
  -- inside submodules under their own configuration. Listing and updating by
  -- path never does, and submodules have no lines to miss.
  git.try(self.root, { 'update-index', '-q', '--refresh' }, opts)
  local touched = {}
  for rel in git.git(self.root, { 'ls-files', '-m', '-d', '-z' }, opts):gmatch('[^%z]+') do
    touched[rel] = true
  end
  for entry in git.git(self.root, { 'ls-files', '-u', '-z' }, opts):gmatch('[^%z]+') do
    touched[entry:match('\t(.*)$')] = true
  end

  local present, gone = {}, {}
  for rel in pairs(touched) do
    local path = self.root .. '/' .. rel
    local stat = uv.fs_lstat(path)
    if not stat or stat.type == 'directory' then
      gone[#gone + 1] = rel
    elseif stat.type == 'link' or uv.fs_access(path, 'R') then
      present[#present + 1] = rel
    end
  end
  update('--force-remove', gone)

  for rel in git.git(self.root, { 'ls-files', '-o', '-z', '--exclude-standard' }, opts):gmatch('[^%z]+') do
    local path = self.root .. '/' .. rel
    local stat = rel:sub(-1) ~= '/' and uv.fs_stat(path)
    if stat and stat.size <= config.options.max_file_size and uv.fs_access(path, 'R') then
      present[#present + 1] = rel
    end
  end
  update('--add', present)
  return vim.trim(git.git(self.root, { 'write-tree' }, opts))
end

---Records text that went through this editor, for the next sync to weigh.
---@param rel string
---@param kind 'read'|'write' a read shows foreign content, a write explains new content
---@param lines string[]
---@param prev? string[] the text the edit started from
---@param writing? boolean whether the edit was announced as new content, if not the same as now
function Project:observe(rel, kind, lines, prev, writing)
  local queue = self.saves[rel] or {}
  self.saves[rel] = queue
  if writing == nil then
    writing = self.writing
  end
  local external = kind == 'read' or writing
  local last = queue[#queue]
  if last and not last.external and not external then
    last.lines = lines
  else
    queue[#queue + 1] = { lines = lines, external = external, prev = not external and (prev or {}) or nil }
  end
end

---Whether a save is waiting to be told apart from foreign content.
function Project:unsettled()
  for _, queue in pairs(self.saves) do
    for _, seen in ipairs(queue) do
      if not seen.external then
        return true
      end
    end
  end
  return false
end

---Applies one changed file to the state. Every blob involved is in memory.
---@return boolean settled false when a save in the queue is newer than the snapshot
function Project:apply(change)
  local files, rel = self.state.files, change.path
  local queue = self.saves[rel] or {}

  if change.status == 'D' then
    files[rel] = files[rel] or { versions = { { sha = change.old, marks = {} } } }
    files[rel].gone = true
    return true
  end

  local entry = files[rel]
  if change.status == 'R' or change.status == 'C' then
    local origin = files[change.from] or { versions = { { sha = change.old, marks = {} } } }
    entry = { versions = vim.list_extend(vim.deepcopy(entry and entry.versions or {}), vim.deepcopy(origin.versions)) }
    if change.status == 'R' then
      origin.gone = true
      files[change.from] = origin
    end
  end
  entry = entry or { versions = change.status == 'M' and { { sha = change.old, marks = {} } } or {} }

  local sha = change.new or entry.versions[#entry.versions].sha
  local lines = self.blobs[sha]
  if not lines then
    files[rel] = nil
    self.saves[rel] = nil
    return true
  end

  local versions = vim.tbl_map(function(v)
    return { lines = self.blobs[v.sha] or nil, marks = v.marks }
  end, entry.versions)
  local settled = true
  for _, seen in ipairs(queue) do
    versions[#versions + 1] = { lines = seen.lines, marks = align.resolve(versions, seen.lines, seen) }
    settled = seen.external or vim.deep_equal(seen.lines, lines)
  end

  local marks = align.resolve(versions, lines, { external = true })

  -- What this change adds to the fog, as opposed to what was in it already.
  local before, fresh = entry.versions[#entry.versions], {}
  local from = before and self.blobs[before.sha] and align.map(self.blobs[before.sha], lines) or {}
  for l, mark in pairs(marks) do
    local old = from[l] and before.marks[from[l]]
    fresh[l] = mark.s == align.UNSEEN and not (old and old.s == align.UNSEEN) and mark or nil
  end
  change.ranges = #align.hunks(fresh)
  change.own = #queue > 0 and not queue[#queue].external and change.ranges == 0

  entry.versions = vim.tbl_filter(function(v)
    return v.sha ~= sha
  end, entry.versions)
  table.insert(entry.versions, { sha = sha, marks = marks })
  while #entry.versions > MAX_VERSIONS do
    table.remove(entry.versions, 1)
  end
  entry.gone = nil
  files[rel] = entry

  -- A save that outran the snapshot stays queued: the next one contains it.
  local last = queue[#queue]
  self.saves[rel] = nil
  if not settled and (last.retries or 0) < 3 then
    last.retries = (last.retries or 0) + 1
    self.saves[rel] = { last }
    return false
  end
  return true
end

---Blobs `apply` will need for a change, given the state as it is now.
function Project:needed(change, into)
  for _, sha in ipairs({ change.old, change.new }) do
    if not sha:match('^0+$') then
      into[sha] = true
    end
  end
  for _, rel in ipairs({ change.path, change.from }) do
    for _, v in ipairs((self.state.files[rel] or { versions = {} }).versions) do
      into[v.sha] = true
    end
  end
end

---@param base? string a tree to measure the fog from, instead of the last snapshot
function Project:run(base)
  self:init()
  local release = store.lock(self.dir .. '/lock')
  local ok, err = xpcall(function()
    self:reload()
    if not self.state.tree then
      uv.fs_unlink(self.env.GIT_INDEX_FILE)
      self:inherit()
    end
    if not self.state.tree and not base then
      -- First contact: nobody has seen any of this yet.
      base, self.first = self:empty_tree(), true
    end
    local tree = self:snapshot()
    local from = base or self.state.tree
    if base then
      self.state.files = {}
    end

    local changes, changed = {}, {}
    if from ~= tree then
      local raw, failure = git.try(
        self.root,
        { 'diff-tree', '-r', '-M', '-z', '--raw', '--no-abbrev', from, tree },
        { env = self.env }
      )
      if raw then
        changes = vim.tbl_filter(function(change)
          return change.file
        end, git.parse_raw(raw))
      elseif base then
        error(failure, 0)
      else
        -- The previous snapshot leaned on an object the repository has since
        -- pruned. There is nothing left to compare with.
        git.report('the last snapshot of ' .. self.root .. ' is gone, starting over from what is there now')
      end
    end
    for _, change in ipairs(changes) do
      changed[change.path] = true
    end
    -- Another instance may already have taken in a save of ours as foreign.
    for rel, queue in pairs(self.saves) do
      if not changed[rel] then
        if self:latest(rel) and not queue[#queue].external then
          changes[#changes + 1] = { status = 'O', path = rel }
        elseif queue[#queue].external then
          self.saves[rel] = nil
        end
      end
    end

    for start = 1, #changes, CHUNK do
      local chunk = vim.list_slice(changes, start, start + CHUNK - 1)
      local fetched = {}
      while true do
        if not base then
          self:reload()
        end
        local needed, complete = {}, true
        for _, change in ipairs(chunk) do
          self:needed(change, needed)
        end
        for sha in pairs(needed) do
          complete = complete and (fetched[sha] or self.blobs[sha] ~= nil)
        end
        if complete then
          break
        end
        self:fetch(needed)
        fetched = needed
      end
      for _, change in ipairs(chunk) do
        if not self:apply(change) then
          self.again = true
        end
      end
      if not base then
        self:save()
      end
      self:forget()
    end
    if not base then
      self:reload()
    end
    if self.state.tree ~= tree or base then
      self.state.tree = tree
      self:save()
    end
    self.ready = true
    for rel in pairs(self.open) do
      self:load(rel)
    end
    return changes
  end, debug.traceback)
  release()
  if not ok then
    error(err, 0)
  end
  return err
end

---Drops the text of files nobody is looking at.
function Project:forget()
  local keep = {}
  for rel in pairs(self.open) do
    for _, v in ipairs((self.state.files[rel] or { versions = {} }).versions) do
      keep[v.sha] = self.blobs[v.sha]
    end
  end
  self.blobs = keep
end

---Compares the worktree with the last snapshot. Calls made while one is
---running collapse into a single follow-up.
---@param opts? { base?: string, done?: fun(ok: boolean, changes: table[]) }
function Project:sync(opts)
  opts = opts or {}
  if self.busy then
    self.again = true
    local queued = self.queued or {}
    self.queued = {
      base = opts.base or queued.base,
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
    changes = self:run(opts.base)
  end, function(ok, err)
    self.busy = false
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
    end
    if opts.done then
      opts.done(ok, changes or {})
    end
    if self.again and (ok or self.queued) then
      local queued = self.queued
      self.queued = nil
      self:sync(queued)
    end
  end)
end

---Awaits the commits behind some lines of a file as it is on disk.
---@param rel string
---@param hunks { first: integer, last: integer }[]
---@return table<integer, FogCommit|false> lines see `git.parse_blame`
function Project:blame_lines(rel, hunks)
  local args = { 'blame', '--porcelain', '--no-textconv' }
  if #hunks <= 50 then
    for _, h in ipairs(hunks) do
      vim.list_extend(args, { '-L', h.first .. ',' .. h.last })
    end
  end
  -- Fails for a file git has never committed, which makes it ours.
  local raw = git.try(
    self.root,
    vim.list_extend(args, { '--', rel }),
    { env = vim.tbl_extend('force', self.pin, git.disarm(self.root, self.pin)) }
  )
  return git.parse_blame(raw or '')
end

---Looks up who wrote the lines that have no author yet. Files on screen go
---first, the rest trickles in a few at a time.
function Project:blame()
  if not config.options.contributors.enabled then
    return
  end
  local queue, background = {}, 0
  for rel in vim.spairs(self.state.files) do
    local version = self:latest(rel)
    local pending = version and vim.tbl_filter(function(h)
      return h.a == nil
    end, align.hunks(version.marks))
    if pending and #pending > 0 and not self.blaming[rel] then
      if self.open[rel] then
        table.insert(queue, 1, { rel = rel, sha = version.sha, hunks = pending })
      elseif background < BLAME_BACKGROUND then
        background = background + 1
        queue[#queue + 1] = { rel = rel, sha = version.sha, hunks = pending }
      end
    end
  end

  local results, running = {}, 0
  local function settle()
    self:reload()
    local changed = {}
    for rel, result in pairs(results) do
      local version = self:latest(rel)
      if version and version.sha == result.sha then
        for l, mark in pairs(version.marks) do
          if mark.a == nil then
            local by = result.lines[l]
            version.marks[l] =
              { s = mark.s, a = by and by.email and authors.key(by.email, by.name, self.own) or authors.LOCAL }
          end
        end
        changed[#changed + 1] = rel
      end
      self.blaming[rel] = nil
    end
    results = {}
    if #changed > 0 then
      self:save()
      self:notify(changed)
    end
  end

  local function worker()
    while #queue > 0 do
      local job = table.remove(queue, 1)
      results[job.rel] = { sha = job.sha, lines = self:blame_lines(job.rel, job.hunks) }
      if vim.tbl_count(results) >= 25 then
        settle()
      end
    end
  end
  for _, job in ipairs(queue) do
    self.blaming[job.rel] = true
  end
  for _ = 1, math.min(BLAME_JOBS, #queue) do
    running = running + 1
    git.spawn(worker, function(ok, err)
      running = running - 1
      if not ok then
        self.blaming = {}
        git.report(err)
      elseif running == 0 then
        settle()
      end
    end)
  end
end

---Marks for text that may have drifted from what is on disk.
---@param rel string
---@param lines string[]
---@return table<integer, table>
function Project:marks(rel, lines)
  local version = self:latest(rel)
  if not version or next(version.marks) == nil or not self.blobs[version.sha] then
    return {}
  end
  return align.resolve({ { lines = self.blobs[version.sha], marks = version.marks } }, lines, { external = false })
end

---Moves lines forward: discovered, or acknowledged and out of the fog.
---Applies to every remembered version, so it holds across branches.
---@param rel string
---@param lines string[] text the rows refer to
---@param rows table<integer, boolean>
---@param state 2|nil nil acknowledges
---@return boolean changed
function Project:advance(rel, lines, rows, state)
  self:reload()
  local changed = false
  for _, version in ipairs((self.state.files[rel] or { versions = {} }).versions) do
    if next(version.marks) and self.blobs[version.sha] then
      for l, from in pairs(align.map(self.blobs[version.sha], lines)) do
        local mark = rows[l] and version.marks[from]
        if mark and (state == nil or mark.s < state) then
          version.marks[from] = state and { s = state, a = mark.a } or nil
          changed = true
        end
      end
    end
  end
  if changed then
    self:save()
    self:notify({ rel })
  end
  return changed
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
  git.spawn(function()
    self:load(rel)
    local version, rows = self:latest(rel), {}
    for l = hunk.first, hunk.last do
      rows[l] = true
    end
    if version and self.blobs[version.sha] then
      self:advance(rel, self.blobs[version.sha], rows, nil)
    end
  end)
  return size, 0
end

---Acknowledges whole files.
---@param under string|nil a file, a directory, or nil for the project
---@param unseen boolean also what was never on screen
---@return integer acknowledged lines
---@return integer left lines kept because nobody has seen them
function Project:acknowledge(under, unseen)
  self:reload()
  local done, left, changed = 0, 0, {}
  for rel, entry in pairs(self.state.files) do
    if not under or rel == under or vim.startswith(rel, under .. '/') then
      local latest = self:latest(rel)
      for _, version in ipairs(entry.versions) do
        for l, mark in pairs(version.marks) do
          if unseen or mark.s == align.SEEN then
            version.marks[l] = nil
            done = done + (version == latest and 1 or 0)
          elseif version == latest then
            left = left + 1
          end
        end
      end
      changed[#changed + 1] = rel
    end
  end
  if done > 0 then
    self:save()
    self:notify(changed)
  end
  return done, left
end

---Everything still foggy, by path.
---@return { path: string, hunks: FogHunk[] }[]
function Project:fog()
  local out = {}
  for rel in vim.spairs(self.state.files) do
    local version = self:latest(rel)
    if version and next(version.marks) then
      out[#out + 1] = { path = rel, hunks = align.hunks(version.marks) }
    end
  end
  return out
end

return M
