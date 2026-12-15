---Highlight groups, one set per contributor, derived from the live background
---through iris effects.
local M = {}

local align = require('fog-of-war.align')
local authors = require('fog-of-war.authors')
local config = require('fog-of-war.config')
local color = require('iris.color')

---@type table<string, { line: string, sign: string, seen: string, fade: string[] }>
local defined = {}

---Background the terminal reported, for colorschemes that leave it alone.
---@type string|nil
local terminal

---@return string hex
function M.background()
  local normal = vim.api.nvim_get_hl(0, { name = 'Normal', link = false }).bg
  return config.options.background
    or (normal and ('#%06x'):format(normal))
    or terminal
    or (vim.o.background == 'light' and '#f5f5f5' or '#101014')
end

---@param response string an OSC 11 reply
---@return string|nil hex
function M.parse_osc11(response)
  local r, g, b = response:match('\027%]11;rgba?:(%x+)/(%x+)/(%x+)')
  if not r then
    return nil
  end
  local function channel(digits)
    return math.floor(tonumber(digits, 16) / (16 ^ #digits - 1) * 255 + 0.5)
  end
  return ('#%02x%02x%02x'):format(channel(r), channel(g), channel(b))
end

---Asks the terminal for its background. The answer comes back as TermResponse.
function M.query_terminal()
  if #vim.api.nvim_list_uis() == 0 or vim.api.nvim_get_hl(0, { name = 'Normal', link = false }).bg then
    return
  end
  local query = '\027]11;?\007'
  if vim.api.nvim_ui_send then
    vim.api.nvim_ui_send(query)
  else
    io.stdout:write(query)
  end
end

---@param response any
---@return boolean changed
function M.on_response(response)
  local hex = type(response) == 'string' and M.parse_osc11(response) or nil
  if not hex or hex == terminal then
    return false
  end
  terminal = hex
  return true
end

---@param base string hex
---@param tint string hex
---@return string hex
local function shift(base, tint)
  local rgb = color.hex_to_rgb(base)
  for _, effect in ipairs(config.options.effects(tint)) do
    rgb = effect.fn({ color = rgb }, { time = 0, phase = 0 }) or rgb
  end
  return color.rgb_to_hex(rgb)
end

---@param key string|nil contributor, as marks store it
function M.groups(key)
  key = authors.visible(key)
  if defined[key] then
    return defined[key]
  end
  local id = key == authors.LOCAL and 'Local' or vim.fn.sha256(key):sub(1, 10)
  local tint, base = authors.color(key), M.background()
  local line, from = shift(base, tint), color.hex_to_rgb(base)
  local groups = { line = 'FogLine' .. id, sign = 'FogSign' .. id, seen = 'FogSeen' .. id, fade = {} }
  vim.api.nvim_set_hl(0, groups.line, { bg = line })
  vim.api.nvim_set_hl(0, groups.sign, { fg = tint })
  vim.api.nvim_set_hl(0, groups.seen, { fg = color.rgb_to_hex(color.mix(color.hex_to_rgb(tint), from, 0.45)) })
  local steps = config.options.fade.steps
  for step = 1, steps do
    groups.fade[step] = ('FogFade%s_%d'):format(id, step)
    local mixed = color.mix(color.hex_to_rgb(line), from, step / (steps + 1))
    vim.api.nvim_set_hl(0, groups.fade[step], { bg = color.rgb_to_hex(mixed) })
  end
  defined[key] = groups
  return groups
end

---Sign text and highlight for a state.
---@param key string|nil
---@param state integer
---@return string text
---@return string group
function M.sign(key, state)
  local groups = M.groups(key)
  if state == align.UNSEEN then
    return config.options.signs.undiscovered, groups.sign
  end
  return config.options.signs.discovered, groups.seen
end

---Forgets every group, so the next use derives it from the current colours.
function M.reset()
  defined = {}
end

return M
