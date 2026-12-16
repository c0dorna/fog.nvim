local M = {}

---@param args string[]
---@param env? table
function M.git(root, args, env)
  local result = vim
    .system(vim.list_extend({ 'git', '-c', 'commit.gpgsign=false' }, args), { cwd = root, env = env, text = true })
    :wait()
  assert(result.code == 0, result.stderr)
  return vim.trim(result.stdout)
end

function M.write(path, lines)
  vim.fn.mkdir(vim.fs.dirname(path), 'p')
  assert(vim.fn.writefile(lines, path) == 0)
end

---A repository with one commit by the local user.
---@return string root
function M.repo(files)
  local root = vim.uv.fs_realpath(vim.fn.fnamemodify(vim.fn.tempname(), ':h')) .. '/' .. vim.fn.rand()
  vim.fn.mkdir(root, 'p')
  M.git(root, { 'init', '-q', '-b', 'main' })
  M.git(root, { 'config', 'user.name', 'Me' })
  M.git(root, { 'config', 'user.email', 'me@example.com' })
  for path, lines in pairs(files) do
    M.write(root .. '/' .. path, lines)
  end
  M.git(root, { 'add', '-A' })
  M.git(root, { 'commit', '-q', '-m', 'base' })
  return root
end

---Commits everything as somebody else.
function M.commit_as(root, email, name)
  M.git(root, { 'add', '-A' })
  M.git(root, { '-c', 'user.name=' .. (name or email), '-c', 'user.email=' .. email, 'commit', '-q', '-m', 'change' })
end

function M.wait(condition, message)
  assert(vim.wait(8000, condition, 10), message or 'timed out')
end

---Waits until nothing happens in the background any more.
function M.settle(project, condition)
  M.wait(function()
    return (not condition or condition())
      and not project.busy
      and not project.baking
      and not project.sweeping
      and next(project.blaming) == nil
  end)
end

---Fingerprints of some lines.
function M.print(lines)
  return require('fog-of-war.pool').fingerprint(lines)
end

---A save made in this editor.
function M.save(project, rel, lines, from, tx)
  M.write(project.root .. '/' .. rel, lines)
  project:observe(rel, M.print(lines), M.print(from), tx)
end

---Runs one sync to completion, blame included. The first one of a project
---stands for a project that is known already, unless `first_visit`.
function M.sync(project, first_visit)
  local done, fresh = false, not project.state.born and not first_visit
  project:sync({
    done = function(ok)
      assert(ok, 'sync failed')
      done = true
    end,
  })
  M.settle(project, function()
    return done
  end)
  if fresh then
    project:acknowledge(nil, true)
    M.settle(project)
  end
end

---Marks of a file as `state` digits per line, `.` where there is no fog.
function M.states(project, rel, count)
  local version, out = project:latest(rel), {}
  for l = 1, count do
    local mark = version and version.marks[l]
    out[l] = mark and mark.s > 0 and tostring(mark.s) or '.'
  end
  return table.concat(out)
end

return M
