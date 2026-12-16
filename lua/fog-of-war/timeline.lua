---Everything that happened to the map of a project, one event per line, oldest
---first. Events hold only what they changed, replaying them gives the map at
---any moment.
---
---Events come in batches: whatever happens after one acknowledgement, up to and
---including the next. The steps of a batch are the moments something new
---appeared in it. Taking an acknowledgement back opens its batch again.
local M = {}

local git = require('fog-of-war.git')
local store = require('fog-of-war.store')

---@class FogEvent
---@field k 'visit'|'found'|'cover'|'seen'|'hide'|'ack'|'undo'|'rollback'|'edit'|'blame'|'base'
---@field t number
---@field f? table<string, table[]|0> hunks `{ first, last, state, author|0 }` of every file whose fog changed
---@field r? table<string, FogMark|0> what files nobody opened count as, by path or directory
---@field u? integer files never opened
---@field c? integer files this is about
---@field l? integer places found, or lines acknowledged
---@field b? integer batches folded into a `base`

---@class FogBatch
---@field index integer
---@field from integer|nil when the previous one ended
---@field steps integer[] positions in the list of events
---@field ack integer|nil position of the acknowledgement that closed it

local STEPS = { visit = true, found = true, cover = true }
-- Trails off what came right before instead of being a moment of its own.
local TRAILING = { blame = true }
-- Older events are folded into one once there are this many.
local LIMIT = 20000

---@class FogTimeline
local Timeline = {}
Timeline.__index = Timeline

---@param path string
---@return FogTimeline
function M.new(path)
  return setmetatable({ path = path, list = {} }, Timeline)
end

---@param event FogEvent
function Timeline:append(event)
  local ok, err = pcall(store.append, self.path, vim.json.encode(event))
  if not ok then
    git.report(err)
  end
end

---@param map { foggy: table, rules: table, unopened: integer }
---@param event FogEvent
local function replay(map, event)
  if event.k == 'cover' or event.k == 'base' then
    map.foggy, map.rules = {}, {}
  end
  for rel, hunks in pairs(event.f or {}) do
    map.foggy[rel] = hunks ~= 0 and hunks or nil
  end
  for prefix in pairs(event.r or {}) do
    if prefix == '' or prefix:sub(-1) == '/' then
      for below in pairs(map.rules) do
        map.rules[below] = not vim.startswith(below, prefix) and map.rules[below] or nil
      end
    end
  end
  for prefix, rule in pairs(event.r or {}) do
    map.rules[prefix] = rule ~= 0 and rule or nil
  end
  map.unopened = event.u or map.unopened
end

---@return FogEvent[]
function Timeline:events()
  local stamp = store.stamp(self.path)
  if stamp == self.stamp then
    return self.list
  end
  local list, file = {}, io.open(self.path, 'rb')
  for line in file and file:lines() or function() end do
    -- A line cut short by a crash is worth less than the rest of the history.
    local ok, event = pcall(vim.json.decode, line)
    if ok and type(event) == 'table' and event.k then
      list[#list + 1] = event
    end
  end
  if file then
    file:close()
  end
  if #list > LIMIT then
    local map, cut, folded = { foggy = {}, rules = {}, unopened = 0 }, #list - LIMIT / 2, 0
    for i = 1, cut do
      replay(map, list[i])
      folded = math.max(0, folded + (list[i].b or list[i].k == 'ack' and 1 or list[i].k == 'undo' and -1 or 0))
    end
    local base = { b = folded, k = 'base', t = list[cut].t, f = map.foggy, r = map.rules, u = map.unopened }
    list = vim.list_extend({ base }, vim.list_slice(list, cut + 1))
    local tmp = ('%s.%d.tmp'):format(self.path, vim.uv.os_getpid())
    local out = assert(io.open(tmp, 'wb'))
    assert(vim.uv.fs_chmod(tmp, 384))
    for _, event in ipairs(list) do
      out:write(vim.json.encode(event), '\n')
    end
    out:close()
    assert(vim.uv.fs_rename(tmp, self.path))
    stamp = store.stamp(self.path)
  end
  self.list, self.stamp = list, stamp
  return list
end

---@return FogBatch[] batches oldest first, the last one still open
function Timeline:batches()
  local batch = { index = ((self:events()[1] or {}).b or 0) + 1, steps = {} }
  local out = { batch }
  for i, event in ipairs(self:events()) do
    if STEPS[event.k] then
      table.insert(batch.steps, i)
    elseif event.k == 'ack' then
      batch.ack = i
      batch = { index = batch.index + 1, from = event.t, steps = {} }
      out[#out + 1] = batch
    elseif event.k == 'undo' and #out > 1 then
      local later = table.remove(out).steps
      batch = out[#out]
      batch.ack = nil
      vim.list_extend(batch.steps, later)
    end
  end
  return out
end

---The moments worth stopping at: every step, and the acknowledgement after them.
---@return { at: integer, batch: FogBatch, step: integer|nil }[] stops `step` is nil for the acknowledgement
function Timeline:stops()
  local out = {}
  for _, batch in ipairs(self:batches()) do
    for step, at in ipairs(batch.steps) do
      out[#out + 1] = { at = at, batch = batch, step = step }
    end
    if batch.ack then
      out[#out + 1] = { at = batch.ack, batch = batch }
    end
  end
  return out
end

---The map as it was right after an event.
---@param at integer
---@return { foggy: table<string, table[]>, rules: table<string, FogMark>, unopened: integer }
function Timeline:map(at)
  local list, map = self:events(), { foggy = {}, rules = {}, unopened = 0 }
  for i = 1, #list do
    if i > at and not TRAILING[list[i].k] then
      break
    end
    replay(map, list[i])
  end
  return map
end

---Where in the timeline something was found.
---@param time integer
---@return FogBatch|nil
---@return integer|nil step
function Timeline:find(time)
  local list, found, number = self:events(), nil, nil
  for _, batch in ipairs(self:batches()) do
    for step, at in ipairs(batch.steps) do
      -- Steps within one second are told apart by nothing, the last one wins.
      if list[at].t == time then
        found, number = batch, step
      end
    end
  end
  return found, number
end

return M
