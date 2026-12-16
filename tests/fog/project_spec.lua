local config = require('fog-of-war.config')
local h = dofile('tests/helpers.lua')
local project = require('fog-of-war.project')

describe('project', function()
  local root, p

  ---Another Neovim, or the same one after a restart.
  local function reopen()
    project.all = {}
    return project.get(root)
  end

  before_each(function()
    config.setup({ data = vim.fn.tempname() })
    project.listeners = {}
    root = h.repo({ ['a.txt'] = { '1', '2', '3', '4', '5' }, ['lib/b.txt'] = { 'b' }, ['.gitignore'] = { 'out' } })
    p = reopen()
    h.sync(p)
  end)

  it('takes everything there on first contact as undiscovered, except what was saved here', function()
    vim.fn.delete(config.options.data, 'rf')
    p = reopen()
    p:observe('a.txt', 'write', { '1', '2', 'me', '3', '4', '5' }, { '1', '2', '3', '4', '5' })
    h.write(root .. '/a.txt', { '1', '2', 'me', '3', '4', '5' })
    h.sync(p, true)
    assert.equal('11.111', h.states(p, 'a.txt', 6))
    assert.equal('1', h.states(p, 'lib/b.txt', 1))
    assert.equal(3, #p:fog())
    p:acknowledge(nil, true)
    h.sync(p)
    assert.same({}, p:fog())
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
    p:observe('lib/b.txt', 'write', { 'b', 'me' }, { 'b' })
    h.write(root .. '/lib/b.txt', { 'b', 'me' })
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
    assert.equal(2, #p:fog())
  end)

  it('leaves the repository alone', function()
    local before = h.git(root, { 'count-objects', '-v' }) .. h.git(root, { 'ls-files', '-s' })
    h.write(root .. '/new.txt', { 'n' })
    h.sync(p)
    assert.equal(before, h.git(root, { 'count-objects', '-v' }) .. h.git(root, { 'ls-files', '-s' }))
    assert.equal('?? new.txt', h.git(root, { 'status', '--porcelain' }))
  end)

  it('knows what was saved here, next to what was not', function()
    local old = { '1', '2', '3', '4', '5' }
    local foreign = { '1', 'ai', '2', '3', '4', '5' }
    local mine = { '1', 'ai', '2', '3', '4', 'me', '5' }
    p:observe('a.txt', 'read', old)
    p:observe('a.txt', 'read', foreign)
    p:observe('a.txt', 'write', mine, foreign)
    h.write(root .. '/a.txt', mine)
    h.sync(p)
    assert.equal('.1.....', h.states(p, 'a.txt', 7))
    assert.is_false(p:unsettled())
  end)

  it('keeps a save that outran the snapshot', function()
    h.write(root .. '/a.txt', { '1', '2', '3', '4', '5', 'ai' })
    p:observe('a.txt', 'write', { '1', '2', '3', '4', '5', 'ai', 'me' }, { '1', '2', '3', '4', '5', 'ai' })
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
    p:observe('a.txt', 'write', mine, { '1', '2', '3', '4', '5' })
    h.write(root .. '/a.txt', mine)
    local other = reopen()
    h.sync(other)
    assert.equal('.....1', h.states(other, 'a.txt', 6))
    h.sync(p)
    assert.equal('......', h.states(p, 'a.txt', 6))
  end)

  it('marks saves made here as new in write mode', function()
    p.writing = true
    p:observe('a.txt', 'write', { '1', '2', '3', '4', '5', 'me' }, { '1', '2', '3', '4', '5' })
    h.write(root .. '/a.txt', { '1', '2', '3', '4', '5', 'me' })
    h.sync(p)
    assert.equal('.....1', h.states(p, 'a.txt', 6))
  end)

  it('remembers states across restarts and branches', function()
    local long = { '1', '2', '3', '4', '5', 'x', 'y' }
    h.git(root, { 'checkout', '-q', '-b', 'topic' })
    h.write(root .. '/a.txt', long)
    h.commit_as(root, 'jane@example.com', 'Jane')
    h.sync(p)
    assert.is_true(p.blobs ~= nil)
    p.open['a.txt'] = 1
    h.sync(p)
    assert.is_true(p:advance('a.txt', long, { [6] = true }, 2))
    assert.is_true(p:advance('a.txt', long, { [7] = true }, nil))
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
    p:observe('a.txt', 'write', mine, { '1', '2', '3', '4', '5' })
    h.write(root .. '/a.txt', mine)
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
    p.open['a.txt'] = 1
    h.sync(p)
    p:advance('a.txt', { 'x', 'y', '1', '2', '3', '4', '5' }, { [1] = true }, 2)
    assert.same({ 1, 2 }, { p:acknowledge(nil, false) })
    assert.equal('.1.....', h.states(p, 'a.txt', 7))
    assert.same({ 1, 0 }, { p:acknowledge('lib', true) })
    assert.equal(1, #p:fog())
  end)

  it('covers a project since a revision', function()
    h.write(root .. '/a.txt', { '1', '2', '3', '4', '5', 'x' })
    h.git(root, { 'commit', '-qam', 'more' })
    h.sync(p)
    p:acknowledge(nil, true)
    local finished
    p:sync({
      base = h.git(root, { 'rev-parse', 'HEAD~^{tree}' }),
      done = function()
        finished = true
      end,
    })
    h.wait(function()
      return finished
    end)
    assert.equal('.....1', h.states(p, 'a.txt', 6))
    assert.equal(1, #p:fog())
    p = reopen()
    assert.equal(1, #p:fog())
  end)

  it('skips binaries and oversized files', function()
    config.options.max_file_size = 100
    vim.fn.writefile({ 'a\nb' }, root .. '/bin.dat', 'b')
    h.write(root .. '/a.txt', { ('x'):rep(200) })
    h.write(root .. '/big.txt', { ('x'):rep(200) })
    h.sync(p)
    assert.same({}, p:fog())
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
    assert.same({ root, 'lib/new.txt' }, { project.locate(link .. '/lib/new.txt') })
    assert.same({ root, 'a.txt' }, { project.locate(link .. '/a.txt') })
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
    local ok
    require('fog-of-war.git').spawn(function()
      project.get(inside):init()
    end, function(result)
      ok = result
    end)
    h.wait(function()
      return ok ~= nil
    end)
    assert.is_false(ok)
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
    assert.equal(448, mode(config.options.data .. '/projects'))
    assert.equal(384, mode(p.dir .. '/state.json'))
  end)
end)
