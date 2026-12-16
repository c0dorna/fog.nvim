---Colour arithmetic on '#rrggbb' and `{ r, g, b }`.
local M = {}

---@alias FogRgb { r: integer, g: integer, b: integer }

---@param value number
---@return integer
local function clamp(value)
  return math.max(0, math.min(255, math.floor(value + 0.5)))
end

---@param hex string
---@return FogRgb
function M.parse(hex)
  return { r = tonumber(hex:sub(2, 3), 16), g = tonumber(hex:sub(4, 5), 16), b = tonumber(hex:sub(6, 7), 16) }
end

---@param rgb FogRgb
---@return string
function M.format(rgb)
  return ('#%02x%02x%02x'):format(clamp(rgb.r), clamp(rgb.g), clamp(rgb.b))
end

---@param a FogRgb
---@param b FogRgb
---@param amount number 0 gives `a`, 1 gives `b`
---@return FogRgb
function M.mix(a, b, amount)
  return { r = a.r + (b.r - a.r) * amount, g = a.g + (b.g - a.g) * amount, b = a.b + (b.b - a.b) * amount }
end

---@param hex string
---@return number hue in degrees
function M.hue(hex)
  local rgb = M.parse(hex)
  local high, low = math.max(rgb.r, rgb.g, rgb.b), math.min(rgb.r, rgb.g, rgb.b)
  if high == low then
    return 0
  end
  local range = high - low
  local sector = high == rgb.r and (rgb.g - rgb.b) / range % 6
    or high == rgb.g and (rgb.b - rgb.r) / range + 2
    or (rgb.r - rgb.g) / range + 4
  return sector * 60
end

---@param h number degrees
---@param s number 0..1
---@param l number 0..1
---@return string hex
function M.hsl(h, s, l)
  local function channel(n)
    local k = (n + h / 30) % 12
    return (l - s * math.min(l, 1 - l) * math.max(-1, math.min(k - 3, 9 - k, 1))) * 255
  end
  return M.format({ r = channel(0), g = channel(8), b = channel(4) })
end

return M
