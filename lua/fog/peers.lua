---The other Neovims of this user, and getting them to load the plugin again.
---Needs nothing set up, so the `fog` script can use it from outside an editor.
local M = {}

-- Runs in the other Neovim. Versions from before `reload` existed, and those
-- under the plugin's earlier name, get the same done by hand with the options
-- they were set up with, and are left with the `:Fog` of this version.
local RELOAD = [[
local fog = package.loaded['fog']
if fog and fog.reload then
  return fog.reload()
end
local name = fog and 'fog' or package.loaded['fog-of-war'] and 'fog-of-war'
if not name then
  return
end
local config = package.loaded[name .. '.config'] or {}
local options = vim.deepcopy(config.given or config.options or {})
if options.data == vim.fn.stdpath('data') .. '/fog-of-war' then
  options.data = nil
end
local old = package.loaded[name]
pcall(old.deactivate or old.disable)
_G.fog_kept, _G.fog_of_war_kept = _G.fog_kept or _G.fog_of_war_kept, nil
for loaded in pairs(package.loaded) do
  if loaded == name or vim.startswith(loaded, name .. '.') then
    package.loaded[loaded] = nil
  end
end
require('fog').setup(options)
vim.g.loaded_fog = nil
vim.cmd.runtime('plugin/fog.lua')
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
