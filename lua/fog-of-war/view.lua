---The fog on screen: extmarks per buffer, the clock that turns looking at a line
---into having discovered it, and the one that makes the fog drift.
local M = {}

local align = require('fog-of-war.align')
local clearing = require('fog-of-war.clearing')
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
-- Frames per second while fog clears, which is over soon and worth a smooth look.
local CLEARING_FPS = 30
-- Above syntax highlighting, which would hide the light on the text.
local LIT = 200

---@class FogBuffer
---@field project FogProject
---@field rel string
---@field text string fingerprints of the content as last read or written
---@field step? { text: string, tx: string } unsaved text when an announcement ended
---@field print? { tick: integer, text: string }
---@field shown number when it was last opened
---@field fading? FogFading

---@class FogFading
---@field rows table<integer, string|false> author per row
---@field since integer
---@field tick integer
---@field hole FogClearing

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
      -- In a wide encoding half a character can look like the end of a line.
      lines[l] = line:find('[\128-\255]') and (vim.iconv(line, 'utf-8', encoding) or line):gsub('\n', '\0') or line
    end
  end
  local text = pool.fingerprint(lines)
  if attached then
    attached.print = { tick = tick, text = text }
  end
  return text
end

---Drops what was worked out about the content of a buffer. While Neovim reads a
---file again on its own, the change count is still that of the old content.
---@param buf integer
function M.forget(buf)
  local attached = M.buffers[buf]
  if attached then
    attached.print, attached.fading = nil, nil
  end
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

---@param buf integer
---@param row integer
---@param key string|nil
---@param time number
---@param hole FogClearing|nil where it is clearing
---@param progress number|nil how far that is
local function cover(buf, row, key, time, hole, progress)
  local line = api.nvim_buf_get_lines(buf, row - 1, row, false)[1] or ''
  local size = math.min(#line, REACH)
  ---The first byte of the character a byte is part of.
  local function whole(col)
    return col >= #line and #line or col + vim.str_utf_start(line, col + 1)
  end
  ---Highlights the line in runs of the same group.
  local function trace(step, priority, pick)
    local start, group = 0, nil
    local function flush(stop)
      if not group or stop <= start then
        return
      end
      api.nvim_buf_set_extmark(buf, mist, row - 1, whole(start), {
        end_row = stop > size and row or row - 1,
        end_col = stop > size and 0 or whole(stop),
        hl_eol = stop > size,
        hl_group = group,
        priority = priority,
        strict = false,
      })
    end
    for col = 0, size, step do
      local next_group = pick(col, col + step > size)
      if next_group ~= group then
        flush(col)
        start, group = col, next_group
      end
    end
    flush(size + 1)
  end

  if not hole then
    return trace(CELL, config.options.signs.priority, function(col, tail)
      return paint.cell(key, paint.sample(key, row, col + 1, time, tail))
    end)
  end
  -- The fog itself is as coarse as ever, only the hole in it is not.
  local cell, rgb
  trace(1, config.options.signs.priority, function(col, tail)
    local strength, glow = clearing.at(hole, progress, row, col)
    if strength <= 0 then
      return nil
    elseif tail or cell ~= math.floor(col / CELL) then
      cell = math.floor(col / CELL)
      rgb = paint.sample(key, row, cell * CELL + 1, time, tail)
    end
    return paint.cell(key, rgb, strength, glow)
  end)
  trace(1, LIT, function(col, tail)
    return not tail and paint.ink(key, (select(3, clearing.at(hole, progress, row, col)))) or nil
  end)
end

---Draws one frame of moving fog on the lines that are on screen.
---@return boolean moving whether another frame is needed
---@return boolean hurried whether it is needed sooner than usual
local function frame()
  local moving, hurried, time, done = false, false, uv.hrtime() / 1e6, {}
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
        local lifting = fading and fading.rows[row] ~= nil and (not mark or mark.s ~= align.UNSEEN)
        local key = lifting and fading.rows[row] or mark and mark.a or nil
        if not done[buf][row] and (lifting or mark and mark.s == align.UNSEEN) and paint.effects(key) then
          done[buf][row], attached.misty = true, true
          if lifting then
            cover(buf, row, key, time, fading.hole, (uv.now() - fading.since) / config.options.animation.fade)
          else
            cover(buf, row, key, time)
          end
          moving, hurried = moving or lifting or paint.moves(key), hurried or lifting
        end
      end
    end
  end
  return moving, hurried
end

---Draws the fog that is made of iris effects, and keeps it moving for as long
---as any of it is on screen.
function M.animate()
  local moves, hurries = frame()
  local function interval(hurried)
    return math.max(16, math.floor(1000 / math.max(config.options.animation.fps, hurried and CLEARING_FPS or 0)))
  end
  if not moves or config.options.animation.fps <= 0 or drift:is_active() and not hurries then
    return
  end
  drift:start(
    interval(hurries),
    interval(hurries),
    vim.schedule_wrap(function()
      local ok, moving, hurried = pcall(frame)
      if not ok or not moving or not focused and not hurried then
        drift:stop()
      else
        drift:set_repeat(interval(hurried))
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

---Whether a line is to stay undiscovered until its file is opened again.
---@param attached FogBuffer
---@param mark FogMark
---@return boolean
function M.kept(attached, mark)
  return mark.s == align.UNSEEN and mark.u ~= nil and mark.u >= attached.shown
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
        rows[row] = marks[row] and marks[row].s == align.UNSEEN and not M.kept(attached, marks[row]) or nil
      end
      if next(rows) then
        if config.options.animation.fps > 0 and config.options.animation.fade > 0 then
          local authors = {}
          for row in pairs(rows) do
            authors[row] = marks[row].a or false
          end
          local cursor = api.nvim_win_get_cursor(win)
          attached.fading = {
            rows = authors,
            since = uv.now(),
            tick = api.nvim_buf_get_changedtick(buf),
            hole = clearing.new(rows, cursor[1], cursor[2]),
          }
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
    attached = { project = project.get(root, flat), rel = rel, text = '', shown = project.clock() }
    M.buffers[buf] = attached
    attached.project.open[rel] = (attached.project.open[rel] or 0) + 1
  end
  return attached
end

---A buffer that was on no window is on one now, or was read again on request.
---@param buf integer
function M.opened(buf)
  if M.buffers[buf] then
    M.buffers[buf].shown = project.clock()
  end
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

---Takes the discovery of some lines back.
---@param buf integer
---@param rows table<integer, boolean>
---@return boolean changed
function M.undiscover(buf, rows)
  local attached = M.buffers[buf]
  return attached ~= nil and attached.project:advance(attached.rel, M.text(buf), rows, align.UNSEEN)
end

function M.stop()
  dwell:stop()
  drift:stop()
  for buf in pairs(M.buffers) do
    M.detach(buf)
  end
end

return M
