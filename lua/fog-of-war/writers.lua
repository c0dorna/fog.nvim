---Writers outside this editor, announced through the `fog` command. Each one
---is a file holding the worktree it is busy in.
local M = {}

local config = require('fog-of-war.config')
local uv = vim.uv

-- A writer that never said goodbye, because it crashed or was interrupted.
local ABANDONED = 15 * 60
-- How often to look while somebody is writing.
local INTERVAL = 2000

local watcher, poll

local function dir()
  return config.options.data .. '/writers'
end

---@param root? string
---@return boolean
function M.active(root)
  for name, kind in vim.fs.dir(dir()) do
    local path = dir() .. '/' .. name
    local stat = kind == 'file' and not vim.startswith(name, '.') and uv.fs_stat(path)
    if stat and os.time() - stat.mtime.sec < ABANDONED then
      local file = io.open(path)
      local busy = file and vim.trim(file:read('*a'))
      if file then
        file:close()
      end
      if busy and (not root or busy == root) then
        return true
      end
    end
  end
  return false
end

---@param on_change fun() called when a writer starts, while it writes, and when it stops
function M.start(on_change)
  M.stop()
  vim.fn.mkdir(dir(), 'p')
  watcher, poll = assert(uv.new_fs_event()), assert(uv.new_timer())
  local function follow()
    on_change()
    if not poll then
      return
    elseif not M.active() then
      poll:stop()
    elseif not poll:is_active() then
      poll:start(INTERVAL, INTERVAL, vim.schedule_wrap(follow))
    end
  end
  watcher:start(dir(), {}, vim.schedule_wrap(follow))
  if M.active() then
    vim.schedule(follow)
  end
end

function M.stop()
  for _, handle in ipairs({ watcher, poll }) do
    handle:stop()
    handle:close()
  end
  watcher, poll = nil, nil
end

return M
