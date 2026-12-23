---The default fog when iris.nvim is around: banks of mist in the colour of the
---contributor, drifting over a slow swell, with a spark here and there.
local M = {}

---@param tint string '#rrggbb'
---@param strength number 1 for the latest batch, less for older ones
---@return IrisEffect[]
function M.effects(tint, strength)
  local fx, noise = require('iris.fx'), require('iris.noise')
  local color = require('iris.color')
  local target = color.hex_to_rgb(tint)

  ---Two layers of noise moving at different speeds. Bent by each other they
  ---never repeat, and tear and close the way fog does.
  local mist = fx.custom({
    kind = 'recolor',
    name = 'mist',
    animated = true,
    fn = function(cell, ctx)
      local time = ctx.time / 1000
      local x, y = cell.col / 26, cell.row / 5
      local far = noise.fbm(x * 0.6 + time * 0.10, y * 0.6 + time * 0.03, 2)
      local near = noise.fbm(x - time * 0.22 + far * 1.6, y + far * 1.2, 3)
      local density = math.max(0, math.min(1, (near * 0.65 + far * 0.35 - 0.28) * 2.2))
      return color.mix(cell.color, target, (0.2 + 0.24 * density * density) * strength)
    end,
  })
  return {
    fx.oceanic({ speed = 0.04, frequency = 1.1, intensity = 0.3, blend = 'screen', alpha = 0.1 * strength }),
    mist,
    fx.galaxy({
      speed = 0.35,
      density = 0.012,
      hue = color.rgb_to_hsl(target).h,
      blend = 'screen',
      alpha = 0.22 * strength,
    }),
  }
end

return M
