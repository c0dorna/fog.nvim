local h = dofile('tests/helpers.lua')
local fog = require('fog')
local paint = require('fog.paint')
local project = require('fog.project')
local view = require('fog.view')

local api = vim.api

describe('editor', function()
  local root, p

  local function marks()
    return api.nvim_buf_get_extmarks(0, view.namespace(), 0, -1, { details = true })
  end

  ---Rows with a fog background, rows with only the sign.
  local function painted()
    local fogged, bare = {}, {}
    for _, mark in ipairs(marks()) do
      table.insert(mark[4].line_hl_group and fogged or bare, mark[2] + 1)
    end
    return fogged, bare
  end

  local function settle()
    h.wait(function()
      return p.ready
        and not p.busy
        and not p.baking
        and not p.sweeping
        and next(p.saves) == nil
        and next(p.blaming) == nil
    end, 'the project never settled')
  end

  local function start(options)
    fog.setup(vim.tbl_extend('force', {
      data = vim.fn.tempname(),
      delay = 60000,
      background = '#202020',
      effects = false,
      minimap = { icons = false },
      timeline = { burst = 0 },
    }, options or {}))
    p = project.get(root)
    settle()
    p:acknowledge(nil, true)
    settle()
  end

  before_each(function()
    vim.cmd('silent! %bwipeout!')
    root = h.repo({ ['a.txt'] = { '1', '2', '3' }, ['deep/er/b.txt'] = { 'b' } })
    vim.cmd.cd(root)
  end)

  after_each(function()
    fog.disable()
  end)

  it('fogs foreign lines, reveals what is seen, forgets what is acknowledged', function()
    start({ delay = 300 })
    h.write(root .. '/a.txt', { '1', 'ai', 'ai2', '2', '3' })
    vim.cmd.edit('a.txt')
    h.wait(function()
      return #painted() == 2
    end, 'never fogged')
    assert.same({ 2, 3 }, (painted()))
    h.wait(function()
      return #painted() == 0
    end, 'never discovered')
    assert.same({ 2, 3 }, select(2, painted()))
    api.nvim_win_set_cursor(0, { 3, 0 })
    vim.cmd('Fog ack')
    assert.same({}, marks())
    assert.same({}, p:fog())
  end)

  it('acknowledges a range and nothing else', function()
    start()
    h.write(root .. '/a.txt', { 'x', 'y', 'z', '1', '2', '3' })
    vim.cmd.edit('a.txt')
    h.wait(function()
      return #painted() == 3
    end)
    vim.cmd('1,2Fog ack')
    assert.same({ 3 }, (painted()))
  end)

  it('does not reveal what is off screen, folded, or unfocused', function()
    start()
    local lines = {}
    for l = 1, 300 do
      lines[l] = 'line ' .. l
    end
    h.write(root .. '/long.txt', lines)
    vim.cmd.edit('long.txt')
    h.wait(function()
      return #painted() == 300
    end)
    vim.cmd('2,4fold')
    view.set_focused(false)
    view.reveal()
    assert.equal(300, #painted())
    view.set_focused(true)
    view.reveal()
    local _, seen = painted()
    assert.is_true(vim.tbl_contains(seen, 1) and vim.tbl_contains(seen, 5))
    assert.is_false(vim.tbl_contains(seen, 2) or vim.tbl_contains(seen, 300))
    vim.cmd('normal! zE')
  end)

  ---Highlights of the moving fog, per row.
  local function mist()
    local out = {}
    local space = api.nvim_create_namespace('fog-mist')
    for _, mark in ipairs(api.nvim_buf_get_extmarks(0, space, 0, -1, { details = true })) do
      out[mark[2] + 1] = (out[mark[2] + 1] or '') .. mark[4].hl_group
    end
    return out
  end

  it('drifts with iris, and tears open once a line is discovered', function()
    start({ animation = { fps = 60, fade = 300 } })
    h.write(root .. '/a.txt', { ('ai '):rep(40), '1', '2', '3', '' })
    require('fog.config').options.effects = nil
    paint.reset()
    vim.cmd.edit('a.txt')
    h.wait(function()
      return mist()[1]
    end, 'no mist')
    local before = mist()
    assert.same({ 1, 5 }, vim.fn.sort(vim.tbl_keys(before)))
    h.wait(function()
      return mist()[1] ~= before[1]
    end, 'it stands still')
    view.reveal()
    assert.same({}, (painted()))
    h.wait(function()
      return next(mist()) == nil
    end, 'it never cleared')
  end)

  ---Text of the popup, once there is one that satisfies `pattern`.
  local function popup(pattern)
    local text
    h.wait(function()
      local win = require('fog.status').window()
      text = win
        and api.nvim_win_is_valid(win)
        and table.concat(api.nvim_buf_get_lines(api.nvim_win_get_buf(win), 0, -1, false), '\n')
      return text and text:find(pattern)
    end, 'no popup with ' .. pattern)
    return text
  end

  ---The lines of the map, with what is pushed to the right of each after it.
  local function map_lines()
    local buf, out = api.nvim_get_current_buf(), api.nvim_buf_get_lines(0, 0, -1, false)
    local ns = api.nvim_create_namespace('fog-minimap')
    for _, mark in ipairs(api.nvim_buf_get_extmarks(buf, ns, 0, -1, { details = true })) do
      if mark[4].virt_text_pos == 'right_align' then
        local text = table.concat(vim.tbl_map(function(chunk)
          return chunk[1]
        end, mark[4].virt_text))
        out[mark[2] + 1] = out[mark[2] + 1] .. ' ' .. vim.trim(text)
      end
    end
    return out
  end

  it('draws nothing but a tint without iris', function()
    start()
    h.write(root .. '/a.txt', { 'ai', '1', '2', '3' })
    vim.cmd.edit('a.txt')
    h.wait(function()
      return #painted() == 1
    end)
    assert.same({}, mist())
    view.reveal()
    assert.same({}, mist())
    assert.same({ 1 }, select(2, painted()))
  end)

  it('never fogs what is typed and saved here', function()
    start()
    vim.cmd.edit('a.txt')
    api.nvim_buf_set_lines(0, 1, 1, false, { 'mine' })
    vim.cmd('silent write')
    settle()
    vim.cmd.edit('fresh.txt')
    api.nvim_buf_set_lines(0, 0, -1, false, { 'also mine' })
    vim.cmd('silent write')
    settle()
    assert.same({}, p:fog())
  end)

  it('fogs what is saved between begin and commit, typed before included', function()
    start()
    vim.cmd.edit('a.txt')
    settle()
    api.nvim_buf_set_lines(0, 0, 0, false, { 'typed before' })
    vim.cmd('Fog begin')
    api.nvim_buf_set_lines(0, 2, 2, false, { 'for somebody else' })
    vim.cmd('silent write')
    settle()
    view.reveal()
    assert.same({ 1, 3 }, (painted()))
    api.nvim_buf_set_lines(0, 3, 3, false, { 'not saved yet' })
    vim.cmd('Fog commit')
    api.nvim_buf_set_lines(0, 4, 4, false, { 'typed after' })
    vim.cmd('silent write')
    settle()
    assert.same({ 1, 3, 4 }, (painted()))
    view.reveal()
    assert.same({}, (painted()))
  end)

  it('takes everything back on rollback, saved or not', function()
    start()
    vim.cmd.edit('a.txt')
    settle()
    vim.cmd('Fog begin')
    api.nvim_buf_set_lines(0, 0, 0, false, { 'saved' })
    vim.cmd('silent write')
    settle()
    assert.same({ 1 }, (painted()))
    api.nvim_buf_set_lines(0, 0, 0, false, { 'saved at the last moment' })
    vim.cmd('silent write')
    api.nvim_buf_set_lines(0, 0, 0, false, { 'not saved' })
    vim.cmd('Fog rollback')
    settle()
    vim.cmd('silent write')
    settle()
    assert.same({}, p:fog())
    assert.same({}, marks())
  end)

  it('keeps what is undiscovered again until the file is opened the next time', function()
    start()
    h.write(root .. '/a.txt', { 'x', '1', '2', 'y', '3' })
    vim.cmd.edit('a.txt')
    h.wait(function()
      return #painted() == 2
    end)
    view.reveal()
    assert.same({}, (painted()))
    vim.cmd('1Fog undiscover')
    assert.same({ 1 }, (painted()))
    vim.cmd('Fog undiscover file')
    assert.same({ 1, 4 }, (painted()))
    vim.cmd('Fog status')
    popup('stays like this until you open the file again')
    view.reveal()
    vim.cmd('split | split')
    view.reveal()
    assert.same({ 1, 4 }, (painted()))
    vim.cmd('only | edit deep/er/b.txt | edit a.txt')
    settle()
    view.reveal()
    assert.same({}, (painted()))
  end)

  it('takes the last acknowledgement back', function()
    start()
    h.write(root .. '/a.txt', { 'x', '1', '2', '3' })
    vim.cmd.edit('a.txt')
    h.wait(function()
      return #painted() == 1
    end)
    vim.cmd('Fog! ack file')
    assert.same({}, marks())
    vim.cmd('Fog')
    api.nvim_feedkeys('u', 'x', false)
    assert.same({ '▾ a.txt ▓ 1', '  ▓ 1  x' }, map_lines())
    vim.cmd('Fog map close')
    assert.same({ 1 }, (painted()))
  end)

  it('reloads without losing an announcement or the origin of unsaved text', function()
    start()
    vim.cmd.edit('a.txt')
    settle()
    vim.cmd('Fog begin')
    api.nvim_buf_set_lines(0, 0, 0, false, { 'for later' })
    vim.cmd('silent write')
    vim.cmd.split('deep/er/b.txt')
    api.nvim_buf_set_lines(0, 0, 0, false, { 'mine' })
    local before, options = package.loaded['fog'], require('fog.config').given
    vim.cmd('Fog reload')
    local modules = { fog, project, view, paint }
    fog, project = require('fog'), require('fog.project')
    view, paint = require('fog.view'), require('fog.paint')
    assert.are_not.equal(before, fog)
    assert.equal(options, require('fog.config').given)
    p = project.get(root)
    settle()
    assert.is_truthy(p.tx)
    vim.cmd('Fog commit')
    vim.cmd('silent write')
    settle()
    assert.equal('1...', h.states(p, 'a.txt', 4))
    assert.equal('1.', h.states(p, 'deep/er/b.txt', 2))
    vim.cmd('only!')

    -- A version that does not load must not leave the editor without any.
    package.preload['fog.align'] = function()
      error('broken on purpose')
    end
    local notify, said = vim.notify, nil
    vim.notify = function(message)
      said = message
    end
    vim.cmd('Fog reload')
    vim.notify, package.preload['fog.align'] = notify, nil
    assert.truthy(said:find('broken on purpose', 1, true))
    assert.equal(fog, require('fog'))
    assert.is_truthy(fog.current())
    assert.equal(4, #modules)
  end)

  it('only tells a Neovim of this user to reload', function()
    start()
    local private, shared = vim.fn.tempname(), vim.fn.tempname()
    vim.fn.mkdir(private)
    vim.fn.mkdir(shared)
    vim.uv.fs_chmod(private, 448)
    vim.uv.fs_chmod(shared, 511)
    h.write(private .. '/file', { 'no socket' })
    local ours = vim.fn.serverstart(private .. '/ours')
    local planted = vim.fn.serverstart(shared .. '/planted')
    local serverlist, sockconnect, asked = vim.fn.serverlist, vim.fn.sockconnect, {}
    vim.fn.serverlist = function()
      return { ours, planted, private .. '/file', private .. '/gone' }
    end
    vim.fn.sockconnect = function(_, server)
      table.insert(asked, server)
      return 0
    end
    local ok, err = pcall(fog.reload, true)
    vim.fn.serverlist, vim.fn.sockconnect = serverlist, sockconnect
    vim.fn.serverstop(ours)
    vim.fn.serverstop(planted)
    fog, project = require('fog'), require('fog.project')
    view, paint = require('fog.view'), require('fog.paint')
    assert(ok, err)
    assert.same({ ours }, asked)
  end)

  it('reloads every Neovim from a shell, older versions and the earlier name included', function()
    -- Its own runtime directory, so no other Neovim is found or told.
    local run, data = vim.fn.tempname(), vim.fn.tempname()
    vim.fn.mkdir(run, 'p', 448)
    -- The tests move into the project they make, so not from the working directory.
    local plugin = vim.fs.root(debug.getinfo(1, 'S').source:sub(2), 'bin')
    local env = { XDG_RUNTIME_DIR = run }
    local old = vim.fn.jobstart(
      { 'nvim', '--headless', '--clean', '--noplugin', '--cmd', 'set rtp^=' .. plugin },
      { env = env }
    )
    local socket
    h.wait(function()
      socket = vim.fn.glob(run .. '/nvim.*', true, true)[1]
      return socket ~= nil
    end)
    local channel = vim.fn.sockconnect('pipe', socket, { rpc = true })
    -- What a version under the earlier name, from before the reload command,
    -- leaves loaded.
    vim.rpcrequest(
      channel,
      'nvim_exec_lua',
      "package.loaded['fog-of-war'] = { disable = function() end } "
        .. "package.loaded['fog-of-war.config'] = { options = { data = ... } }",
      { data }
    )
    local out = vim.fn.system({ 'env', 'XDG_RUNTIME_DIR=' .. run, plugin .. '/bin/fog', 'reload' })
    local reloaded
    h.wait(function()
      reloaded = vim.rpcrequest(
        channel,
        'nvim_exec_lua',
        "return package.loaded['fog-of-war'] == nil and package.loaded['fog'].reload ~= nil "
          .. 'and vim.api.nvim_get_commands({}).Fog ~= nil',
        {}
      )
      return reloaded
    end)
    vim.fn.chanclose(channel)
    vim.fn.jobstop(old)
    assert.equal('fog: told 1 Neovim\n', out)
    assert.is_true(reloaded)
  end)

  it('fogs what was saved while it was off', function()
    start()
    vim.cmd.edit('a.txt')
    fog.disable()
    api.nvim_buf_set_lines(0, 1, 1, false, { 'unwatched' })
    vim.cmd('silent write')
    fog.enable()
    h.wait(function()
      return #painted() == 1
    end)
  end)

  it('reacts to the fog command and reloads the buffer', function()
    start()
    vim.o.autoread = true
    vim.cmd.edit('a.txt')
    settle()
    local env = { FOG_DATA = require('fog.config').options.data }
    assert.equal(0, vim.system({ fog.cli(), 'begin', root }, { env = env }):wait().code)
    h.wait(function()
      return require('fog.writers').active(root)
    end)
    h.write(root .. '/a.txt', { '1', '2', '3', 'ai' })
    assert.equal(0, vim.system({ fog.cli(), 'write', 'off', root }, { env = env }):wait().code)
    h.wait(function()
      return vim.deep_equal({ 4 }, (painted()))
    end, 'the write was not noticed')
    assert.equal('ai', api.nvim_buf_get_lines(0, 3, 4, false)[1])
    assert.is_false(require('fog.writers').active(root))
  end)

  it('lists every place in the minimap, jumps and acknowledges there', function()
    start()
    h.write(root .. '/a.txt', { '1', 'ai', '2', '3' })
    h.write(root .. '/deep/er/b.txt', { 'b', 'ai' })
    fog.sync(0)
    h.wait(function()
      return #p:fog() == 2
    end)
    settle()
    vim.cmd('Fog')
    local map = api.nvim_get_current_win()
    assert.same({
      '▾ deep/er/ ▓ 1',
      '  ▾ b.txt ▓ 1',
      '    ▓ 2  ai',
      '▾ a.txt ▓ 1',
      '  ▓ 2  ai',
    }, map_lines())

    api.nvim_win_set_cursor(0, { 1, 0 })
    api.nvim_feedkeys('o', 'x', false)
    assert.equal(3, api.nvim_buf_line_count(0))
    api.nvim_feedkeys('a', 'x', false)
    assert.equal(2, #p:fog())
    api.nvim_feedkeys('A', 'x', false)
    assert.equal(1, #p:fog())

    api.nvim_win_set_cursor(0, { 2, 0 })
    api.nvim_feedkeys(vim.keycode('<CR>'), 'x', false)
    -- It goes there and stays open beside it.
    assert.is_true(api.nvim_win_is_valid(map))
    assert.equal(root .. '/a.txt', api.nvim_buf_get_name(0))
    assert.equal(2, api.nvim_win_get_cursor(0)[1])
  end)

  it('keeps the minimap until it is closed on purpose', function()
    start()
    h.write(root .. '/a.txt', { '1', 'ai' })
    vim.cmd.edit('a.txt')
    local file = api.nvim_get_current_win()
    vim.cmd('Fog')
    local map = api.nvim_get_current_win()
    api.nvim_feedkeys('q', 'x', false)
    api.nvim_feedkeys(vim.keycode('<Esc>'), 'x', false)
    api.nvim_set_current_win(file)
    vim.cmd('Fog status')
    assert.is_true(api.nvim_win_is_valid(map), 'q, <Esc> or other windows close it')
    vim.cmd('Fog map close')
    assert.is_false(api.nvim_win_is_valid(map))
    vim.cmd('Fog')
    map = api.nvim_get_current_win()
    vim.cmd('Fog')
    assert.is_false(api.nvim_win_is_valid(map), 'running it again closes it')
    vim.cmd('Fog')
    vim.cmd('quit')
    vim.cmd('Fog')
    assert.is_true(
      api.nvim_win_is_valid(api.nvim_get_current_win()) and api.nvim_get_current_win() ~= file,
      'after :q it opens again'
    )
    vim.cmd('Fog timeline')
    assert.truthy(api.nvim_buf_get_lines(0, 0, 1, false)[1]:find('^batch'), 'the map switches to the timeline')
    vim.cmd('Fog timeline')
    assert.equal(file, api.nvim_get_current_win(), 'the timeline again closes it')

    -- A split, which the keys that move between windows reach.
    vim.cmd('Fog')
    map = api.nvim_get_current_win()
    assert.equal('', api.nvim_win_get_config(map).relative)
    assert.truthy(vim.wo[map].winbar:find('fog', 1, true))
    vim.cmd('wincmd h')
    assert.equal(file, api.nvim_get_current_win())
    vim.cmd('wincmd l')
    assert.equal(map, api.nvim_get_current_win())
    vim.cmd('Fog map close')
    vim.cmd('Fog map horizontal')
    assert.equal(vim.o.columns, api.nvim_win_get_width(0), 'horizontal spans the bottom')
    vim.cmd('Fog map close')
  end)

  it('makes a burst of finds one step, and shows them apart on b', function()
    start({ timeline = { burst = 10 } })
    vim.cmd.edit('a.txt')
    for i = 1, 3 do
      h.write(root .. '/n' .. i .. '.txt', { 'new' })
      fog.sync(0)
      h.wait(function()
        return #p:fog() >= i
      end)
      settle()
    end
    vim.cmd('Fog timeline')
    local function text()
      return table.concat(api.nvim_buf_get_lines(0, 0, -1, false), '\n')
    end
    assert.truthy(text():find('3 places in 3 files new, 3 finds in a row', 1, true))
    api.nvim_feedkeys('b', 'x', false)
    assert.falsy(text():find('in a row', 1, true))
    assert.truthy(text():find('  3  1 place in 1 file new', 1, true))
    api.nvim_feedkeys('b', 'x', false)
    assert.truthy(text():find('in a row', 1, true))
    -- Every key of the view along its bottom.
    local legend
    for _, w in ipairs(api.nvim_tabpage_list_wins(0)) do
      local config = api.nvim_win_get_config(w)
      if config.relative == 'win' and config.win == api.nvim_get_current_win() then
        legend = table.concat(api.nvim_buf_get_lines(api.nvim_win_get_buf(w), 0, -1, false), '\n')
      end
    end
    assert.truthy(legend and legend:find('b bursts', 1, true), 'no legend at the bottom')
    assert.truthy(legend:find(':q close', 1, true))
    vim.cmd('Fog timeline')
  end)

  it('walks from place to place across files', function()
    start()
    h.write(root .. '/a.txt', { 'ai', '1', '2', 'ai', '3' })
    h.write(root .. '/deep/er/b.txt', { 'b', 'ai' })
    vim.cmd.edit('a.txt')
    h.wait(function()
      return #p:fog() == 2
    end)
    local visited = {}
    for _ = 1, 3 do
      vim.cmd('Fog next')
      visited[#visited + 1] = vim.fs.basename(api.nvim_buf_get_name(0)) .. api.nvim_win_get_cursor(0)[1]
    end
    vim.cmd('Fog prev')
    assert.same({ 'a.txt4', 'b.txt2', 'a.txt1' }, visited)
    assert.equal('b.txt', vim.fs.basename(api.nvim_buf_get_name(0)))
  end)

  it('covers everything on request', function()
    start()
    vim.cmd('Fog! cover all')
    h.wait(function()
      return p:unopened().count == 2
    end)
    local visited = {}
    for _ = 1, 2 do
      vim.cmd('Fog next')
      local from = #visited
      h.wait(function()
        visited[from + 1] = vim.fs.basename(api.nvim_buf_get_name(0))
        return visited[from + 1] ~= '' and visited[from + 1] ~= visited[from]
      end)
    end
    assert.same({ 'a.txt', 'b.txt' }, visited)
    vim.cmd('Fog! ack all')
    assert.same({ {}, 0 }, { p:fog(), p:unopened().count })
  end)

  it('asks before covering, and needs to be told what to cover', function()
    start()
    local confirm, asked, answer = vim.fn.confirm, 0, 2
    vim.fn.confirm = function()
      asked = asked + 1
      return answer
    end
    local ok, err = pcall(function()
      vim.cmd('Fog cover')
      assert.truthy(api.nvim_buf_get_name(0):find('help/cover', 1, true))
      vim.cmd.close()
      vim.cmd('Fog cover all')
      h.wait(function()
        return asked == 1
      end)
      settle()
      assert.same({}, p:fog())
      answer = 1
      vim.cmd('Fog cover all')
      h.wait(function()
        return p:unopened().count == 2
      end)
    end)
    vim.fn.confirm = confirm
    assert(ok, err)
  end)

  it('reports what a sync found in one line', function()
    start()
    local notify, said = vim.notify, nil
    vim.notify = function(message)
      said = message
    end
    local function survey()
      said = nil
      vim.cmd('Fog sync')
      h.wait(function()
        return said
      end)
      return said
    end
    local ok, err = pcall(function()
      h.write(root .. '/a.txt', { 'x', '1', '2', 'y', '3' })
      assert.equal('fog: 1 file changed, 2 new ranges. 2 ranges in 1 file undiscovered in total', survey())
      assert.equal('fog: no changes found. 2 ranges in 1 file undiscovered in total', survey())
    end)
    vim.notify = notify
    assert(ok, err)
  end)

  it('gives contributors their own colour unless told not to', function()
    start()
    h.write(root .. '/a.txt', { 'jane', '1', '2', '3' })
    h.commit_as(root, 'jane@example.com', 'Jane')
    vim.cmd.edit('a.txt')
    h.wait(function()
      return ((p:latest('a.txt') or { marks = {} }).marks[1] or {}).a == 'jane@example.com'
    end)
    h.wait(function()
      return marks()[1][4].sign_hl_group ~= paint.groups('local').sign
    end)
    start({ contributors = { enabled = false, colors = {} } })
    assert.equal(paint.groups('local'), paint.groups('jane@example.com'))
  end)

  it('explains a line: state, author, commit, block and what is left', function()
    start()
    h.write(root .. '/a.txt', { 'jane', 'jane2', '1', '2', '3' })
    h.commit_as(root, 'jane@example.com', 'Jane')
    h.write(root .. '/deep/er/b.txt', { 'b', 'ai' })
    vim.cmd.edit('a.txt')
    h.wait(function()
      return #painted() == 2 and #p:fog() == 2
    end)
    settle()
    -- An unsaved line above must not shift what blame is asked about.
    api.nvim_buf_set_lines(0, 0, 0, false, { 'typed' })
    api.nvim_win_set_cursor(0, { 3, 0 })
    vim.cmd('Fog status')
    local text = popup('Undiscovered')
    assert.truthy(text:find('Jane <jane@example.com>', 1, true))
    assert.truthy(text:find('%x%x%x%x%x%x%x%x change, %d%d%d%d%-%d%d%-%d%d'))
    assert.truthy(text:find('2-3, 2 lines', 1, true))
    assert.truthy(text:find('place 1 of 1 in this file, 2 in the project', 1, true))

    -- It follows what happens while it is open, and the cursor.
    vim.cmd('2,3Fog ack')
    text = popup('Known: nothing')
    assert.truthy(text:find('0 places in this file, 1 in the project', 1, true))
    assert.truthy(text:find('Acked +%d%d%d%d%-%d%d%-%d%d %d%d:%d%d'))
    assert.truthy(text:find('Found +[%d: -]+  batch 2, step %d'))
    api.nvim_win_set_cursor(0, { 1, 0 })
    api.nvim_exec_autocmds('CursorMoved', {})
    popup('typed here, not saved yet')
    -- Asked again about what it shows, it moves into it.
    local file = api.nvim_get_current_win()
    vim.cmd('Fog status')
    assert.equal(require('fog.status').window(), api.nvim_get_current_win())
    vim.cmd('wincmd p')
    assert.equal(file, api.nvim_get_current_win())
  end)

  it('keeps the explanation up to date while it is open', function()
    start()
    h.write(root .. '/a.txt', { 'x', '1', '2', '3' })
    vim.cmd.edit('a.txt')
    h.wait(function()
      return #painted() == 1
    end)
    settle()
    vim.cmd('Fog status')
    local text = popup('Undiscovered')
    assert.truthy(text:find('2 of 2 files opened or known', 1, true))
    assert.truthy(text:find('Since +%d%d%d%d%-%d%d%-%d%d %d%d:%d%d, when fog first looked at this project'))
    assert.truthy(text:find('\n +it took %d+ ms to generate and render this popup$'))
    assert.falsy(text:find('Pause', 1, true))
    assert.truthy(text:find('Follow +2 acknowledged files by line, in '))
    view.reveal()
    popup('Discovered: seen')
    p.work.walk = { done = 50, total = 200 }
    popup('▓▓▓░░░░░░░░░  25%%  50 of 200 files listed')
    p.work.walk = nil
    popup('Since')
    vim.cmd.enew()
    vim.cmd('Fog status')
    popup('0 undiscovered, 1 discovered, 0 files never opened')
  end)

  it('follows the cursor, and closes on insert mode, another window and a command line', function()
    start()
    h.write(root .. '/a.txt', { 'x', '1', '2', 'y', 'z' })
    vim.cmd.edit('a.txt')
    h.wait(function()
      return #painted() == 3
    end)
    settle()
    local status = require('fog.status')
    local function title()
      local win = status.window()
      return win and api.nvim_win_get_config(win).title[1][1]
    end
    api.nvim_win_set_cursor(0, { 1, 0 })
    vim.cmd('Fog status')
    popup('Undiscovered')
    assert.equal(' fog 1 ', title())
    -- Moving inside the block keeps it; moving out of it shows the next one.
    api.nvim_win_set_cursor(0, { 2, 0 })
    vim.api.nvim_exec_autocmds('CursorMoved', {})
    h.wait(function()
      return title() == ' fog 2 '
    end, 'it did not follow to line 2')
    popup('nothing to do here')
    api.nvim_win_set_cursor(0, { 4, 0 })
    vim.api.nvim_exec_autocmds('CursorMoved', {})
    h.wait(function()
      return title() == ' fog 4 '
    end, 'it did not follow to line 4')
    local win = status.window()
    api.nvim_win_set_cursor(0, { 5, 0 })
    vim.api.nvim_exec_autocmds('CursorMoved', {})
    vim.wait(100)
    assert.equal(win, status.window(), 'the same block reopened it')
    assert.equal(' fog 4 ', title())

    vim.api.nvim_exec_autocmds('InsertEnter', {})
    assert.is_nil(status.window(), 'insert mode kept it')
    vim.cmd('Fog status')
    popup('Undiscovered')
    api.nvim_feedkeys(':echo', 'nx', false)
    h.wait(function()
      return status.window() == nil
    end, 'a command line kept it')
    vim.cmd('Fog status')
    popup('Undiscovered')
    local file = api.nvim_get_current_win()
    api.nvim_feedkeys(':Fog status\r', 'x', false)
    h.wait(function()
      return status.window() ~= nil and status.window() == api.nvim_get_current_win()
    end, 'typing :Fog status again did not move into it')
    api.nvim_set_current_win(file)
    vim.cmd('Fog status')
    popup('Undiscovered')
    vim.cmd('split')
    vim.cmd.enew()
    h.wait(function()
      return status.window() == nil
    end, 'another window kept it')
  end)

  it('closes with q from either window, the button and :q, and gives q back', function()
    start({ status = { hover = true, close = false } })
    h.write(root .. '/a.txt', { 'x', '1', '2' })
    vim.cmd.edit('a.txt')
    h.wait(function()
      return #painted() == 1
    end)
    settle()
    local status = require('fog.status')
    local mine = false
    vim.keymap.set('n', 'q', function()
      mine = true
    end, { buffer = 0 })
    local moving = vim.o.mousemoveevent
    api.nvim_win_set_cursor(0, { 1, 0 })

    -- From the window it is about.
    vim.cmd('Fog status')
    popup('Undiscovered')
    assert.is_true(vim.o.mousemoveevent, 'hover needs mouse moves')
    api.nvim_feedkeys('q', 'x', false)
    assert.is_nil(status.window())
    assert.equal(moving, vim.o.mousemoveevent)
    api.nvim_feedkeys('q', 'x', false)
    assert.is_true(mine, 'its own q came back')

    -- From inside, with q, with <CR> on the button, with :q.
    for _, way in ipairs({ 'q', 'button', 'quit' }) do
      vim.cmd('Fog status')
      popup('Undiscovered')
      vim.cmd('Fog status')
      local win = status.window()
      assert.equal(win, api.nvim_get_current_win(), 'running it again moves in')
      if way == 'button' then
        local first = api.nvim_buf_get_lines(0, 0, 1, false)[1]
        assert.truthy(first:find('%[q%]$'), 'the button is in the top right corner')
        api.nvim_win_set_cursor(0, { 1, #first - 2 })
        api.nvim_feedkeys(vim.keycode('<CR>'), 'x', false)
      elseif way == 'quit' then
        local file = vim.fn.win_getid(vim.fn.winnr('#'))
        api.nvim_feedkeys(':quit\r', 'x', false)
        assert.is_true(api.nvim_win_is_valid(file), ':q inside closed the window it is about')
      else
        api.nvim_feedkeys('q', 'x', false)
      end
      h.wait(function()
        return status.window() == nil
      end, way .. ' did not close it')
    end
  end)

  it('lines the next steps up, and sits in the middle of a narrow window', function()
    start()
    h.write(root .. '/a.txt', { 'x', '1', '2' })
    vim.cmd.edit('a.txt')
    h.wait(function()
      return #painted() == 1
    end)
    settle()
    api.nvim_win_set_cursor(0, { 1, 0 })
    vim.cmd('Fog status')
    local lines = vim.split(popup(':Fog ack batch'), '\n')
    local ack, batch
    for i, line in ipairs(lines) do
      ack = line:find(':Fog ack  ', 1, true) and i or ack
      batch = line:find(':Fog ack batch', 1, true) and i or batch
    end
    assert.equal(lines[ack]:find('makes it known', 1, true), lines[batch]:find('does so for all', 1, true))
    assert.equal('', lines[batch + 1], 'a blank line after the steps')
    local win = require('fog.status').window()
    local config = api.nvim_win_get_config(win)
    local room = api.nvim_win_get_width(0)
    if room < api.nvim_win_get_width(win) + 50 then
      assert.equal('win', config.relative)
      local left = config.col
      local right = room - left - api.nvim_win_get_width(win) - 2
      assert.truthy(math.abs(left - right) <= 1, 'not in the middle: ' .. left .. ' and ' .. right)
    end
  end)

  it('burns the status window away as it closes, with iris', function()
    start({ status = { close = 'burn', duration = 200 } })
    h.write(root .. '/a.txt', { 'x', '1', '2' })
    vim.cmd.edit('a.txt')
    h.wait(function()
      return #painted() == 1
    end)
    settle()
    api.nvim_win_set_cursor(0, { 1, 0 })
    local function floats()
      return #vim.tbl_filter(function(w)
        return api.nvim_win_get_config(w).relative ~= ''
      end, api.nvim_list_wins())
    end
    for _, closing in ipairs({ 'q', 'quit' }) do
      vim.cmd('Fog status')
      popup('Undiscovered')
      if closing == 'quit' then
        vim.cmd('Fog status')
        vim.cmd('quit')
      else
        api.nvim_feedkeys('q', 'x', false)
      end
      h.wait(function()
        return require('fog.status').window() == nil and floats() == 1
      end, 'nothing played after ' .. closing)
      h.wait(function()
        return floats() == 0
      end, 'the copy stayed after ' .. closing)
    end
  end)

  it('moves into the status window with the keys that move between windows, that way only', function()
    start()
    h.write(root .. '/a.txt', { 'x', '1', '2', '3' })
    vim.cmd.edit('a.txt')
    h.wait(function()
      return #painted() == 1
    end)
    settle()
    vim.keymap.set('n', '\\j', '<C-w>j')
    local lines = vim.o.lines
    vim.o.lines = 80
    local status, file = require('fog.status'), api.nvim_get_current_win()
    api.nvim_win_set_cursor(0, { 1, 0 })
    vim.cmd('Fog status')
    popup('Undiscovered')
    local win = status.window()
    assert.truthy(api.nvim_win_get_position(win)[1] > 0, 'it should open below the first line')
    api.nvim_feedkeys(vim.keycode('<C-w>k'), 'x', false)
    assert.equal(file, api.nvim_get_current_win(), 'it is not up there')
    api.nvim_feedkeys(vim.keycode('\\j'), 'x', false)
    assert.equal(win, api.nvim_get_current_win(), 'a mapping of <C-w>j did not reach it')
    api.nvim_feedkeys(vim.keycode('<C-w>k'), 'x', false)
    assert.equal(file, api.nvim_get_current_win(), 'back up to the file')
    api.nvim_feedkeys(vim.keycode('<C-w>j'), 'x', false)
    assert.equal(win, api.nvim_get_current_win())
    api.nvim_feedkeys('q', 'x', false)
    assert.equal('<C-W>j', vim.fn.maparg('\\j', 'n'), 'the mapping is not as it was')
    vim.keymap.del('n', '\\j')
    vim.o.lines = lines
  end)

  ---Two batches: a discovered line of the first, an undiscovered one of the second.
  local function two_batches()
    start()
    h.write(root .. '/a.txt', { 'old', '1', '2', '3' })
    vim.cmd.edit('a.txt')
    h.wait(function()
      return #painted() == 1
    end)
    view.reveal()
    h.write(root .. '/deep/er/b.txt', { 'b', 'other' })
    vim.cmd('Fog sync')
    h.wait(function()
      return #p:fog() == 2
    end)
    settle()
    -- Any acknowledgement ends a batch.
    p:acknowledge('deep/er/b.txt', true)
    h.write(root .. '/a.txt', { 'old', '1', '2', 'new', '3' })
    vim.o.autoread = true
    vim.cmd.checktime()
    vim.cmd('Fog sync')
    h.wait(function()
      return #painted() == 1
    end)
    settle()
  end

  it('colours batches by age, and acknowledges them by number', function()
    two_batches()
    local group = {}
    for _, mark in ipairs(marks()) do
      group[mark[2] + 1] = mark[4].sign_hl_group
    end
    assert.equal(paint.groups('local', 0).sign, group[4])
    assert.equal(paint.groups('local', 0.25).seen, group[1])
    assert.same({ '2', '3' }, vim.fn.getcompletion('Fog ack batch ', 'cmdline'))
    vim.cmd('Fog timeline')
    local list = table.concat(api.nvim_buf_get_lines(0, 0, -1, false), '\n')
    assert.truthy(list:find('batch 3 ▓1  ', 1, true))
    assert.truthy(list:find('\nbatch 2 ░1  ', 1, true))
    vim.fn.search('^batch 2')
    api.nvim_feedkeys('a', 'x', false)
    assert.truthy(table.concat(api.nvim_buf_get_lines(0, 0, -1, false), '\n'):find('\nbatch 2  ', 1, true))
    vim.cmd('Fog timeline')
    assert.equal('...1.', h.states(p, 'a.txt', 5))
    vim.cmd('Fog undo')
    assert.equal('2..1.', h.states(p, 'a.txt', 5))
    api.nvim_win_set_cursor(0, { 4, 0 })
    vim.cmd('Fog! ack batch')
    assert.equal('2....', h.states(p, 'a.txt', 5))
    vim.cmd('Fog ack batch 1-9')
    assert.same({}, p:fog())
  end)

  it('points out the change in question, next to the rest of its batch', function()
    two_batches()
    local function pointed()
      return vim.tbl_map(function(mark)
        return mark[2] + 1
      end, api.nvim_buf_get_extmarks(0, api.nvim_create_namespace('fog-selected'), 0, -1, {}))
    end
    api.nvim_win_set_cursor(0, { 1, 0 })
    vim.cmd('Fog status')
    local text = popup('Batch   2')
    assert.truthy(text:find('2 changes in 2 steps, 1 not acknowledged', 1, true))
    assert.truthy(text:find('step 1\n        ▶ ░ a.txt  1\n', 1, true))
    assert.truthy(text:find('step 2\n          ✓ deep/er/b.txt  2\n', 1, true))
    assert.same({ 1 }, pointed())
    api.nvim_win_close(require('fog.status').window(), true)
    h.wait(function()
      return #pointed() == 0
    end)
  end)

  it('explains a selection, place by place', function()
    start()
    h.write(root .. '/a.txt', { 'jane', '1', '2', '3' })
    h.commit_as(root, 'jane@example.com', 'Jane')
    h.write(root .. '/a.txt', { 'jane', 'ai', '1', '2', '3' })
    vim.cmd.edit('a.txt')
    h.wait(function()
      return #painted() == 2
    end)
    settle()
    vim.cmd('1,4Fog status')
    local lines = vim.split(popup('4 lines'), '\n')
    assert.truthy(lines[1]:find('^4 lines: ▓ 2 undiscovered, 2 known +%[q%]$'))
    assert.equal('', lines[2])
    assert.truthy(lines[3]:find('^▓ 1  Jane  %x+ change, '))
    assert.truthy(lines[4]:find('^▓ 2  not committed yet'))
    popup(':1,4Fog ack')

    api.nvim_win_set_cursor(0, { 2, 0 })
    vim.cmd('normal! Vj')
    fog.status()
    popup('^2 lines: ▓ 1 undiscovered, 1 known')
    vim.cmd('normal! \27')
  end)

  it('says why a file has nothing to tell, and what counts as one place', function()
    start({ max_file_size = 100 })
    h.write(root .. '/large', { ('x'):rep(200) })
    for file, reason in pairs({ large = 'the whole file is one place', unsaved = 'never saved' }) do
      vim.cmd.edit(file)
      settle()
      vim.cmd('Fog status')
      popup(reason)
    end
  end)

  ---Runs `fn` and returns the errors reported meanwhile.
  local function errors(fn)
    local notify, said = vim.notify, {}
    vim.notify = function(message, level)
      said[#said + 1] = level == vim.log.levels.ERROR and message or nil
    end
    local ok, err = pcall(fn)
    vim.notify = notify
    assert(ok, err)
    return said
  end

  it('survives a file that gets shorter while it is open', function()
    start()
    vim.o.autoread = true
    local lines = {}
    for l = 1, 100 do
      lines[l] = 'line ' .. l
    end
    h.write(root .. '/long.txt', lines)
    vim.cmd.edit('long.txt')
    h.wait(function()
      return #painted() == 100
    end)
    assert.same(
      {},
      errors(function()
        h.write(root .. '/long.txt', { 'line 1', 'other', 'line 3' })
        vim.cmd.checktime()
        h.wait(function()
          return #painted() == 3
        end)
        settle()
      end)
    )
    assert.equal(p:latest('long.txt').text, view.text(0))
  end)

  it('counts the lines of a buffer right, whatever bytes are in them', function()
    start()
    for name, content in pairs({
      binary = 'a\0b\0c\0\0\0\nd\0\n',
      late = ('x\n'):rep(5000) .. 'a\0b\0\0c\n',
      wide = '\255\254' .. vim.iconv('one\ntwo\n\u{0a0a}\u{010a}\nfour\n', 'utf-8', 'utf-16le'),
    }) do
      local file = assert(io.open(root .. '/' .. name, 'wb'))
      file:write(content)
      file:close()
      assert.same(
        {},
        errors(function()
          vim.cmd.edit(name)
          h.wait(function()
            return #painted() > 0
          end, name)
          settle()
        end)
      )
      assert.equal(api.nvim_buf_line_count(0), require('fog.align').count(view.text(0)), name)
    end
  end)

  it('shows the map as it was, step by step', function()
    start()
    h.write(root .. '/a.txt', { 'one', '1', '2', '3' })
    vim.cmd('Fog sync')
    settle()
    vim.wait(1100)
    h.write(root .. '/deep/er/b.txt', { 'b', 'two' })
    vim.cmd('Fog sync')
    settle()
    vim.cmd('Fog! ack all')
    settle()

    local function screen()
      return table.concat(api.nvim_buf_get_lines(0, 0, -1, false), '\n')
    end
    local function press(keys)
      api.nvim_feedkeys(vim.keycode(keys), 'x', false)
      return screen()
    end
    vim.cmd('Fog timeline')
    local list = screen()
    assert.truthy(list:find('^batch 3  nothing new yet\nbatch 2  [%d-]+\n'))
    assert.truthy(list:find('✓  acknowledged 2 lines in 2 files\n'))
    assert.truthy(list:find('  2  1 place in 1 file new\n'))
    assert.truthy(list:find('first visit, 2 files$'))

    assert.equal('Nothing left to explore.', press('t'))
    assert.equal('Nothing left to explore.', press('<lt>'))
    press('<lt>')
    assert.equal('▾ + deep/er/ ▓ 1', (map_lines()[1]:gsub('▾ deep', '▾ + deep')))
    assert.truthy(screen():find('▾ + b.txt', 1, true))
    press('<lt>')
    assert.same({ '▾ + a.txt ▓ 1', '  ▓ 1  ' }, map_lines())
    assert.equal('2 files never opened by then', press('[<lt>'))
    assert.truthy(press('>>>>>>'):find('Nothing left'))
    press('q')
  end)

  it('has help for every command, in a window of its own and in the manual', function()
    local commands = require('fog.commands')
    local manual = table.concat(vim.fn.readfile('/' .. fog.cli():gsub('bin/fog$', 'doc/fog.txt'):sub(2)), '\n')
    local function page()
      return table.concat(api.nvim_buf_get_lines(0, 0, -1, false), '\n')
    end
    local windows = #api.nvim_list_wins()
    vim.cmd('Fog help')
    local overview = page()
    for _, command in ipairs(commands.list) do
      assert.truthy(overview:find(command.usage, 1, true), command.name)
      assert.truthy(command.name == 'map' or manual:find('Fog%[?!?%]? ' .. command.name), command.name)
      vim.cmd('Fog help ' .. command.name)
      assert.truthy(page():find(command.usage .. '\n' .. command.brief, 1, true), command.name)
      assert.truthy(page():find(command.detail[1], 1, true), command.name)
    end
    assert.equal(windows + 1, #api.nvim_list_wins())
    assert.is_false(vim.bo.modifiable)
    api.nvim_feedkeys('q', 'x', false)
    assert.equal(windows, #api.nvim_list_wins())
  end)

  it('completes commands and what they accept', function()
    local function complete(line)
      return vim.fn.getcompletion(line, 'cmdline')
    end
    assert.same({ 'status', 'sync' }, complete('Fog s'))
    assert.same({ 'ack' }, complete('Fog help a'))
    assert.same({ 'undiscover', 'undo' }, complete('Fog und'))
    assert.same({ 'all', 'batch', 'file', 'hunk' }, complete('1,2Fog! ack '))
    assert.same({}, complete('Fog help ack '))
  end)
end)
