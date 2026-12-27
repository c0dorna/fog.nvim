---Everything that happened to the map of a project, one event per line, oldest
---first. Events hold only what they changed, replaying them gives the map at
---any moment.
---
---Events come in batches: whatever happens after one acknowledgement, up to and
---including the next. The steps of a batch are the moments something new
---appeared in it. Taking an acknowledgement back opens its batch again.
local M = {}

local git = require('fog.git')
local store = require('fog.store')

---@class FogEvent
---@field k 'visit'|'found'|'cover'|'seen'|'hide'|'ack'|'undo'|'rollback'|'edit'|'blame'|'base'
---@field t number
---@field f? table<string, table[]|0> hunks `{ first, last, state, author|0, found|0 }` of every file whose fog changed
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
---@field members table<integer, integer[]> per step, every event it stands for

local STEPS = { visit = true, found = true, cover = true }
-- Trails off what came right before instead of being a moment of its own.
local TRAILING = { blame = true }
-- Older events are folded into one once there are this many.
local LIMIT = 20000
-- How much older one batch looks than the next, and how many ages there are.
local STEP, GRADES = 0.25, 16

---@class FogTimeline
local Timeline = {}
Timeline.__index = Timeline

---@param path string
---@return FogTimeline
function M.new(path)
  return setmetatable({ path = path, list = {}, offset = 0 }, Timeline)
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

---Every event there is. What was read before is not read again.
---@return FogEvent[]
function Timeline:events()
  local stat = vim.uv.fs_stat(self.path)
  if not stat or stat.ino ~= self.inode or stat.size < self.offset then
    self.list, self.offset, self.inode = {}, 0, stat and stat.ino
  end
  if not stat or stat.size == self.offset then
    return self.list
  end
  local list, file = self.list, assert(io.open(self.path, 'rb'))
  file:seek('set', self.offset)
  local text = file:read('*a')
  file:close()
  for line in text:gmatch('([^\n]*)\n') do
    self.offset = self.offset + #line + 1
    -- A line cut short by a crash is worth less than the rest of the history.
    local ok, event = pcall(vim.json.decode, line)
    if ok and type(event) == 'table' and event.k then
      list[#list + 1] = event
    end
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
    stat = assert(vim.uv.fs_stat(self.path))
    self.list, self.offset, self.inode = list, stat.size, stat.ino
  end
  return list
end

---@return FogBatch[] batches oldest first, the last one still open
function Timeline:batches()
  local list, burst = self:events(), M.burst()
  local batch = { index = ((list[1] or {}).b or 0) + 1, steps = {}, members = {} }
  local out = { batch }
  for i, event in ipairs(list) do
    local last = batch.steps[#batch.steps]
    if event.k == 'found' and last and list[last].k == 'found' and burst > 0 and event.t - list[last].t <= burst then
      -- Part of a burst, as when a build writes many files: one step, at its end.
      batch.steps[#batch.steps] = i
      table.insert(batch.members[#batch.steps], i)
    elseif STEPS[event.k] then
      table.insert(batch.steps, i)
      batch.members[#batch.steps] = { i }
    elseif event.k == 'ack' then
      batch.ack = i
      batch = { index = batch.index + 1, from = event.t, steps = {}, members = {} }
      out[#out + 1] = batch
    elseif event.k == 'undo' and #out > 1 then
      local later = table.remove(out)
      batch = out[#out]
      batch.ack = nil
      for step, at in ipairs(later.steps) do
        table.insert(batch.steps, at)
        batch.members[#batch.steps] = later.members[step]
      end
    end
  end
  return out
end

-- Whether bursts are shown as one step, which can be switched while it is open.
local merged = true

---Seconds between two finds that make them one step, 0 when bursts are shown apart.
---@return number
function M.burst()
  local options = require('fog.config').options.timeline or {}
  return merged and (options.burst or 0) or 0
end

---Shows bursts as one step or step by step, until switched back.
---@return boolean merged
function M.toggle_bursts()
  merged = not merged
  return merged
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
---@return fun(time: number|nil): FogBatch|nil, integer|nil locate the batch, and the step if one is known
function Timeline:locator()
  local list = self:events()
  if self.locate and self.located == list and self.seen == #list and self.burst == M.burst() then
    return self.locate
  end
  local batches, hits = self:batches(), {}
  for _, batch in ipairs(batches) do
    for step, at in ipairs(batch.steps) do
      for _, member in ipairs(batch.members[step] or { at }) do
        hits[list[member].t] = { batch, step }
      end
    end
  end
  self.located, self.seen, self.burst = list, #list, M.burst()
  self.locate = function(time)
    if not time then
      return nil
    end
    local hit = hits[time]
    for i = #batches, 1, -1 do
      if hit then
        break
      elseif i == 1 or batches[i].from < time then
        hit = { batches[i] }
        hits[time] = hit
      end
    end
    return hit[1], hit[2]
  end
  return self.locate
end

---Tells batches apart by age. The latest of them is 0, older ones go toward 1,
---in steps that can be seen for as long as there are only a few.
---@param times table<number, any> when the things on display were found
---@return fun(time: number|nil): number, integer|nil shade age, and number of the batch
---@return integer[] batches on display, latest first
function Timeline:shades(times)
  local locate, ages, order = self:locator(), {}, {}
  for time in pairs(times) do
    local batch = locate(time)
    if batch and not ages[batch.index] then
      ages[batch.index] = 0
      order[#order + 1] = batch.index
    end
  end
  table.sort(order, function(a, b)
    return a > b
  end)
  for rank, index in ipairs(order) do
    ages[index] = math.floor((rank - 1) * math.min(STEP, 1 / math.max(1, #order - 1)) * GRADES + 0.5) / GRADES
  end
  return function(time)
    local batch = locate(time)
    return batch and ages[batch.index] or 0, batch and batch.index
  end,
    order
end

return M
