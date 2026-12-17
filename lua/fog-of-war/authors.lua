---Who wrote a line, and which colour that person is.
local M = {}

local config = require('fog-of-war.config')
local color = require('fog-of-war.color')
local store = require('fog-of-war.store')

---Content by the user of this editor, or not committed by anybody yet.
M.LOCAL = 'local'

local HUES = 24
local TONES = {
  dark = { { s = 0.65, l = 0.66 }, { s = 0.4, l = 0.74 }, { s = 0.9, l = 0.56 } },
  light = { { s = 0.65, l = 0.4 }, { s = 0.4, l = 0.34 }, { s = 0.85, l = 0.48 } },
}
local SLOTS = HUES * #TONES.dark
-- Coprime with SLOTS, and close to the golden angle: a taken colour moves to
-- one that is far away rather than to its neighbour.
local STRIDE = 29

---@type table<string, { name: string, slot: integer }>
local registry, stamp = {}, nil

local function path()
  return config.options.data .. '/authors.json'
end

local function reload()
  local current = store.stamp(path())
  if current ~= stamp then
    registry, stamp = store.read(path()) or {}, current
  end
end

---One person, one key: GitHub's private addresses come with and without a
---numeric prefix.
---@param email string
---@return string
function M.normalize(email)
  email = email:lower()
  return (email:gsub('^%d+%+(.+@users%.noreply%.github%.com)$', '%1'))
end

---@param text string
---@return integer
local function hash(text)
  return tonumber(vim.fn.sha256(text):sub(1, 8), 16)
end

---@param slot integer
---@return number hue in degrees
local function slot_hue(slot)
  return slot % HUES * (360 / HUES)
end

---The slot comes from the email, so it is the same in every repository. The
---registry only steps in when two people would otherwise share a colour.
---@param email string
---@return integer
local function pick_slot(email)
  local taken = {}
  for _, author in pairs(registry) do
    taken[author.slot] = true
  end
  local own, selected = color.hue(config.options.color), color.hue(config.options.selected)
  ---How far a slot is from a colour that means something else.
  local function gap(slot, hue)
    local distance = math.abs(slot_hue(slot) - hue)
    return math.min(distance, 360 - distance)
  end
  local first = hash(email) % SLOTS
  for step = 0, SLOTS - 1 do
    local slot = (first + step * STRIDE) % SLOTS
    if not taken[slot] and math.min(gap(slot, own), gap(slot, selected)) >= 360 / HUES then
      return slot
    end
  end
  return first
end

---Registers a contributor and returns the key marks refer to them by.
---@param email string
---@param name? string
---@param own? table<string, boolean> normalized emails of the local user
---@return string key
function M.key(email, name, own)
  local key = M.normalize(email)
  if own and own[key] then
    return M.LOCAL
  end
  reload()
  if not registry[key] then
    registry[key] = { name = name or key, slot = pick_slot(key) }
    store.write(path(), registry)
    stamp = store.stamp(path())
  end
  return key
end

---What a mark is painted as: everybody is the local user when contributors are off.
---@param key string|nil nil while the author is still being looked up
---@return string
function M.visible(key)
  return config.options.contributors.enabled and key or M.LOCAL
end

---@param key string|nil
---@return string hex
function M.color(key)
  key = M.visible(key)
  if key == M.LOCAL then
    return config.options.color
  end
  for email, pinned in pairs(config.options.contributors.colors) do
    if M.normalize(email) == key then
      return pinned
    end
  end
  reload()
  local slot = registry[key] and registry[key].slot or hash(key) % SLOTS
  local tone = TONES[vim.o.background == 'light' and 'light' or 'dark'][math.floor(slot / HUES) + 1]
  return color.hsl(slot_hue(slot), tone.s, tone.l)
end

---@param key string|nil
---@return string
function M.name(key)
  key = M.visible(key)
  return key == M.LOCAL and 'you' or registry[key] and registry[key].name or key
end

return M
