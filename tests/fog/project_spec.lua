local config = require('fog.config')
local h = dofile('tests/helpers.lua')
local project = require('fog.project')

describe('project', function()
  local root, p

  ---Another Neovim, or the same one after a restart.
  local function reopen()
    project.all = {}
    return project.get(root)
  end

  local function cover(rev)
    local done
    require('fog.git').spawn(function()
      p:cover(rev)
    end, function(ok, err)
      assert(ok, err)
      done = true
    end)
    h.settle(p, function()
      return done
    end)
  end

  before_each(function()
    config.setup({ data = vim.fn.tempname() })
    project.listeners = {}
    root = h.repo({ ['a.txt'] = { '1', '2', '3', '4', '5' }, ['lib/b.txt'] = { 'b' }, ['.gitignore'] = { 'out' } })
    p = reopen()
    h.sync(p)
  end)

  it('moves what was kept under the earlier name, once', function()
    local defaults, base = config.defaults.data, vim.fn.tempname()
    config.defaults.data = base .. '/fog'
    vim.fn.mkdir(base .. '/fog-of-war/worktrees/a', 'p')
    vim.fn.mkdir(base .. '/fog-of-war/writers', 'p')
    h.write(base .. '/fog-of-war/writers/old', { 'stale' })
    h.write(base .. '/fog-of-war/authors.json', { '{}' })
    -- The script got there first.
    vim.fn.mkdir(base .. '/fog/writers', 'p')
    h.write(base .. '/fog/writers/old', { 'current' })
    local ok, err = pcall(function()
      config.setup({})
      assert.equal(1, vim.fn.isdirectory(base .. '/fog/worktrees/a'))
      assert.equal(1, vim.fn.filereadable(base .. '/fog/authors.json'))
      assert.same({ 'current' }, vim.fn.readfile(base .. '/fog/writers/old'))
      assert.same({ 'stale' }, vim.fn.readfile(base .. '/fog-of-war/writers/old'))
      assert.equal(0, vim.fn.isdirectory(base .. '/fog-of-war/worktrees'))
      vim.fn.delete(base .. '/fog-of-war', 'rf')
      vim.fn.mkdir(base .. '/fog/fresh', 'p')
      config.setup({})
      assert.equal(1, vim.fn.isdirectory(base .. '/fog/fresh'))
    end)
    config.defaults.data = defaults
    config.setup({ data = vim.fn.tempname() })
    assert(ok, err)
  end)

  it('takes everything there on first contact as undiscovered, except what was saved here', function()
    vim.fn.delete(config.options.data, 'rf')
    p = reopen()
    h.save(p, 'a.txt', { '1', '2', 'me', '3', '4', '5' }, { '1', '2', '3', '4', '5' })
    h.sync(p, true)
    assert.equal('11.111', h.states(p, 'a.txt', 6))
    assert.same({ '.gitignore' }, p:unopened_in(''))
    assert.same({ 'lib/b.txt' }, p:unopened_in('lib/'))
    assert.equal(2, p:unopened().count)
    p:acknowledge(nil, true)
    h.sync(p)
    assert.same({ {}, 0 }, { p:fog(), p:unopened().count })
    p = reopen()
    h.sync(p)
    assert.same({ {}, 0 }, { p:fog(), p:unopened().count })
  end)

  it('counts what a sync found, apart from what was there already', function()
    local function survey()
      local changes
      p:sync({
        done = function(_, found)
          changes = found
        end,
      })
      h.wait(function()
        return changes
      end)
      return changes
    end
    h.write(root .. '/a.txt', { 'x', '1', '2', 'y', '3', '4', '5' })
    assert.same({ 2, 1 }, { survey()[1].ranges, #p:fog() })
    h.write(root .. '/a.txt', { 'x', '1', '2', 'y', '3', '4', '5', 'z' })
    assert.equal(1, survey()[1].ranges)
    h.save(p, 'lib/b.txt', { 'b', 'me' }, { 'b' })
    local own = survey()[1]
    assert.same({ 0, true }, { own.ranges, own.own })
    assert.same({}, survey())
  end)

  it('answers everybody who asked while a sync was running', function()
    local answers = 0
    for _ = 1, 3 do
      p:sync({
        done = function()
          answers = answers + 1
        end,
      })
    end
    h.wait(function()
      return answers == 3
    end)
  end)

  it('finds changes made while nothing was running', function()
    h.write(root .. '/a.txt', { '1', '2', 'x', 'y', '3', '4', '5' })
    h.write(root .. '/new.txt', { 'n' })
    h.write(root .. '/out/junk.txt', { 'ignored' })
    p = reopen()
    h.sync(p)
    assert.equal('..11...', h.states(p, 'a.txt', 7))
    assert.equal('1', h.states(p, 'new.txt', 1))
    assert.equal('1', h.states(p, 'out/junk.txt', 1))
    assert.equal(3, #p:fog())
  end)

  it('leaves caches out, as cargo tags its build output', function()
    h.write(root .. '/cache/CACHEDIR.TAG', { 'Signature: 8a477f597d28d172789f06886806bc55' })
    h.write(root .. '/cache/built.txt', { 'b' })
    h.write(root .. '/kept.txt', { 'k' })
    p = reopen()
    h.sync(p)
    local fogged = {}
    for _, place in ipairs(p:fog()) do
      fogged[place.path] = true
    end
    assert.is_true(fogged['kept.txt'])
    assert.is_nil(fogged['cache/built.txt'])
    assert.is_nil(fogged['cache/CACHEDIR.TAG'])
  end)

  it('leaves the repository alone', function()
    local before = h.git(root, { 'count-objects', '-v' }) .. h.git(root, { 'ls-files', '-s' })
    h.write(root .. '/new.txt', { 'n' })
    h.sync(p)
    assert.equal(before, h.git(root, { 'count-objects', '-v' }) .. h.git(root, { 'ls-files', '-s' }))
    assert.equal('?? new.txt', h.git(root, { 'status', '--porcelain' }))
  end)

  it('knows what was saved here, next to what was not', function()
    local foreign = { '1', 'ai', '2', '3', '4', '5' }
    local mine = { '1', 'ai', '2', '3', '4', 'me', '5' }
    h.save(p, 'a.txt', mine, foreign)
    h.sync(p)
    assert.equal('.1.....', h.states(p, 'a.txt', 7))
    assert.is_false(p:unsettled())
  end)

  it('keeps a save that outran the snapshot', function()
    h.write(root .. '/a.txt', { '1', '2', '3', '4', '5', 'ai' })
    p:observe('a.txt', h.print({ '1', '2', '3', '4', '5', 'ai', 'me' }), h.print({ '1', '2', '3', '4', '5', 'ai' }))
    p:sync({
      done = function()
        h.write(root .. '/a.txt', { '1', '2', '3', '4', '5', 'ai', 'me' })
      end,
    })
    h.wait(function()
      return not p.busy and not p:unsettled()
    end)
    assert.equal('.....1.', h.states(p, 'a.txt', 7))
  end)

  it('corrects another instance that took our save as foreign', function()
    local mine = { '1', '2', '3', '4', '5', 'me' }
    h.save(p, 'a.txt', mine, { '1', '2', '3', '4', '5' })
    local other = reopen()
    h.sync(other)
    assert.equal('.....1', h.states(other, 'a.txt', 6))
    h.sync(p)
    assert.equal('......', h.states(p, 'a.txt', 6))
  end)

  it('marks what is saved under an announcement as new, and takes it back', function()
    local old = { '1', '2', '3', '4', '5' }
    h.save(p, 'a.txt', { '1', '2', '3', '4', '5', 'me' }, old, 'tx')
    h.write(root .. '/lib/b.txt', { 'b', 'ai' })
    h.sync(p)
    assert.equal('.....1', h.states(p, 'a.txt', 6))
    h.save(p, 'a.txt', { '1', '2', '3', '4', '5', 'me', 'me2' }, { '1', '2', '3', '4', '5', 'me' }, 'tx')
    assert.equal(1, p:rollback('tx'))
    h.sync(p)
    assert.equal('.......', h.states(p, 'a.txt', 7))
    assert.equal('.1', h.states(p, 'lib/b.txt', 2))
  end)

  it('remembers states across restarts and branches', function()
    local long = { '1', '2', '3', '4', '5', 'x', 'y' }
    h.git(root, { 'checkout', '-q', '-b', 'topic' })
    h.write(root .. '/a.txt', long)
    h.commit_as(root, 'jane@example.com', 'Jane')
    h.sync(p)
    assert.is_true(p:advance('a.txt', h.print(long), { [6] = true }, 2))
    assert.is_true(p:advance('a.txt', h.print(long), { [7] = true }, 0))
    p = reopen()
    h.git(root, { 'checkout', '-q', 'main' })
    h.sync(p)
    assert.same({}, p:fog())
    h.git(root, { 'checkout', '-q', 'topic' })
    h.sync(p)
    assert.equal('.....2.', h.states(p, 'a.txt', 7))
  end)

  it('does not fog our own lines when they come back through a merge', function()
    h.git(root, { 'checkout', '-q', '-b', 'topic' })
    local mine = { '1', '2', '3', '4', '5', 'me' }
    h.save(p, 'a.txt', mine, { '1', '2', '3', '4', '5' })
    h.git(root, { 'commit', '-qam', 'mine' })
    h.sync(p)
    h.git(root, { 'checkout', '-q', 'main' })
    h.write(root .. '/a.txt', { 'jane', '1', '2', '3', '4', '5' })
    h.commit_as(root, 'jane@example.com')
    h.sync(p)
    h.git(root, { 'merge', '-q', '--no-edit', 'topic' })
    h.sync(p)
    assert.equal('1......', h.states(p, 'a.txt', 7))
  end)

  it('names contributors, and the local user for everything else', function()
    h.write(root .. '/a.txt', { 'jane', '1', '2', '3', '4', '5' })
    h.commit_as(root, '12+Jane@users.noreply.github.com', 'Jane')
    h.write(root .. '/lib/b.txt', { 'b', 'mine' })
    h.git(root, { 'commit', '-qam', 'own' })
    h.write(root .. '/new.txt', { 'uncommitted' })
    h.sync(p)
    assert.equal('jane@users.noreply.github.com', p:latest('a.txt').marks[1].a)
    assert.equal('local', p:latest('lib/b.txt').marks[2].a)
    assert.equal('local', p:latest('new.txt').marks[1].a)
  end)

  it('follows a rename', function()
    h.git(root, { 'mv', 'a.txt', 'moved.txt' })
    h.write(root .. '/moved.txt', { '1', '2', '3', '4', '5', 'x' })
    h.sync(p)
    assert.equal('.....1', h.states(p, 'moved.txt', 6))
    assert.equal(1, #p:fog())
  end)

  it('acknowledges what was seen, and the rest only when forced', function()
    h.write(root .. '/a.txt', { 'x', 'y', '1', '2', '3', '4', '5' })
    h.write(root .. '/lib/b.txt', { 'b', 'c' })
    h.sync(p)
    p:advance('a.txt', h.print({ 'x', 'y', '1', '2', '3', '4', '5' }), { [1] = true }, 2)
    assert.same({ lines = 1, files = 0, left_lines = 2, left_files = 0 }, p:acknowledge(nil, false))
    assert.equal('.1.....', h.states(p, 'a.txt', 7))
    assert.same({ lines = 1, files = 0, left_lines = 0, left_files = 0 }, p:acknowledge('lib', true))
    assert.equal(1, #p:fog())
  end)

  it('covers a project since a revision', function()
    h.write(root .. '/a.txt', { '1', '2', '3', '4', '5', 'x' })
    h.git(root, { 'commit', '-qam', 'more' })
    h.sync(p)
    p:acknowledge(nil, true)
    cover(h.git(root, { 'rev-parse', 'HEAD~^{tree}' }))
    assert.equal('.....1', h.states(p, 'a.txt', 6))
    assert.equal(1, #p:fog())
    p = reopen()
    assert.equal(1, #p:fog())
  end)

  it('takes binaries, empty and oversized files as a single place', function()
    config.options.max_file_size = 100
    vim.fn.writefile({ 'a\nb', 'c' }, root .. '/bin.dat', 'b')
    h.write(root .. '/a.txt', { ('x'):rep(200), 'y' })
    vim.fn.writefile({}, root .. '/empty')
    h.sync(p)
    assert.same(
      { { 'a.txt', 1 }, { 'bin.dat', 1 }, { 'empty', 1 } },
      vim.tbl_map(function(file)
        return { file.path, file.hunks[1].last }
      end, p:fog())
    )
    local text = h.print({ ('x'):rep(200), 'y' })
    assert.equal(1, p:marks('a.txt', text)[2].s)
    p:advance('a.txt', text, { [2] = true }, 0)
    assert.equal(0, p:marks('a.txt', text)[1].s)
    h.write(root .. '/a.txt', { ('x'):rep(200), 'z' })
    h.sync(p)
    assert.equal(1, p:marks('a.txt', text)[1].s)
  end)

  it('counts everything, ignored files and secrets included, and works without git', function()
    h.write(root .. '/.env', { 'TOKEN=1' })
    h.write(root .. '/.gitignore', { 'out', '.env' })
    h.sync(p)
    p:acknowledge(nil, true)
    h.write(root .. '/.env', { 'TOKEN=1', 'OTHER=2' })
    h.sync(p)
    assert.equal('.1', h.states(p, '.env', 2))
    local stored = vim.system({ 'grep', '-ra', 'TOKEN', config.options.data }):wait()
    assert.equal(1, stored.code)

    root = vim.uv.fs_realpath(vim.fn.fnamemodify(vim.fn.tempname(), ':h')) .. '/' .. vim.fn.rand()
    h.write(root .. '/plain.txt', { '1' })
    h.write(root .. '/sub/deep.txt', { '1' })
    p = reopen()
    h.sync(p)
    h.write(root .. '/plain.txt', { '1', '2' })
    h.sync(p)
    assert.equal('.1', h.states(p, 'plain.txt', 2))
    assert.equal('local', p:latest('plain.txt').marks[2].a)
    assert.same({ root, 'sub/deep.txt', false }, { project.locate(root .. '/sub/deep.txt') })
  end)

  it('follows only the directory of a file that belongs to nothing', function()
    local lone = vim.uv.fs_realpath(vim.fn.fnamemodify(vim.fn.tempname(), ':h')) .. '/' .. vim.fn.rand()
    h.write(lone .. '/x.conf', { '1' })
    h.write(lone .. '/below/y', { '1' })
    local at, rel, flat = project.locate(lone .. '/x.conf')
    assert.same({ lone, 'x.conf', true }, { at, rel, flat })
    p = project.get(at, flat)
    h.sync(p, true)
    assert.equal(1, p:unopened().count)
    assert.is_nil(project.around(vim.env.HOME, true))
    assert.is_nil(project.around('/', true))
  end)

  it('keeps a flood of new files by where they are', function()
    for i = 1, 250 do
      h.write(('%s/vendor/%d/f%d'):format(root, i % 5, i), { 'x' })
    end
    h.sync(p)
    assert.same({ {}, 250 }, { p:fog(), p:unopened().count })
    assert.same({ '', 'vendor/' }, vim.fn.sort(vim.tbl_keys(p.state.rules)))
    assert.equal(50, #p:unopened_in('vendor/0/'))
    assert.same({ lines = 0, files = 50, left_lines = 0, left_files = 0 }, p:acknowledge('vendor/0', true))
    h.settle(p)
    assert.equal(200, p:unopened().count)
    h.write(root .. '/vendor/0/f5', { 'x', 'y' })
    h.sync(p)
    assert.equal('.1', h.states(p, 'vendor/0/f5', 2))
    h.git(root, { 'mv', '-k', 'a.txt', 'moved.txt' })
    vim.uv.fs_rename(root .. '/vendor', root .. '/third')
    h.sync(p)
    assert.equal(200, p:unopened().count)
    assert.equal('.....', h.states(p, 'moved.txt', 5))
    assert.equal('.1', h.states(p, 'third/0/f5', 2))
  end)

  it('dates what happens to a line, and files it into batches', function()
    local clock, time = os.time, 1000
    os.time = function(...) -- luacheck: ignore
      return select('#', ...) > 0 and clock(...) or time
    end
    local ok, err = pcall(function()
      vim.fn.delete(config.options.data, 'rf')
      p = reopen()
      h.sync(p, true)
      time = 2000
      p:acknowledge(nil, true)
      h.settle(p)
      time = 3000
      local text = { '1', '2', '3', '4', '5', 'x' }
      h.write(root .. '/a.txt', text)
      h.sync(p)
      time = 4000
      p:advance('a.txt', h.print(text), { [6] = true }, 2)
      time = 5000
      h.write(root .. '/lib/b.txt', { 'b', 'y' })
      h.sync(p)
      time = 6000
      p:acknowledge(nil, false)
      assert.same({ s = 0, a = 'local', n = 3000, d = 4000, k = 6000 }, p:latest('a.txt').marks[6])
      assert.same({ s = 0, n = 1000, k = 2000 }, p:latest('a.txt').marks[1])
    end)
    os.time = clock -- luacheck: ignore
    assert(ok, err)

    p = reopen()
    local events, batches = p.timeline:events(), p.timeline:batches()
    assert.same(
      { { 1000, 2000 }, { 3000, 5000, 6000 }, {} },
      vim.tbl_map(function(batch)
        return vim.tbl_map(function(at)
          return events[at].t
        end, vim.list_extend(vim.list_slice(batch.steps), { batch.ack }))
      end, batches)
    )
    local function paths(at)
      return vim.fn.sort(vim.tbl_keys(p.timeline:map(at).foggy))
    end
    assert.equal(3, p.timeline:map(batches[1].steps[1]).unopened)
    assert.same({ 'a.txt' }, paths(batches[2].steps[1]))
    assert.same({ { 6, 6, 1, 'local', 3000 } }, p.timeline:map(batches[2].steps[1]).foggy['a.txt'])
    assert.same({ { 6, 6, 2, 'local', 3000 } }, p.timeline:map(batches[2].steps[2]).foggy['a.txt'])
    assert.same({ 'a.txt', 'lib/b.txt' }, paths(batches[2].steps[2]))
    assert.same({ 'lib/b.txt' }, paths(batches[2].ack))
    local locate = p.timeline:locator()
    local batch, step = locate(5000)
    assert.same({ 2, 2 }, { batch.index, step })
    assert.same({ 3, 1 }, { locate(7000).index, locate(1500).index })
  end)

  ---Lines a file has on disk, after a save somebody else made.
  local function foreign(rel, lines)
    h.write(root .. '/' .. rel, lines)
    h.sync(p)
  end

  it('takes acknowledgements back one by one, wherever the lines are by now', function()
    foreign('a.txt', { 'x', '1', '2', 'y', '3', '4', '5' })
    p:advance('a.txt', p:latest('a.txt').text, { [1] = true }, 2)
    assert.equal('2..1...', h.states(p, 'a.txt', 7))
    local hunks = p:fog()[1].hunks
    p:acknowledge_lines('a.txt', hunks[1], false)
    p:acknowledge_lines('a.txt', hunks[2], true)
    local batches = #p.timeline:batches()
    assert.equal('.......', h.states(p, 'a.txt', 7))
    h.save(p, 'a.txt', { 'me', 'x', '1', '2', 'y', '3', '4', '5' }, { 'x', '1', '2', 'y', '3', '4', '5' })
    h.sync(p)

    p = reopen()
    assert.equal(1, p:undo().lines)
    assert.equal('....1...', h.states(p, 'a.txt', 8))
    assert.equal(1, p:undo().lines)
    assert.equal('.2..1...', h.states(p, 'a.txt', 8))
    assert.equal(batches - 2, #p.timeline:batches())
    assert.is_nil(p.timeline:batches()[batches - 2].ack)
  end)

  it('takes back having acknowledged files nobody opened', function()
    h.settle(p)
    assert.is_truthy(p.records:get('lib/b.txt'))
    foreign('a.txt', { '1', '2', '3', '4', '5', 'ai' })
    foreign('new.txt', { 'new' })
    p.open['lib/b.txt'] = 1
    local result = p:undo()
    assert.equal(3, result.files)
    assert.equal(0, result.left)
    -- Nobody opened it, but somebody has it on screen.
    assert.equal('1', h.states(p, 'lib/b.txt', 1))
    h.settle(p)
    assert.is_nil(p.records:get('lib/b.txt'))
    assert.is_nil(p.records:get('.gitignore'))
    assert.equal('111111', h.states(p, 'a.txt', 6))
    assert.equal('1', h.states(p, 'new.txt', 1))
    assert.equal(2, p:unopened().count)
    assert.same({ 'lib/b.txt' }, p:unopened_in('lib/'))
    assert.is_nil(p:undo())
    p = reopen()
    h.sync(p)
    assert.equal(2, p:unopened().count)
    assert.is_nil((p.state.sweep or {})[1])
  end)

  it('takes back two sweeping acknowledgements in a row', function()
    foreign('a.txt', { 'ai', '1', '2', '3', '4', '5' })
    p:acknowledge('lib', true)
    p:acknowledge(nil, true)
    h.settle(p)
    assert.same({ {}, 0 }, { p:fog(), p:unopened().count })
    p:undo()
    h.settle(p)
    assert.equal('1.....', h.states(p, 'a.txt', 6))
    assert.equal(0, p:unopened().count)
    p:undo()
    h.settle(p)
    assert.equal(2, p:unopened().count)
    p:acknowledge(nil, true)
    h.settle(p)
    foreign('lib/b.txt', { 'b', 'ai' })
    assert.equal('.1', h.states(p, 'lib/b.txt', 2))
  end)

  it('acknowledges by batch, unopened files included, and takes that back', function()
    vim.fn.delete(config.options.data, 'rf')
    p = reopen()
    h.sync(p, true)
    foreign('a.txt', { '1', '2', '3', '4', '5', 'first' })
    p:acknowledge('lib', true)
    h.settle(p)
    foreign('a.txt', { 'second', '1', '2', '3', '4', '5', 'first' })
    foreign('lib/b.txt', { 'b', 'second' })
    p:advance('lib/b.txt', p:latest('lib/b.txt').text, { [2] = true }, 2)
    foreign('known.txt', { 'second' })
    p:acknowledge('known.txt', true)
    foreign('a.txt', { 'second', '1', '2', '3', '4', '5', 'first', 'third' })

    local shade, order = p:shades()
    assert.same({ 3, 2, 1 }, order)
    local marks = p:latest('a.txt').marks
    local ages = { (shade(marks[8].n)), (shade(marks[1].n)), (shade(marks[2].n)) }
    assert.equal(0, ages[1])
    assert.is_true(ages[1] < ages[2] and ages[2] < ages[3])

    local places, unopened = p:places(2, nil)
    assert.same(
      { 'a.txt 1 1', 'lib/b.txt 2 2', 'known.txt 1 0' },
      vim.tbl_map(function(place)
        return ('%s %d %d'):format(place.path, place.first, place.s)
      end, places)
    )
    assert.equal(0, unopened)
    assert.equal(1, select(2, p:places(1, nil)))

    local result = p:acknowledge(nil, false, { [2] = true })
    assert.same({ 1, 0, 1, 0 }, { result.lines, result.files, result.left_lines, result.left_files })
    assert.equal('11111111', h.states(p, 'a.txt', 8))
    result = p:acknowledge(nil, true, { [1] = true })
    h.settle(p)
    assert.equal(1, result.files)
    assert.equal(0, p:unopened().count)
    assert.equal('1......1', h.states(p, 'a.txt', 8))
    p:undo()
    h.settle(p)
    assert.equal(1, p:unopened().count)
    assert.equal('11111111', h.states(p, 'a.txt', 8))
    p = reopen()
    assert.same({ 3, 2, 1 }, (select(2, p:shades())))
  end)

  it('completes hunks saved without when they were found, whenever they come', function()
    vim.fn.delete(config.options.data, 'rf')
    p = reopen()
    h.sync(p, true)
    p:acknowledge(nil, true)
    h.settle(p)
    foreign('a.txt', { '1', '2', '3', '4', '5', 'new' })
    local found = p:latest('a.txt').marks[6].n
    -- As an editor on an older version writes it, after this one upgraded.
    p.state.foggy['a.txt'][1][5] = nil
    p:commit()
    p = reopen()
    p:reload()
    assert.equal(found, p:fog()[1].hunks[1].n)
    assert.same({ 2 }, (select(2, p:shades())))
    p.state.foggy['a.txt'][1][5] = nil
    assert.equal(0, (p:shades()(nil)))
    assert.is_nil(p:fog()[1].hunks[1].n)
  end)

  it('undiscovers what was discovered, and nothing that was acknowledged', function()
    foreign('a.txt', { 'x', 'y', '1', '2', '3', '4', '5', 'z' })
    local text = p:latest('a.txt').text
    p:advance('a.txt', text, { true, true }, 2)
    p:advance('a.txt', text, { true }, 0)
    assert.equal('.2.....1', h.states(p, 'a.txt', 8))
    assert.same({ 0, 0 }, { p:undiscover('lib') })
    assert.same({ 1, 1 }, { p:undiscover() })
    assert.equal('.1.....1', h.states(p, 'a.txt', 8))
    local mark = reopen():latest('a.txt').marks[2]
    assert.is_nil(mark.d)
    assert.is_true(math.abs(mark.u - os.time()) < 5)
  end)

  it('works in an empty repository', function()
    root = h.repo({ ['only.txt'] = { 'x' } })
    h.git(root, { 'update-ref', '-d', 'HEAD' })
    h.git(root, { 'rm', '-q', '--cached', '-r', '.' })
    vim.fn.delete(root .. '/only.txt')
    p = reopen()
    h.sync(p)
    h.write(root .. '/first.txt', { 'x' })
    h.sync(p)
    assert.equal('1', h.states(p, 'first.txt', 1))
  end)

  it('works in the middle of a conflict', function()
    h.git(root, { 'checkout', '-q', '-b', 'topic' })
    h.write(root .. '/lib/b.txt', { 'theirs' })
    h.commit_as(root, 'jane@example.com')
    h.git(root, { 'checkout', '-q', 'main' })
    h.write(root .. '/lib/b.txt', { 'ours' })
    h.commit_as(root, 'me@example.com')
    h.sync(p)
    vim.system({ 'git', 'merge', 'topic' }, { cwd = root }):wait()
    -- First contact copies an index full of unmerged entries.
    vim.fn.delete(config.options.data, 'rf')
    p = reopen()
    h.sync(p)
    h.write(root .. '/lib/b.txt', { 'ours', 'theirs' })
    h.sync(p)
    assert.equal('..', h.states(p, 'lib/b.txt', 2))
  end)

  it('starts a new worktree from what its sibling knows', function()
    h.write(root .. '/a.txt', { 'seen', '1', '2', '3', '4', '5' })
    h.git(root, { 'commit', '-qam', 'more' })
    h.sync(p)
    p:acknowledge(nil, true)
    h.settle(p)
    local tree = vim.fn.tempname()
    h.git(root, { 'worktree', 'add', '-q', '-b', 'topic', tree })
    h.write(tree .. '/a.txt', { 'seen', '1', '2', '3', '4', '5', 'ai' })
    local sibling = project.get((project.locate(tree .. '/a.txt')))
    h.sync(sibling, true)
    assert.equal('......1', h.states(sibling, 'a.txt', 7))
    assert.equal(1, #sibling:fog())
    assert.same({}, p:fog())
  end)

  it('resolves a file that does not exist yet through a symlink', function()
    local link = vim.fn.tempname()
    assert(vim.uv.fs_symlink(root, link))
    assert.same({ root, 'lib/new.txt', false }, { project.locate(link .. '/lib/new.txt') })
    assert.same({ root, 'a.txt', false }, { project.locate(link .. '/a.txt') })
    assert.is_nil(project.locate(root .. '/.git/config'))
    assert.is_nil(project.locate('/'))
  end)

  it('never runs a command the repository configures', function()
    local proof = vim.fn.tempname()
    local command = ('sh -c "touch %s; cat"'):format(proof)
    local function arm(repo)
      for _, name in ipairs({ 'evil', 'a=b' }) do
        h.git(repo, { 'config', 'filter.' .. name .. '.process', command })
        h.git(repo, { 'config', 'filter.' .. name .. '.clean', command })
        h.git(repo, { 'config', 'filter.' .. name .. '.required', 'true' })
      end
      h.git(repo, { 'config', 'diff.evil.textconv', command })
      h.git(repo, { 'config', 'core.fsmonitor', command })
    end

    local inner = h.repo({ ['s.txt'] = { 's' } })
    h.git(root, { '-c', 'protocol.file.allow=always', 'submodule', '--quiet', 'add', inner, 'sub' })
    h.write(root .. '/.gitattributes', { 'a.txt filter=evil diff=evil', '*.new filter=a=b' })
    h.commit_as(root, 'jane@example.com')
    h.write(root .. '/sub/.gitattributes', { '* filter=evil' })
    h.write(root .. '/sub/s.txt', { 's2' })
    arm(root)
    arm(root .. '/sub')
    h.write(root .. '/a.txt', { '1', '2', '3', '4', '5', 'x' })
    h.write(root .. '/b.new', { 'x' })
    vim.fn.delete(proof)
    p = reopen()
    h.sync(p)
    assert.is_nil(vim.uv.fs_stat(proof))
    assert.equal('.....1', h.states(p, 'a.txt', 6))
    assert.equal('1', h.states(p, 'b.new', 1))
  end)

  it('does not count the time a message waits for the user as a pause', function()
    local git = require('fog.git')
    local longest = git.longest
    git.longest = 0
    git.clock()
    git.aside(vim.uv.sleep, 80)
    git.held()
    local measured = git.longest
    git.longest = longest
    assert.is_true(measured < 40, measured .. ' ms')
  end)

  it('does not run git when no environment reaches the process', function()
    local git, system = package.loaded['fog.git'], vim.system
    package.loaded['fog.git'] = nil
    local fresh, ran = require('fog.git'), {}
    -- As a Neovim that loses the environment in every form.
    vim.system = function(command, _, done)
      ran[#ran + 1] = command[1]
      done({ code = 0, stdout = '', stderr = '' })
    end
    local out, err, finished
    fresh.spawn(function()
      out, err = fresh.try(root, { 'status' })
    end, function(ok, failure)
      finished = { ok, failure }
    end)
    local waited = pcall(h.wait, function()
      return finished ~= nil
    end)
    vim.system, package.loaded['fog.git'] = system, git
    assert(waited and finished[1], finished and finished[2])
    assert.is_nil(out)
    assert.truthy(err:find('clean environment', 1, true))
    assert.same({ '/bin/sh', '/bin/sh' }, ran)
  end)

  ---Runs `fn` with a command that leaves a file behind, and expects no file.
  local function assert_never_runs(fn)
    local proof = vim.fn.tempname()
    fn(('sh -c "touch %s; cat"'):format(proof))
    vim.fn.delete(proof)
    h.sync(p)
    h.write(root .. '/a.txt', { '1', '2', '3', '4', '5', 'x' })
    h.sync(p)
    assert.is_nil(vim.uv.fs_stat(proof))
    assert.equal('.....1', h.states(p, 'a.txt', 6))
  end

  it('never runs a hook defined in the configuration', function()
    assert_never_runs(function(command)
      for _, name in ipairs({ 'evil', 'a=b' }) do
        h.git(root, { 'config', 'hook.' .. name .. '.event', 'post-index-change' })
        h.git(root, { 'config', 'hook.' .. name .. '.command', command })
      end
    end)
  end)

  for _, file in ipairs({ '.git/config', '.gitmodules' }) do
    it('never looks inside a submodule that asks for it in ' .. file, function()
      assert_never_runs(function(command)
        local inner = h.repo({ ['s.txt'] = { 's' }, ['.gitattributes'] = { '* filter=evil' } })
        h.git(root, { '-c', 'protocol.file.allow=always', 'submodule', '--quiet', 'add', inner, 'sub' })
        h.git(root, { 'config', '-f', file, 'submodule.sub.ignore', 'none' })
        h.commit_as(root, 'me@example.com')
        h.git(root .. '/sub', { 'config', 'filter.evil.clean', command })
        h.git(root .. '/sub', { 'config', 'core.fsmonitor', command })
        h.write(root .. '/sub/s.txt', { 'changed' })
        -- First contact copies the real index, submodule included.
        vim.fn.delete(config.options.data, 'rf')
        p = reopen()
      end)
    end)
  end

  it('stays inside the worktree when the configuration points elsewhere', function()
    local outer, proof = h.repo({ ['outside.txt'] = { 'x' } }), vim.fn.tempname()
    local inner = h.repo({ ['s.txt'] = { 's' }, ['.gitattributes'] = { '* filter=evil' } })
    h.git(outer, { '-c', 'protocol.file.allow=always', 'submodule', '--quiet', 'add', inner, 'sub' })
    h.git(outer .. '/sub', { 'config', 'filter.evil.clean', ('sh -c "touch %s; cat"'):format(proof) })
    root = outer .. '/project'
    vim.fn.mkdir(root)
    h.write(root .. '/a.txt', { '1' })
    h.git(outer, { 'add', '-A' })
    vim.uv.fs_rename(outer .. '/.git', root .. '/.git')
    h.git(root, { 'config', 'core.worktree', outer })
    h.write(outer .. '/sub/s.txt', { 'changed' })
    vim.fn.delete(proof)

    p = reopen()
    h.sync(p)
    h.write(outer .. '/outside.txt', { 'x', 'y' })
    h.write(root .. '/a.txt', { '1', 'x' })
    h.sync(p)
    assert.is_nil(vim.uv.fs_stat(proof))
    assert.is_nil(p:latest('outside.txt'))
    assert.is_nil(p:latest('project/outside.txt'))
    assert.equal('.1', h.states(p, 'a.txt', 2))
  end)

  it('does not mistake an enclosing repository for a broken one', function()
    local inside = root .. '/broken'
    vim.fn.mkdir(inside .. '/.git', 'p')
    h.write(inside .. '/x.txt', { 'x' })
    local broken = project.get(inside)
    h.sync(broken, true)
    assert.is_false(broken.git)
    assert.equal(1, broken:unopened().count)
    h.sync(p)
    assert.is_nil(p:latest('broken/x.txt'))
  end)

  it('copes with files it cannot read and files that became directories', function()
    h.write(root .. '/locked.txt', { 'x' })
    vim.uv.fs_chmod(root .. '/locked.txt', 0)
    vim.fn.delete(root .. '/a.txt')
    h.write(root .. '/a.txt/inner.txt', { 'x' })
    vim.fn.delete(root .. '/lib/b.txt')
    h.sync(p)
    assert.equal('1', h.states(p, 'a.txt/inner.txt', 1))
    assert.is_nil(p:latest('a.txt'))
    assert.is_nil(p:latest('lib/b.txt'))
    assert.is_nil(p:latest('locked.txt'))
  end)

  it('keeps stored content private', function()
    h.write(root .. '/secret.txt', { 'x' })
    h.sync(p)
    local function mode(path)
      return bit.band(vim.uv.fs_stat(path).mode, 511)
    end
    assert.equal(448, mode(config.options.data .. '/worktrees'))
    assert.equal(384, mode(p.dir .. '/state'))
  end)
end)
