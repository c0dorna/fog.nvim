---The fog on screen: extmarks per buffer, the clock that turns looking at a line
---into having discovered it, and the one that makes the fog drift.
local M = {}

local align = require('fog-of-war.align')
local config = require('fog-of-war.config')
local paint = require('fog-of-war.paint')
local pool = require('fog-of-war.pool')
local project = require('fog-of-war.project')

local api, uv = vim.api, vim.uv
local ns = api.nvim_create_namespace('fog-of-war')
local mist = api.nvim_create_namespace('fog-of-war-mist')

-- Bytes of text sampled as one cell of moving fog.
local CELL = 3
-- Longer lines are covered by a single colour from here on.
local REACH = 240
-- In a file that is a single place, how far around the cursor signs are drawn.
local AROUND = 500

---@class FogBuffer
---@field project FogProject
---@field rel string
---@field text string fingerprints of the content as last read or written
---@field step? { text: string, tx: string } unsaved text when an announcement ended
---@field print? { tick: integer, text: string }
---@field fading? { rows: table<integer, string|false>, since: integer, tick: integer } author per row

---@type table<integer, FogBuffer>
M.buffers = {}

local focused = true
local dwell = assert(uv.new_timer())
local drift = assert(uv.new_timer())

---@return integer
function M.namespace()
  return ns
end

---Fingerprints of what a buffer holds right now, as it would be on disk.
---@param buf integer
---@return string
function M.text(buf)
  local attached, tick = M.buffers[buf], api.nvim_buf_get_changedtick(buf)
  if attached and attached.print and attached.print.tick == tick then
    return attached.print.text
  end
  local lines, encoding = api.nvim_buf_get_lines(buf, 0, -1, false), vim.bo[buf].fileencoding
  if encoding ~= '' and encoding ~= 'utf-8' then
    for l, line in ipairs(lines) do
      lines[l] = line:find('[\128-\255]') and vim.iconv(line, 'utf-8', encoding) or line
    end
  end
  local text = pool.fingerprint(lines)
  if attached then
    attached.print = { tick = tick, text = text }
  end
  return text
end

---@param buf integer
---@return table<integer, FogMark> marks of what is in the fog
local function foggy(buf)
  local attached, out = M.buffers[buf], {}
  for row, mark in pairs(attached and attached.project:marks(attached.rel, M.text(buf)) or {}) do
    out[row] = mark.s ~= align.KNOWN and mark or nil
  end
  return out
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

---@param buf integer
function M.draw(buf)
  local attached = M.buffers[buf]
  if not attached or not api.nvim_buf_is_loaded(buf) then
    return
  end
  local marks, first, last = foggy(buf), 1, math.huge
  -- One place can be a million lines. Signs are only needed where somebody is.
  if next(marks) and attached.project:is_whole(attached.rel) then
    local win = vim.fn.bufwinid(buf)
    local row = win > 0 and api.nvim_win_get_cursor(win)[1] or 1
    first, last = row - AROUND, row + AROUND
  end
  api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  for row, mark in pairs(marks) do
    if row >= first and row <= last then
      local sign, group = paint.sign(mark.a, mark.s)
      api.nvim_buf_set_extmark(buf, ns, row - 1, 0, {
        sign_text = sign,
        sign_hl_group = group,
        -- Would hide the moving fog, which is drawn cell by cell.
        line_hl_group = mark.s == align.UNSEEN and not paint.effects(mark.a) and paint.groups(mark.a).line or nil,
        priority = config.options.signs.priority,
        invalidate = true,
      })
    end
  end
  M.animate()
end

---How much is left of a cell of fog that is clearing. Thin spots go first, so
---it tears open instead of fading evenly.
---@param progress number 0..1
---@param row integer
---@param col integer
---@return number 0..1
local function remains(progress, row, col)
  local thickness = require('iris.noise').fbm(col / 14, row / 3, 2)
  return math.max(0, math.min(1, (1 - progress) * 2.2 - (1 - thickness) * 1.2 * math.min(1, progress * 4)))
end

---@param buf integer
---@param row integer
---@param key string|nil
---@param time number
---@param progress number|nil how far it has cleared
local function cover(buf, row, key, time, progress)
  local line = api.nvim_buf_get_lines(buf, row - 1, row, false)[1] or ''
  local size, start, group = math.min(#line, REACH), 0, nil
  ---The first byte of the character a byte is part of.
  local function whole(col)
    return col >= #line and #line or col + vim.str_utf_start(line, col + 1)
  end
  local function flush(stop)
    if not group or stop <= start then
      return
    end
    api.nvim_buf_set_extmark(buf, mist, row - 1, whole(start), {
      end_row = stop > size and row or row - 1,
      end_col = stop > size and 0 or whole(stop),
      hl_eol = stop > size,
      hl_group = group,
      priority = config.options.signs.priority,
      strict = false,
    })
  end
  for col = 0, size, CELL do
    local strength = progress and remains(progress, row, col) or 1
    local next_group = strength > 0 and paint.cell(key, row, col + 1, time, strength, col + CELL > size) or nil
    if next_group ~= group then
      flush(col)
      start, group = col, next_group
    end
  end
  flush(size + 1)
end

---Draws one frame of moving fog on the lines that are on screen.
---@return boolean moving whether another frame is needed
local function frame()
  local moving, time, done = false, uv.hrtime() / 1e6, {}
  for buf, attached in pairs(M.buffers) do
    local fading = attached.fading
    if
      fading
      and (fading.tick ~= api.nvim_buf_get_changedtick(buf) or uv.now() - fading.since >= config.options.animation.fade)
    then
      attached.fading = nil
    end
    if attached.misty then
      api.nvim_buf_clear_namespace(buf, mist, 0, -1)
      attached.misty = nil
    end
  end
  for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
    local buf = api.nvim_win_get_buf(win)
    local attached = M.buffers[buf]
    if attached then
      local marks, fading = foggy(buf), attached.fading
      done[buf] = done[buf] or {}
      for row in pairs((next(marks) or fading) and visible_rows(win) or {}) do
        local mark = marks[row]
        local clearing = fading and fading.rows[row] ~= nil and (not mark or mark.s ~= align.UNSEEN)
        local key = clearing and fading.rows[row] or mark and mark.a or nil
        if not done[buf][row] and (clearing or mark and mark.s == align.UNSEEN) and paint.effects(key) then
          done[buf][row], attached.misty = true, true
          cover(buf, row, key, time, clearing and (uv.now() - fading.since) / config.options.animation.fade or nil)
          moving = moving or clearing or paint.moves(key)
        end
      end
    end
  end
  return moving
end

---Draws the fog that is made of iris effects, and keeps it moving for as long
---as any of it is on screen.
function M.animate()
  local fps = config.options.animation.fps
  if not frame() or fps <= 0 or drift:is_active() then
    return
  end
  local interval = math.max(16, math.floor(1000 / fps))
  drift:start(
    interval,
    interval,
    vim.schedule_wrap(function()
      local ok, moving = pcall(frame)
      if not ok or not moving or not focused then
        drift:stop()
      end
      if not ok then
        vim.notify('fog-of-war: ' .. moving, vim.log.levels.ERROR)
      end
    end)
  )
end

function M.draw_all()
  for buf in pairs(M.buffers) do
    M.draw(buf)
  end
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
    if attached and not attached.project.tx then
      local marks, rows = foggy(buf), {}
      for row in pairs(next(marks) and visible_rows(win) or {}) do
        rows[row] = marks[row] and marks[row].s == align.UNSEEN or nil
      end
      if next(rows) then
        if config.options.animation.fps > 0 and config.options.animation.fade > 0 then
          local authors = {}
          for row in pairs(rows) do
            authors[row] = marks[row].a or false
          end
          attached.fading = { rows = authors, since = uv.now(), tick = api.nvim_buf_get_changedtick(buf) }
        end
        attached.project:advance(attached.rel, M.text(buf), rows, align.SEEN)
      end
    end
  end
end

---Restarts the clock. Called whenever what is on screen may have changed, so a
---line only counts once it has been still for the whole delay.
function M.look()
  M.animate()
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

---Starts following a buffer. Returns nil for anything that is not a file.
---@param buf integer
---@return FogBuffer|nil
function M.attach(buf)
  local name = api.nvim_buf_get_name(buf)
  if vim.bo[buf].buftype ~= '' or name == '' or name:match('^%a[%w+.-]*://') then
    return nil
  end
  local root, rel, flat = project.locate(name)
  if not root or not rel or vim.fn.isdirectory(name) == 1 then
    return nil
  end
  local attached = M.buffers[buf]
  if not attached or attached.rel ~= rel or attached.project.root ~= root then
    M.detach(buf)
    attached = { project = project.get(root, flat), rel = rel, text = '' }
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
    api.nvim_buf_clear_namespace(buf, mist, 0, -1)
  end
end

---The foggy block around a row, whatever the state of each line in it.
---@param buf integer
---@param row integer
---@return table<integer, boolean> rows
function M.block(buf, row)
  local marks, rows = foggy(buf), {}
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
  return attached ~= nil and attached.project:advance(attached.rel, M.text(buf), rows, align.KNOWN)
end

function M.stop()
  dwell:stop()
  drift:stop()
  for buf in pairs(M.buffers) do
    M.detach(buf)
  end
end

return M
