---Highlight groups, one set per contributor and age, derived from the live
---background. The hue says who, the brightness how recent the batch is.
---With iris.nvim around, also the colour of any single cell of moving fog.
local M = {}

local align = require('fog-of-war.align')
local authors = require('fog-of-war.authors')
local color = require('fog-of-war.color')
local config = require('fog-of-war.config')

-- How much of the contributor is in the background of an undiscovered line.
local TINT = 0.22
-- How much of the colour the oldest batch has lost.
local FADED = 0.72
-- Cells are sampled as if every window had this size, so the fog does not jump
-- when a window is resized.
local WIDTH, HEIGHT = 120, 40
-- Colours closer than this share a group. Neovim has room for 20000 of them, and
-- what is gone in a moment needs fewer.
local GRAIN, COARSE = 3, 8
-- Steps between text in its own colour and text fully lit.
local LEVELS = 6

---@type table<string, { line: string, sign: string, seen: string }>
local defined = {}
---@type table<string, IrisEffect[]|false>
local effects = {}
---@type table<integer, string>
local cells = {}
---@type table<string, string>
local inks = {}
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

---@param key string|nil
---@param age number|nil 0 for the latest batch, up to 1, see `FogTimeline:shades`
---@return FogRgb
local function shade(key, age)
  return color.mix(color.parse(authors.color(key)), color.parse(M.background()), (age or 0) * FADED)
end

---@param key string|nil contributor, as marks store it
---@param age? number
function M.groups(key, age)
  key = authors.visible(key)
  local name = ('%s %g'):format(key, age or 0)
  if defined[name] then
    return defined[name]
  end
  local id = (key == authors.LOCAL and 'Local' or vim.fn.sha256(key):sub(1, 10)) .. ('%02d'):format((age or 0) * 99)
  local tint, base = shade(key, age), color.parse(M.background())
  local groups = { line = 'FogLine' .. id, sign = 'FogSign' .. id, seen = 'FogSeen' .. id }
  vim.api.nvim_set_hl(0, groups.line, { bg = color.format(color.mix(base, tint, TINT)) })
  vim.api.nvim_set_hl(0, groups.sign, { fg = color.format(tint) })
  vim.api.nvim_set_hl(0, groups.seen, { fg = color.format(color.mix(tint, base, 0.4)) })
  defined[name] = groups
  return groups
end

---What the status window is about.
---@return { line: string, sign: string }
function M.selected()
  if not defined.selected then
    local tint, base = color.parse(config.options.selected), color.parse(M.background())
    vim.api.nvim_set_hl(0, 'FogSelectedLine', { bg = color.format(color.mix(base, tint, 0.3)) })
    vim.api.nvim_set_hl(0, 'FogSelected', { fg = config.options.selected, bold = true })
    defined.selected = { line = 'FogSelectedLine', sign = 'FogSelected', seen = 'FogSelected' }
  end
  return defined.selected
end

---The iris effects a contributor's fog is made of.
---@param key string|nil
---@param age? number
---@return IrisEffect[]|nil nil for the plain tint
function M.effects(key, age)
  key = authors.visible(key)
  local name = ('%s %g'):format(key, age or 0)
  if effects[name] == nil then
    effects[name] = false
    if config.options.effects ~= false and pcall(require, 'iris.fx') then
      local strength = 1 - (age or 0) * FADED
      local ok, result
      if config.options.effects then
        ok, result = pcall(config.options.effects, color.format(shade(key, age)), strength)
      else
        ok, result = pcall(require('fog-of-war.mist').effects, authors.color(key), strength)
      end
      effects[name] = ok and result
      if not ok then
        vim.notify('fog-of-war: effects failed, using the plain tint: ' .. result, vim.log.levels.ERROR)
      end
    end
  end
  return effects[name] or nil
end

---Whether a contributor's fog changes over time.
---@param key string|nil
---@param age? number
---@return boolean
function M.moves(key, age)
  return config.options.animation.fps > 0
    and vim.iter(M.effects(key, age) or {}):any(function(effect)
      return effect.animated == true
    end)
end

---The colour of one cell of fog.
---@param key string|nil
---@param age number|nil
---@param row integer 1-based
---@param col integer 1-based
---@param time number milliseconds
---@param wide? boolean the cell stretches to the end of the line, where a single spark would fill it
---@return FogRgb
function M.sample(key, age, row, col, time, wide)
  local iris = require('iris.color')
  ground = ground or color.parse(M.background())
  local sample = { color = ground, row = row, col = col, width = WIDTH, height = HEIGHT }
  for _, effect in ipairs(M.effects(key, age) or {}) do
    local out = not (wide and effect.kind == 'point') and effect.fn(sample, { time = time, phase = 0 })
    if out and effect.kind == 'recolor' then
      sample.color = out
    elseif out then
      sample.color = iris.blend(sample.color, out, effect.blend, effect.alpha)
    end
  end
  return sample.color
end

---What something lit by a contributor's fog looks like at its brightest.
---@param key string|nil
---@return FogRgb
local function bright(key)
  local dark = ground.r + ground.g + ground.b < 384
  return color.mix(color.parse(authors.color(key)), color.parse(dark and '#ffffff' or '#000000'), dark and 0.35 or 0.2)
end

---The highlight of one cell of fog.
---@param key string|nil
---@param rgb FogRgb what `sample` gave for it
---@param strength? number 1 for full fog, 0 for none of it
---@param glow? number 0..1
---@return string group
function M.cell(key, rgb, strength, glow)
  local grain = GRAIN
  if strength then
    grain = COARSE
    rgb = color.mix(color.mix(ground, rgb, strength), bright(key), glow * 0.45)
  end
  local function coarse(value)
    return math.min(255, math.floor(value / grain + 0.5) * grain)
  end
  local id = coarse(rgb.r) * 65536 + coarse(rgb.g) * 256 + coarse(rgb.b)
  if not cells[id] then
    cells[id] = ('FogCell%06x'):format(id)
    vim.api.nvim_set_hl(0, cells[id], { bg = id })
  end
  return cells[id]
end

---The highlight of text lit by fog that is clearing.
---@param key string|nil
---@param light number 0..1
---@return string|nil group nil for text in its own colour
function M.ink(key, light)
  local level = math.min(LEVELS, math.ceil(light * LEVELS - 0.5))
  if level <= 0 then
    return nil
  end
  key = authors.visible(key)
  local id = level .. key
  if not inks[id] then
    ground = ground or color.parse(M.background())
    local normal = vim.api.nvim_get_hl(0, { name = 'Normal', link = false }).fg
    local rest =
      color.parse(normal and ('#%06x'):format(normal) or vim.o.background == 'light' and '#303030' or '#d0d0d0')
    inks[id] = ('FogInk%d%s'):format(level, vim.fn.sha256(key):sub(1, 10))
    vim.api.nvim_set_hl(0, inks[id], { fg = color.format(color.mix(rest, bright(key), level / LEVELS)) })
  end
  return inks[id]
end

---Sign text and highlight for a state.
---@param key string|nil
---@param state integer
---@param age? number
---@return string text
---@return string group
function M.sign(key, state, age)
  local groups = M.groups(key, age)
  if state == align.UNSEEN then
    return config.options.signs.undiscovered, groups.sign
  end
  return config.options.signs.discovered, groups.seen
end

---Forgets every group, so the next use derives it from the current colours.
function M.reset()
  defined, effects, cells, inks, ground = {}, {}, {}, {}, nil
end

return M
