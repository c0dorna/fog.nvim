---The fog on screen: extmarks per buffer, and the clock that turns looking at
---a line into having discovered it.
local M = {}

local align = require('fog-of-war.align')
local config = require('fog-of-war.config')
local paint = require('fog-of-war.paint')
local project = require('fog-of-war.project')

local api, uv = vim.api, vim.uv
local ns = api.nvim_create_namespace('fog-of-war')

---@class FogBuffer
---@field project FogProject
---@field rel string
---@field text string[] content as last read or written
---@field steps { lines: string[], writing: boolean }[] unsaved text, each time writing went on or off
---@field fading? { rows: table<integer, boolean>, since: integer, tick: integer }

---@type table<integer, FogBuffer>
M.buffers = {}

local focused = true
local dwell = assert(uv.new_timer())
local fader = assert(uv.new_timer())

---@return integer
function M.namespace()
  return ns
end

---@param buf integer
---@return string[]
local function text(buf)
  return api.nvim_buf_get_lines(buf, 0, -1, false)
end

---@param buf integer
---@param row integer 1-based
---@param mark table
---@param background string|nil
local function place(buf, row, mark, background)
  local sign, group = paint.sign(mark.a, mark.s)
  api.nvim_buf_set_extmark(buf, ns, row - 1, 0, {
    sign_text = sign,
    sign_hl_group = group,
    line_hl_group = background,
    priority = config.options.signs.priority,
    invalidate = true,
  })
end

---@param buf integer
function M.draw(buf)
  local attached = M.buffers[buf]
  if not attached or not api.nvim_buf_is_loaded(buf) then
    return
  end
  local fading = attached.fading
  if fading and fading.tick ~= api.nvim_buf_get_changedtick(buf) then
    -- The rows belong to text that has moved on.
    attached.fading, fading = nil, nil
  end
  local step = fading
    and math.floor((uv.now() - fading.since) / config.options.fade.duration * config.options.fade.steps) + 1

  api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  for row, mark in pairs(attached.project:marks(attached.rel, text(buf))) do
    local groups = paint.groups(mark.a)
    place(
      buf,
      row,
      mark,
      mark.s == align.UNSEEN and groups.line or fading and fading.rows[row] and groups.fade[step] or nil
    )
  end
end

function M.draw_all()
  for buf in pairs(M.buffers) do
    M.draw(buf)
  end
end

local function animate()
  if fader:is_active() then
    return
  end
  local fade = config.options.fade
  fader:start(
    0,
    math.max(16, math.floor(fade.duration / math.max(1, fade.steps))),
    vim.schedule_wrap(function()
      local running = false
      for buf, attached in pairs(M.buffers) do
        if attached.fading then
          local over = uv.now() - attached.fading.since >= fade.duration
          attached.fading = not over and attached.fading or nil
          M.draw(buf)
          running = running or attached.fading ~= nil
        end
      end
      if not running then
        fader:stop()
      end
    end)
  )
end

---@param win integer
---@return table<integer, boolean> rows on screen and not inside a closed fold
local function visible_rows(win)
  return api.nvim_win_call(win, function()
    local rows, row, last = {}, vim.fn.line('w0'), vim.fn.line('w$')
    while row <= last do
      local fold_end = vim.fn.foldclosedend(row)
      if fold_end == -1 then
        rows[row] = true
        row = row + 1
      else
        row = fold_end + 1
      end
    end
    return rows
  end)
end

---Discovers whatever undiscovered lines are on screen right now.
function M.reveal()
  if not focused then
    return
  end
  for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
    local buf = api.nvim_win_get_buf(win)
    local attached = M.buffers[buf]
    -- Whoever announced to be writing is not the one exploring.
    if attached and not attached.project.writing then
      local lines, rows = text(buf), {}
      local marks = attached.project:marks(attached.rel, lines)
      if next(marks) then
        for row in pairs(visible_rows(win)) do
          rows[row] = marks[row] and marks[row].s == align.UNSEEN or nil
        end
      end
      if next(rows) then
        if config.options.fade.steps > 0 and config.options.fade.duration > 0 then
          attached.fading = { rows = rows, since = uv.now(), tick = api.nvim_buf_get_changedtick(buf) }
          animate()
        end
        attached.project:advance(attached.rel, lines, rows, align.SEEN)
      end
    end
  end
end

---Restarts the clock. Called whenever what is on screen may have changed, so a
---line only counts once it has been still for the whole delay.
function M.look()
  dwell:stop()
  dwell:start(config.options.delay, 0, vim.schedule_wrap(M.reveal))
end

---@param value boolean
function M.set_focused(value)
  focused = value
  if focused then
    M.look()
  else
    dwell:stop()
  end
end

---Starts following a buffer. Returns nil for anything that is not a file in a
---git worktree.
---@param buf integer
---@return FogBuffer|nil
function M.attach(buf)
  local name = api.nvim_buf_get_name(buf)
  if vim.bo[buf].buftype ~= '' or name == '' or name:match('^%a[%w+.-]*://') then
    return nil
  end
  local root, rel = project.locate(name)
  if not root or not rel then
    return nil
  end
  local attached = M.buffers[buf]
  if not attached or attached.rel ~= rel or attached.project.root ~= root then
    M.detach(buf)
    attached = { project = project.get(root), rel = rel, text = {}, steps = {} }
    M.buffers[buf] = attached
    attached.project.open[rel] = (attached.project.open[rel] or 0) + 1
  end
  return attached
end

---@param buf integer
function M.detach(buf)
  local attached = M.buffers[buf]
  if not attached then
    return
  end
  M.buffers[buf] = nil
  local open = attached.project.open
  open[attached.rel] = open[attached.rel] and open[attached.rel] > 1 and open[attached.rel] - 1 or nil
  if api.nvim_buf_is_valid(buf) then
    api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  end
end

---The foggy block around a row, whatever the state of each line in it.
---@param buf integer
---@param row integer
---@return table<integer, boolean> rows
function M.block(buf, row)
  local attached, rows = M.buffers[buf], {}
  local marks = attached and attached.project:marks(attached.rel, text(buf)) or {}
  for _, direction in ipairs({ -1, 1 }) do
    local l = row
    while marks[l] do
      rows[l] = true
      l = l + direction
    end
  end
  return rows
end

---@param buf integer
---@param rows table<integer, boolean>
---@return boolean changed
function M.acknowledge(buf, rows)
  local attached = M.buffers[buf]
  return attached ~= nil and attached.project:advance(attached.rel, text(buf), rows, nil)
end

function M.stop()
  dwell:stop()
  fader:stop()
  for buf in pairs(M.buffers) do
    M.detach(buf)
  end
end

return M
