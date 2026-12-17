local M = {}

---@class FogConfig
M.defaults = {
  enabled = true,

  -- How long a line has to stay on screen before it counts as discovered.
  delay = 1200,

  -- Only with iris.nvim: how often the fog moves, 0 holds it still, and how
  -- long it takes to clear once a line is discovered.
  animation = { fps = 12, fade = 1000 },

  signs = {
    undiscovered = '▓',
    discovered = '░',
    -- Above gitsigns (6) and diagnostics (10 and up): in a sign column one
    -- cell wide a discovered line would otherwise lose its only indicator.
    priority = 20,
  },

  -- Colour for your own content and for anything not committed yet. Like that of
  -- contributors it is at its brightest for the latest batch, and fades with age.
  color = '#e0af68',

  -- What the status window is about, in the text and in its list of changes.
  selected = '#4fd6ff',

  -- Extra emails that are also you, next to git's own `user.email`.
  me = {},

  contributors = {
    -- false paints everything with `color`, whoever wrote it.
    enabled = true,
    -- Pin somebody to a colour: ['jane@example.com'] = '#ff0000'
    colors = {},
  },

  -- The colour being shifted. nil uses `Normal`, then whatever the terminal
  -- reports, which is what matters for a transparent colorscheme.
  background = nil,

  -- What the fog is made of. nil is drifting mist with iris.nvim installed and
  -- a plain tint without, false is always the plain tint. Or any iris effects,
  -- given the contributor colour as '#rrggbb', faded for older batches, and how
  -- much of it is left, 1 for the latest.
  ---@type nil|false|fun(color: string, strength: number): IrisEffect[]
  effects = nil,

  minimap = { width = 48, border = 'rounded' },

  -- Larger files count as a single place instead of line by line.
  max_file_size = 1024 * 1024,

  -- Must match FOG_DATA for the `fog` command when changed.
  data = vim.fn.stdpath('data') .. '/fog-of-war',
}

M.options = vim.deepcopy(M.defaults)

---What `setup` was called with.
---@type FogConfig|nil
M.given = nil

---@param options FogConfig|nil
function M.setup(options)
  M.given = options
  M.options = vim.tbl_deep_extend('force', vim.deepcopy(M.defaults), options or {})
end

return M
