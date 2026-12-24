---The default fog when iris.nvim is around: banks of mist in the colour of the
---contributor, drifting over a slow swell, with a spark here and there.
local M = {}

---@param tint string '#rrggbb'
---@param strength number 1 for the latest batch, less for older ones
---@return (IrisEffect|IrisNode)[] layers, applied in order
function M.effects(tint, strength)
  local fx, noise, n, recipes = require('iris.fx'), require('iris.noise'), require('iris.node'), require('iris.recipes')
  local color = require('iris.color')
  local target = color.hex_to_rgb(tint)
  local hue = color.rgb_to_hsl(target).h

  ---Two layers of noise moving at different speeds. Bent by each other they
  ---never repeat, and tear and close the way fog does.
  local mist = fx.custom({
    kind = 'recolor',
    name = 'mist',
    animated = true,
    positional = true,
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
    n.blend({
      over = recipes.oceanic({ speed = 0.04, frequency = 1.1, intensity = 0.3 }),
      mode = 'screen',
      alpha = 0.1 * strength,
    }),
    mist,
    n.blend({
      over = recipes.galaxy({
        speed = 0.35,
        density = 0.012,
        color = color.rgb_to_hex(color.hsl_to_rgb({ h = hue, s = 0.7, l = 0.85 })),
      }),
      mode = 'screen',
      alpha = 0.22 * strength,
    }),
  }
end

return M
