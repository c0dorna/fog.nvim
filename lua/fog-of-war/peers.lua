---The other Neovims of this user, and getting them to load the plugin again.
---Needs nothing set up, so the `fog` script can use it from outside an editor.
local M = {}

-- Runs in the other Neovim. Versions from before `reload` existed get the same
-- done by hand, with the options they were set up with.
local RELOAD = [[
local fog = package.loaded['fog-of-war']
if not fog then
  return
elseif fog.reload then
  return fog.reload()
end
local config = package.loaded['fog-of-war.config'] or {}
local options = config.given or config.options or {}
pcall(fog.disable)
for name in pairs(package.loaded) do
  if name == 'fog-of-war' or vim.startswith(name, 'fog-of-war.') then
    package.loaded[name] = nil
  end
end
require('fog-of-war').setup(options)
]]

---Sockets of the other Neovims of this user. Whoever answers on one can run code
---here, so it has to be ours, in a directory where nobody else can put one.
---@return string[]
function M.list()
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

---Tells every other Neovim of this user that has the plugin to load it again.
---@param wait? integer milliseconds to wait for the messages to go out, for a
---caller that exits right after
---@return integer told how many Neovims got the message
function M.reload(wait)
  local channels = {}
  for _, server in ipairs(M.list()) do
    local ok, channel = pcall(vim.fn.sockconnect, 'pipe', server, { rpc = true })
    if ok and channel > 0 then
      vim.rpcnotify(channel, 'nvim_exec_lua', RELOAD, {})
      channels[#channels + 1] = channel
    end
  end
  local function close()
    for _, channel in ipairs(channels) do
      pcall(vim.fn.chanclose, channel)
    end
  end
  if wait then
    vim.wait(wait, function()
      return false
    end)
    close()
  else
    -- It may be busy. Nobody waits for it, but it has to get the message.
    vim.defer_fn(close, 2000)
  end
  return #channels
end

return M
