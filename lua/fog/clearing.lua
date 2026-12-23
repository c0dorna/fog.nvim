---How the fog lifts from lines that were discovered. It opens where the cursor
---is and spreads from there, character by character: the rim of the hole glows,
---the text under it lights up and cools down, and a few embers stay to the end.
local M = {}

-- Shares of the whole time. A character waits for the hole to reach it, longer
-- where the fog is thick, a little at random, and then burns. They add up to 1.
local SPREAD, THICK, RANDOM, BURN = 0.45, 0.2, 0.08, 0.27
-- How long before its turn a character starts to glimmer.
local WARMUP = 0.06
local EMBERS = 0.02
-- Half the width the hole is round over, in rows. Cells are twice as high as wide.
local HALF = 30

---@class FogClearing
---@field row integer where it starts
---@field col integer
---@field reach number distance of the last place to clear
---@field cells table<integer, table<integer, { [1]: number, [2]: boolean }>> delay and ember by row and column

---@param rows table<integer, any> rows that clear
---@param row integer
---@param col integer
---@return FogClearing
function M.new(rows, row, col)
  local far = 0
  for other in pairs(rows) do
    far = math.max(far, math.abs(other - row))
  end
  return { row = row, col = col, reach = math.sqrt(far * far + HALF * HALF), cells = {} }
end

---@param clearing FogClearing
---@param progress number 0..1
---@param row integer
---@param col integer
---@return number fog how much of it is left, 0..1
---@return number glow of the fog, 0..1
---@return number light on the text, 0..1
function M.at(clearing, progress, row, col)
  local cells = clearing.cells[row] or {}
  clearing.cells[row] = cells
  if not cells[col] then
    local x, y = (col - clearing.col) / 2, row - clearing.row
    local distance = math.min(1, math.sqrt(x * x + y * y) / clearing.reach)
    local random = math.sin(row * 127.1 + col * 311.7) * 43758.5453 % 1
    local thick = require('iris.noise').fbm(col / 9, row / 2.5, 2)
    cells[col] = { SPREAD * distance + THICK * math.max(0, math.min(1, thick)) + RANDOM * random, random < EMBERS }
  end
  local delay, ember = cells[col][1], cells[col][2]
  local age = (progress - delay) / BURN
  if progress >= 1 or age < 0 then
    local warm = progress < 1 and math.max(0, 1 + (progress - delay) / WARMUP) or 0
    return progress < 1 and 1 or 0, warm * 0.5, warm * 0.4
  end
  local rest = math.max(0, 1 - age)
  local light = ember and (1 - progress) ^ 0.5 * (0.7 + 0.3 * math.sin(progress * 60 + col)) or rest
  return rest ^ 1.5, rest * rest, light
end

return M
