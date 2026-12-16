---A table too large to rewrite on every change, spread over many files. Only
---the files a change falls into are read and written.
local M = {}

local git = require('fog-of-war.git')
local store = require('fog-of-war.store')

---@class FogShards
---@field dir string
---@field count integer
---@field loaded table<integer, { items: table, stamp: string|nil, dirty: boolean }>
local Shards = {}
Shards.__index = Shards

---@param dir string
---@param count integer
---@return FogShards
function M.new(dir, count)
  vim.fn.mkdir(dir, 'p')
  return setmetatable({ dir = dir, count = count, loaded = {} }, Shards)
end

---@param key string
---@return integer
function Shards:index(key)
  local h = 0
  for i = 1, #key do
    h = (h * 31 + key:byte(i)) % 4294967291
  end
  return h % self.count
end

---@param index integer
---@return string
function Shards:path(index)
  return ('%s/%02x'):format(self.dir, index)
end

function Shards:load(index)
  local shard = self.loaded[index]
  if not shard then
    local path = self:path(index)
    local stamp = store.stamp(path)
    local items, err = nil, nil
    if stamp then
      items, err = store.read(path, vim.mpack)
    end
    if err then
      git.report(err)
    end
    shard = { items = items or {}, stamp = stamp, dirty = false }
    self.loaded[index] = shard
  end
  return shard
end

---@param key string
---@return any
function Shards:get(key)
  return self:load(self:index(key)).items[key]
end

---Changes a value in memory. `flush` has to follow before anything awaits.
---@param key string
---@param value any
function Shards:set(key, value)
  local shard = self:load(self:index(key))
  shard.items[key], shard.dirty = value, true
end

---Forgets what another Neovim instance has changed since it was read.
---@return boolean changed
function Shards:refresh()
  local changed = false
  for index, shard in pairs(self.loaded) do
    if not shard.dirty and store.stamp(self:path(index)) ~= shard.stamp then
      self.loaded[index], changed = nil, true
    end
  end
  return changed
end

---@param breathe? fun() called between two files, may await
function Shards:flush(breathe)
  for index = 0, self.count - 1 do
    local shard = self.loaded[index]
    if shard and shard.dirty then
      store.write(self:path(index), shard.items, vim.mpack)
      shard.stamp, shard.dirty = store.stamp(self:path(index)), false
      if breathe then
        breathe()
      end
    end
  end
end

---Every key and value there is.
---@return fun(): string|nil, any
function Shards:each()
  local index, key = 0, nil
  return function()
    while index < self.count do
      local value
      key, value = next(self:load(index).items, key)
      if key ~= nil then
        return key, value
      end
      index = index + 1
    end
  end
end

function Shards:clear()
  for index = 0, self.count - 1 do
    self.loaded[index] = { items = {}, dirty = store.stamp(self:path(index)) ~= nil }
  end
end

---Frees what is on disk anyway.
function Shards:unload()
  for index, shard in pairs(self.loaded) do
    if not shard.dirty then
      self.loaded[index] = nil
    end
  end
end

return M
