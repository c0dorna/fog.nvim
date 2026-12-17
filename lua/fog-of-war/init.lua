local M = {}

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

-- Listing a directory may take at most this share of the time.
local SCAN_SHARE = 0.1

---@param message string
local function say(message)
  vim.notify('fog-of-war: ' .. message)
end

---The project of the current buffer, or of the working directory.
---@param create? boolean whether a directory may become a project for being asked about
---@return FogProject|nil
function M.current(create)
  local attached = view.buffers[api.nvim_get_current_buf()]
  if attached then
    return attached.project
  end
  local root = project.around(vim.fn.getcwd(), create)
  return root and project.get(root) or nil
end

---The same for a command, which says so when there is none.
---@param project_shown FogProject|nil the one to take when the current window belongs to the plugin
---@return FogProject|nil
local function here(project_shown)
  if project_shown then
    return project_shown
  end
  local p = M.current(true)
  if not p then
    say('no project here: open a file first, home and above are never taken as one')
  end
  return p
end

---Looks for changes in every known project, soon.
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
      local wait
      for _, p in pairs(project.all) do
        -- Open files are always looked at. Listing everything again can wait
        -- in a directory so large that it would never stop.
        local pause = p.scanned and p.scan_cost / SCAN_SHARE - (vim.uv.now() - p.scanned) or 0
        p:sync({ scan = pause <= 0 })
        wait = pause > 0 and math.min(wait or pause, pause) or wait
      end
      if wait and not sync_timer:is_active() then
        sync_timer:start(math.ceil(wait), 0, vim.schedule_wrap(M.sync))
      end
    end)
  )
end

---What is left to discover, in words.
---@param p FogProject
---@return string
local function remaining(p)
  local ranges, files = 0, 0
  for _, file in ipairs(p:fog()) do
    local count = #vim.tbl_filter(function(hunk)
      return hunk.s == align.UNSEEN
    end, file.hunks)
    ranges, files = ranges + count, files + (count > 0 and 1 or 0)
  end
  local unopened = p:unopened().count
  return ('%s in %s undiscovered in total%s'):format(
    status.plural(ranges, 'range'),
    status.plural(files, 'file'),
    unopened > 0 and (', %s never opened'):format(status.plural(unopened, 'file')) or ''
  )
end

---Looks for changes in the current project and reports them in one line.
function M.survey()
  if not active then
    return say('off, :Fog enable switches it on')
  end
  local p = here()
  if not p then
    return
  end
  p:sync({
    done = function(ok, changes)
      if not ok then
        return
      end
      local files, ranges = 0, 0
      for _, change in ipairs(changes) do
        files = files + ((change.own or change.status == 'O') and 0 or 1)
        ranges = ranges + (change.ranges or 0)
      end
      say(
        (
          files == 0 and 'no changes found'
          or ('%s changed, %s'):format(status.plural(files, 'file'), status.plural(ranges, 'new range'))
        )
          .. '. '
          .. remaining(p)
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
  status.refresh(project_changed)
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
  view.forget(buf)
  attached.text, attached.step = view.text(buf), nil
  -- Paints from what is remembered right away; the sync corrects it.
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
  local root, rel, flat = project.locate(file)
  if not root or not rel then
    return
  end
  local attached = view.attach(buf)
  local own = attached and attached.rel == rel and attached.project.root == root
  local from, p = own and attached.text or '', project.get(root, flat)
  if own and attached.step then
    p:observe(rel, attached.step.text, from, attached.step.tx)
    from = attached.step.text
  end
  local text = view.text(buf)
  p:observe(rel, text, from, p.tx)
  if own then
    attached.text, attached.step = text, nil
  end
  M.sync()
end

---Waits for what was saved here to be weighed. Forgotten before that, it would
---come back as foreign.
local function settle()
  for _, p in pairs(project.all) do
    if p:unsettled() then
      p:sync({ scan = false })
    end
  end
  vim.wait(3000, function()
    return not vim.iter(pairs(project.all)):any(function(_, p)
      return p:unsettled()
    end)
  end, 10)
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

  on('BufWinEnter', function(args)
    view.opened(args.buf)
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
    settle()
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
  status.close()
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
  local kept = _G.fog_of_war_kept
  _G.fog_of_war_kept = nil
  if not kept and config.options.enabled or kept and kept.active then
    M.enable()
  end
  for _, announced in ipairs(kept and kept.projects or {}) do
    project.get(announced.root, announced.flat).tx = announced.tx
  end
  for buf, was in pairs(kept and kept.buffers or {}) do
    local attached = active and api.nvim_buf_is_valid(buf) and view.attach(buf)
    if attached then
      attached.text, attached.step, attached.shown = was.text, was.step, was.shown
      view.draw(buf)
    end
  end
end

---Stops, and leaves what only this instance knows for the next `setup`: what is
---announced, and what unsaved buffers started from. Plugin managers that can
---reload a plugin call this.
function M.deactivate()
  settle()
  local kept = { active = active, projects = {}, buffers = {} }
  for _, p in pairs(project.all) do
    if p.tx then
      table.insert(kept.projects, { root = p.root, flat = p.flat, tx = p.tx })
    end
  end
  for buf, attached in pairs(view.buffers) do
    kept.buffers[buf] = { text = attached.text, step = attached.step, shown = attached.shown }
  end
  M.disable()
  _G.fog_of_war_kept = kept
end

---Sockets of the other Neovims of this user. Whoever answers on one can run code
---here, so it has to be ours, in a directory where nobody else can put one.
---@return string[]
local function peers()
  local ok, servers = pcall(vim.fn.serverlist, { peer = true })
  servers = ok and servers or vim.fn.glob(vim.fn.stdpath('run') .. '/nvim.*', true, true)
  local uid = vim.uv.getuid and vim.uv.getuid()
  return vim.tbl_filter(function(server)
    local socket, dir = vim.uv.fs_lstat(server), vim.uv.fs_stat(vim.fs.dirname(server))
    return server ~= vim.v.servername
      and socket ~= nil
      and socket.type == 'socket'
      and socket.uid == uid
      and dir ~= nil
      and dir.uid == uid
      and bit.band(dir.mode, 18) == 0 -- 022, writable by group or others
  end, servers)
end

---Loads the plugin again from disk, without restarting Neovim. When that fails
---the version that was running goes on.
---@param everywhere? boolean in every Neovim of yours that has it, not only here
function M.reload(everywhere)
  local options, old = config.given, {}
  if everywhere then
    for _, server in ipairs(peers()) do
      local ok, channel = pcall(vim.fn.sockconnect, 'pipe', server, { rpc = true })
      if ok and channel > 0 then
        vim.rpcnotify(
          channel,
          'nvim_exec_lua',
          "local fog = package.loaded['fog-of-war'] if fog and fog.reload then fog.reload() end",
          {}
        )
        -- It may be busy. Nobody waits for it, but it has to get the message.
        vim.defer_fn(function()
          pcall(vim.fn.chanclose, channel)
        end, 2000)
      end
    end
  end
  M.deactivate()
  for name, module in pairs(package.loaded) do
    if name == 'fog-of-war' or vim.startswith(name, 'fog-of-war.') then
      old[name], package.loaded[name] = module, nil
    end
  end
  local kept = _G.fog_of_war_kept
  local ok, err = pcall(function()
    require('fog-of-war').setup(options)
  end)
  if not ok then
    for name in pairs(package.loaded) do
      if name == 'fog-of-war' or vim.startswith(name, 'fog-of-war.') then
        package.loaded[name] = nil
      end
    end
    for name, module in pairs(old) do
      package.loaded[name] = module
    end
    _G.fog_of_war_kept = kept
    M.setup(options)
    return vim.notify('fog-of-war: not reloaded, the old version goes on: ' .. err, vim.log.levels.ERROR)
  end
  say('reloaded')
end

---Announces that what is saved from now on is new to discover, for when whoever
---is typing is not whoever will need to know the code. Nothing is discovered
---until `commit` or `rollback`.
function M.begin()
  local p = here()
  if not p then
    return
  elseif p.tx then
    return say('already begun, :Fog commit or :Fog rollback ends it')
  end
  p.tx = ('%d-%d-%d'):format(os.time(), vim.uv.os_getpid(), vim.uv.hrtime() % 1e6)
  say('begun: what you save from now on is new to discover, until :Fog commit or :Fog rollback')
  minimap.render()
end

---Ends an announcement. What was written under it stays to be discovered.
function M.commit()
  local p = here()
  if not p then
    return
  elseif not p.tx then
    return say('nothing to commit, :Fog begin comes first')
  end
  local tx = p.tx
  for buf, attached in pairs(view.buffers) do
    if attached.project == p and vim.bo[buf].modified then
      -- Written before the end, even if it gets saved after it.
      attached.step = { text = view.text(buf), tx = tx }
    end
  end
  p.tx = nil
  p:sync({
    scan = false,
    done = function()
      local files, lines = 0, 0
      for rel in pairs(p.state.foggy) do
        local count = 0
        for _, mark in pairs(p:latest(rel).marks) do
          count = count + (mark.t == tx and mark.s ~= align.KNOWN and 1 or 0)
        end
        files, lines = files + (count > 0 and 1 or 0), lines + count
      end
      say(('committed: %s in %s to discover'):format(status.plural(lines, 'line'), status.plural(files, 'file')))
      view.look()
    end,
  })
  minimap.render()
end

---Cancels an announcement. What was written under it becomes known.
function M.rollback()
  local p = here()
  if not p then
    return
  elseif not p.tx then
    return say('nothing to roll back, :Fog begin comes first')
  end
  local tx = p.tx
  p.tx = nil
  local lines = p:rollback(tx)
  say(('rolled back: %s known again'):format(status.plural(lines, 'line')))
  view.look()
  minimap.render()
end

---Toggles the overlay.
function M.minimap()
  local p = here()
  if p then
    M.sync()
    minimap.toggle(p)
  end
end

---Opens the overlay on the history of the map: every batch and its steps.
function M.timeline()
  local p = here()
  if p then
    minimap.open(p, 'timeline')
  end
end

---Explains a line or a selection: its state, where it came from, what is left.
---@param opts? { range?: integer[] } defaults to the visual selection, then to the cursor
function M.status(opts)
  local buf, range = api.nvim_get_current_buf(), opts and opts.range
  if not active then
    return say('off, :Fog enable switches it on')
  elseif not view.buffers[buf] then
    local p = here()
    if p then
      M.sync()
      status.show_project(p)
    end
    return
  end
  if not range then
    local row = api.nvim_win_get_cursor(0)[1]
    range = { row, vim.fn.mode():match('^[vV\22]') and vim.fn.line('v') or row }
    table.sort(range)
  end
  status.show(buf, range[1], range[2])
end

---Acknowledges lines: they become part of the code and lose every indicator.
---@param scope? 'hunk'|'file'|'all'|'batch' defaults to the block under the cursor
---@param opts? { unseen?: boolean, range?: integer[], batches?: table<integer, boolean> }
---`unseen` includes what was never on screen, `batches` defaults to those in the range or under the cursor
function M.ack(scope, opts)
  opts = opts or {}
  local buf, p = api.nvim_get_current_buf(), here(minimap.project())
  if not p then
    return
  end
  if scope == 'batch' then
    local row = api.nvim_win_get_cursor(0)[1]
    local batches = opts.batches
      or view.batches(buf, opts.range and opts.range[1] or row, opts.range and opts.range[2] or row)
    local numbers = vim.tbl_keys(batches)
    if #numbers == 0 then
      return say('nothing here belongs to a batch, :Fog timeline lists them')
    end
    table.sort(numbers)
    return say(
      ('batch %s: %s'):format(
        table.concat(numbers, ', '),
        status.acknowledged(p:acknowledge(nil, opts.unseen == true, batches))
      )
    )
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
    return say('this buffer is not a file')
  end
  say(status.acknowledged(p:acknowledge(scope == 'file' and attached.rel or nil, opts.unseen == true)))
end

---Numbers of the batches with something left, latest first.
---@return integer[]
function M.batches()
  local p = M.current()
  return p and select(2, p:shades()) or {}
end

---Takes the last acknowledgement back. Again for the one before it.
function M.undo()
  local p = here(minimap.project())
  if not p then
    return
  end
  local result = p:undo()
  if not result then
    return say('no acknowledgement to take back')
  end
  say(
    ('took back the acknowledgement of %s: %s%s. %s'):format(
      status.date(result.t),
      status.plural(result.lines, 'line'),
      result.files > 0 and ' and ' .. status.plural(result.files, 'unopened file') or '',
      result.left > 0 and result.left .. ' more to take back' or 'No more to take back'
    )
  )
  view.look()
end

---Takes discoveries back: the lines are undiscovered again, and stay that way on
---screen until their file is opened the next time.
---@param scope? 'hunk'|'file'|'all' defaults to the block under the cursor
---@param opts? { range?: integer[] }
function M.undiscover(scope, opts)
  local buf, p = api.nvim_get_current_buf(), here()
  if not p then
    return
  end
  local range = opts and opts.range
  if range or scope == nil or scope == 'hunk' then
    local rows = range and {} or view.block(buf, api.nvim_win_get_cursor(0)[1])
    for row = range and range[1] or 1, range and range[2] or 0 do
      rows[row] = true
    end
    if not view.undiscover(buf, rows) then
      say('nothing discovered here')
    end
    return
  end
  local attached = view.buffers[buf]
  if scope == 'file' and not attached then
    return say('this buffer is not a file')
  end
  local lines, files = p:undiscover(scope == 'file' and attached.rel or nil)
  say(('%s in %s undiscovered again'):format(status.plural(lines, 'line'), status.plural(files, 'file')))
end

---Jumps to the closest place to explore, across files. What is new comes first,
---then files nobody ever opened, those git ignores last, then what was
---discovered but not acknowledged.
---@param direction 1|-1
function M.jump(direction)
  local p = here()
  if not p then
    return
  end
  local attached = view.buffers[api.nvim_get_current_buf()]
  local at_path, row = attached and attached.project == p and attached.rel or '', api.nvim_win_get_cursor(0)[1]

  ---@param list { path: string, line: integer }[] in order
  local function go(list)
    local target
    for i = direction == 1 and 1 or #list, direction == 1 and #list or 1, direction do
      local at = list[i]
      local order = at.path == at_path and at.line - row or (at.path > at_path and 1 or -1)
      if order * direction > 0 then
        target = at
        break
      end
    end
    target = target or list[direction == 1 and 1 or #list]
    minimap.go(p.root .. '/' .. target.path, target.line)
  end

  local places = { {}, {} }
  for _, file in ipairs(p:fog()) do
    for _, hunk in ipairs(file.hunks) do
      table.insert(places[hunk.s], { path = file.path, line = hunk.first })
    end
  end
  if #places[align.UNSEEN] > 0 then
    return go(places[align.UNSEEN])
  elseif p:unopened().count == 0 then
    return #places[align.SEEN] > 0 and go(places[align.SEEN]) or say('nothing left to explore')
  end
  git.spawn(function()
    local tracked, all, own = p:tracked(), {}, {}
    for dir in pairs(p:unopened().dirs) do
      for _, rel in ipairs(p:unopened_in(dir)) do
        -- The one on screen is being looked at already.
        if rel ~= at_path then
          all[#all + 1] = { path = rel, line = 1 }
          own[#own + 1] = tracked and tracked[rel] and all[#all] or nil
        end
      end
    end
    local list = #own > 0 and own or all
    if #list == 0 then
      return say('nothing else to explore')
    end
    table.sort(list, function(a, b)
      return a.path < b.path
    end)
    go(list)
  end)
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
  local p = here()
  if not p then
    return
  elseif not target then
    return say("cover needs 'all' or a revision")
  end
  local rev = target
  git.spawn(function()
    p:init()
    if target ~= 'all' then
      if not p.git then
        return say('a revision needs git, and there is none here')
      end
      local tree = git.try(
        p.root,
        { 'rev-parse', '--verify', '--quiet', '--end-of-options', target .. '^{tree}' },
        { env = p.git }
      )
      if not tree then
        return say('unknown revision ' .. target)
      end
      target = vim.trim(tree)
    end
    local question = rev == 'all' and 'Every line becomes undiscovered again.'
      or ('What changed since %s becomes undiscovered, everything else becomes known.'):format(rev)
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
    git.clock()
    while p.busy or not p.ready do
      git.await(function(resume)
        vim.defer_fn(resume, 20)
      end)
    end
    p:cover(target ~= 'all' and target or nil)
    say(remaining(p))
  end)
end

---Absolute path of the `fog` command, for hooks and scripts.
---@return string
function M.cli()
  return vim.fs.dirname(vim.fs.dirname(vim.fs.dirname(debug.getinfo(1, 'S').source:sub(2)))) .. '/bin/fog'
end

return M
