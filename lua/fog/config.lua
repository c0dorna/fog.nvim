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
  -- a plain tint without, false is always the plain tint. Or layers applied in
  -- order, wirings of iris nodes or effects from `iris.fx.custom`, given the
  -- contributor colour as '#rrggbb', faded for older batches, and how much of it
  -- is left, 1 for the latest.
  ---@type nil|false|fun(color: string, strength: number): (IrisNode|IrisEffect)[]
  effects = nil,

  -- The map and the timeline: a split on the right, or along the bottom with
  -- 'horizontal'. Width is for the first, height for the second. Icons come
  -- from mini.icons or nvim-web-devicons when either is installed, else from a
  -- Nerd Font; false leaves them out.
  minimap = { layout = 'vertical', width = 48, height = 16, icons = true },

  -- Things found this many seconds apart are one step of the timeline, as when
  -- a build writes many files. 0 gives every find a step. `b` in the timeline
  -- switches between the two while it is open.
  timeline = { burst = 10 },

  status = {
    border = 'rounded',
    -- Only with iris.nvim: what plays as the status window closes. false for
    -- nothing, 'burn' to burn it away, an iris wiring run over its cells for
    -- `duration` with its age from 0 to 1 as `time`, or a function given the
    -- window and a callback to close it with once it is done.
    ---@type false|'burn'|IrisNode|fun(win: integer, done: fun())
    close = false,
    duration = 500,
    -- Lights up the [q] in its corner under the mouse. Turns on
    -- 'mousemoveevent' while the window is open, and back afterwards.
    hover = true,
  },

  -- Larger files count as a single place instead of line by line.
  max_file_size = 1024 * 1024,

  -- Must match FOG_DATA for the `fog` command when changed.
  data = vim.fn.stdpath('data') .. '/fog',
}

M.options = vim.deepcopy(M.defaults)

---What `setup` was called with.
---@type FogConfig|nil
M.given = nil

---What was kept under the plugin's earlier name moves along. The `fog` script
---may have made the new directory first, so it is merged: what is there already
---stays, and what is left of the old directory with it.
---@param from string
---@param to string
local function move(from, to)
  if not vim.uv.fs_stat(to) and vim.uv.fs_rename(from, to) then
    return
  end
  for name, type in vim.fs.dir(from) do
    local there = vim.uv.fs_stat(to .. '/' .. name)
    if not there then
      vim.uv.fs_rename(from .. '/' .. name, to .. '/' .. name)
    elseif type == 'directory' and there.type == 'directory' then
      move(from .. '/' .. name, to .. '/' .. name)
    end
  end
  vim.uv.fs_rmdir(from)
end

---@param options FogConfig|nil
function M.setup(options)
  M.given = options
  M.options = vim.tbl_deep_extend('force', vim.deepcopy(M.defaults), options or {})
  if not (options or {}).data then
    move(vim.fs.dirname(M.defaults.data) .. '/fog-of-war', M.options.data)
  end
end

return M
