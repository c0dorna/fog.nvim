---Small files shared by every Neovim instance on the machine.
local M = {}

local uv = vim.uv

---Identity of a file's current content. Writes go through a rename, so the
---inode alone changes on every save.
---@param path string
---@return string|nil
function M.stamp(path)
  local stat = uv.fs_stat(path)
  return stat and ('%d:%d:%d:%d'):format(stat.ino, stat.size, stat.mtime.sec, stat.mtime.nsec)
end

---@param path string
---@param codec? table `vim.json` unless given
---@return table|nil value
---@return string|nil error set when the file exists but cannot be used
function M.read(path, codec)
  local file = io.open(path, 'rb')
  if not file then
    return nil
  end
  local text = file:read('*a')
  file:close()
  local ok, value = pcall((codec or vim.json).decode, text)
  if ok and type(value) == 'table' then
    return value
  end
  local kept = path .. '.corrupt'
  uv.fs_rename(path, kept)
  return nil, ('unreadable state, moved to %s'):format(kept)
end

---@param path string
---@param value table
---@param codec? table `vim.json` unless given
function M.write(path, value, codec)
  local tmp = ('%s.%d.tmp'):format(path, uv.os_getpid())
  local file = assert(io.open(tmp, 'wb'))
  assert(uv.fs_chmod(tmp, 384))
  assert(file:write((codec or vim.json).encode(value)))
  assert(file:close())
  assert(uv.fs_rename(tmp, path))
end

---@param path string
---@param line string
function M.append(path, line)
  local fd = assert(uv.fs_open(path, 'a', 384))
  local ok, err = uv.fs_write(fd, line .. '\n')
  uv.fs_close(fd)
  assert(ok, err)
end

local STALE = 30

---Takes an exclusive lock file, awaiting while another instance holds it.
---@param path string
---@return fun() release
function M.lock(path)
  local await = require('fog-of-war.git').await
  for _ = 1, 800 do
    local fd = uv.fs_open(path, 'wx', 420)
    if fd then
      uv.fs_close(fd)
      return function()
        uv.fs_unlink(path)
      end
    end
    local stat = uv.fs_stat(path)
    if stat and os.time() - stat.mtime.sec > STALE then
      uv.fs_unlink(path)
    else
      await(function(resume)
        vim.defer_fn(resume, 50)
      end)
    end
  end
  error('timed out waiting for ' .. path, 0)
end

return M
