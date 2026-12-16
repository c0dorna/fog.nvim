---Highlight groups, one set per contributor, derived from the live background.
---With iris.nvim around, also the colour of any single cell of moving fog.
local M = {}

local align = require('fog-of-war.align')
local authors = require('fog-of-war.authors')
local color = require('fog-of-war.color')
local config = require('fog-of-war.config')

-- How much of the contributor is in the background of an undiscovered line.
local TINT = 0.16
-- Cells are sampled as if every window had this size, so the fog does not jump
-- when a window is resized.
local WIDTH, HEIGHT = 120, 40
-- Colours closer than this share a group. Neovim has room for 20000 of them.
local GRAIN = 3

---@type table<string, { line: string, sign: string, seen: string }>
local defined = {}
---@type table<string, IrisEffect[]|false>
local effects = {}
---@type table<integer, string>
local cells = {}
---@type FogRgb|nil the background cells are mixed from
local ground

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

---@param key string|nil contributor, as marks store it
function M.groups(key)
  key = authors.visible(key)
  if defined[key] then
    return defined[key]
  end
  local id = key == authors.LOCAL and 'Local' or vim.fn.sha256(key):sub(1, 10)
  local tint, base = color.parse(authors.color(key)), color.parse(M.background())
  local groups = { line = 'FogLine' .. id, sign = 'FogSign' .. id, seen = 'FogSeen' .. id }
  vim.api.nvim_set_hl(0, groups.line, { bg = color.format(color.mix(base, tint, TINT)) })
  vim.api.nvim_set_hl(0, groups.sign, { fg = color.format(tint) })
  vim.api.nvim_set_hl(0, groups.seen, { fg = color.format(color.mix(tint, base, 0.45)) })
  defined[key] = groups
  return groups
end

---The iris effects a contributor's fog is made of.
---@param key string|nil
---@return IrisEffect[]|nil nil for the plain tint
function M.effects(key)
  key = authors.visible(key)
  if effects[key] == nil then
    effects[key] = false
    if config.options.effects ~= false and pcall(require, 'iris.fx') then
      local ok, result = pcall(config.options.effects or require('fog-of-war.mist').effects, authors.color(key))
      effects[key] = ok and result
      if not ok then
        vim.notify('fog-of-war: effects failed, using the plain tint: ' .. result, vim.log.levels.ERROR)
      end
    end
  end
  return effects[key] or nil
end

---Whether a contributor's fog changes over time.
---@param key string|nil
---@return boolean
function M.moves(key)
  return config.options.animation.fps > 0
    and vim.iter(M.effects(key) or {}):any(function(effect)
      return effect.animated == true
    end)
end

---The highlight of one cell of fog.
---@param key string|nil
---@param row integer 1-based
---@param col integer 1-based
---@param time number milliseconds
---@param strength number 1 for full fog, 0 for none of it
---@param wide? boolean the cell stretches to the end of the line, where a single spark would fill it
---@return string group
function M.cell(key, row, col, time, strength, wide)
  local iris = require('iris.color')
  ground = ground or color.parse(M.background())
  local base = ground
  local sample = { color = base, row = row, col = col, width = WIDTH, height = HEIGHT }
  for _, effect in ipairs(M.effects(key) or {}) do
    local out = not (wide and effect.kind == 'point') and effect.fn(sample, { time = time, phase = 0 })
    if out and effect.kind == 'recolor' then
      sample.color = out
    elseif out then
      sample.color = iris.blend(sample.color, out, effect.blend, effect.alpha)
    end
  end
  local rgb = color.mix(base, sample.color, strength)
  local function coarse(value)
    return math.min(255, math.floor(value / GRAIN + 0.5) * GRAIN)
  end
  local id = coarse(rgb.r) * 65536 + coarse(rgb.g) * 256 + coarse(rgb.b)
  if not cells[id] then
    cells[id] = ('FogCell%06x'):format(id)
    vim.api.nvim_set_hl(0, cells[id], { bg = id })
  end
  return cells[id]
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
  defined, effects, cells, ground = {}, {}, {}, nil
end

return M
