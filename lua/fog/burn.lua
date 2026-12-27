---What plays as a status window closes, with iris.nvim installed: the window is
---copied as it was and the copy is taken apart cell by cell, so it can play
---however the original went away, even when `:q` already closed it.
local M = {}

local api = vim.api
local ns = api.nvim_create_namespace('fog-burn')
local fx = api.nvim_create_namespace('fog-burn-frame')

-- Frames a second while it plays.
local FPS = 60
-- How the fire goes from its brightest edge to smoke, then to nothing.
local FIRE = { '#fff6c2', '#ffd36b', '#ff8a2a', '#e0401a', '#7a1a0a' }
local SMOKE = { '#6b6b6b', '#3d3d3d' }

---@class FogSnapshot
---@field lines string[]
---@field marks table[] highlight extmarks: row, col, end_col, group
---@field row integer screen row of the text, 0-based
---@field col integer screen column of the text, 0-based
---@field width integer
---@field height integer
---@field border any
---@field title any

---Everything needed to draw the window again. Taken while it still exists.
---@param win integer
---@return FogSnapshot|nil
function M.snapshot(win)
  if not api.nvim_win_is_valid(win) then
    return nil
  end
  local buf, config = api.nvim_win_get_buf(win), api.nvim_win_get_config(win)
  local marks = {}
  for _, mark in ipairs(api.nvim_buf_get_extmarks(buf, -1, 0, -1, { details = true })) do
    local details = mark[4]
    if details.hl_group and details.end_col then
      marks[#marks + 1] = { mark[2], mark[3], details.end_col, details.hl_group }
    end
  end
  local position = api.nvim_win_get_position(win)
  local framed = config.border and config.border ~= 'none' and #config.border ~= 0
  return {
    lines = api.nvim_buf_get_lines(buf, 0, -1, false),
    marks = marks,
    row = position[1] + (framed and 1 or 0),
    col = position[2] + (framed and 1 or 0),
    width = api.nvim_win_get_width(win),
    height = api.nvim_win_get_height(win),
    border = config.border,
    title = config.title,
    title_pos = config.title_pos,
  }
end

---Draws a snapshot again as a float nothing can focus.
---@param snap FogSnapshot
---@return integer win
local function copy(snap)
  local buf = api.nvim_create_buf(false, true)
  api.nvim_buf_set_lines(buf, 0, -1, false, snap.lines)
  for _, mark in ipairs(snap.marks) do
    pcall(api.nvim_buf_set_extmark, buf, ns, mark[1], mark[2], { end_col = mark[3], hl_group = mark[4] })
  end
  vim.bo[buf].bufhidden, vim.bo[buf].modifiable = 'wipe', false
  local framed = snap.border and snap.border ~= 'none' and #snap.border ~= 0
  local win = api.nvim_open_win(buf, false, {
    relative = 'editor',
    row = snap.row - (framed and 1 or 0),
    col = snap.col - (framed and 1 or 0),
    width = snap.width,
    height = snap.height,
    style = 'minimal',
    border = snap.border,
    title = snap.title,
    title_pos = snap.title and snap.title_pos or nil,
    focusable = false,
    noautocmd = true,
    zindex = 60,
  })
  vim.wo[win].wrap = false
  return win
end

---@type table<string, string>
local groups = {}

---@param fg string|nil
---@param bg string
---@return string
local function group(fg, bg)
  local key = (fg or '') .. bg
  if not groups[key] then
    groups[key] = ('FogBurn%s%s'):format((fg or 'none'):gsub('#', ''), bg:gsub('#', ''))
    api.nvim_set_hl(0, groups[key], { fg = fg, bg = bg })
  end
  return groups[key]
end

---Picks along a list of colours, 0 for the first and 1 for the last.
---@param list string[]
---@param at number
---@return string
local function along(list, at)
  local color = require('iris.color')
  at = math.max(0, math.min(1, at)) * (#list - 1)
  local i = math.min(#list - 2, math.floor(at))
  local mixed = color.mix(color.hex_to_rgb(list[i + 1]), color.hex_to_rgb(list[i + 2]), at - i)
  return color.rgb_to_hex(mixed)
end

---When each cell catches fire, 0 to 1: lower rows first, broken up by noise so
---the edge licks upward instead of rising as a line.
---@param width integer
---@param height integer
---@return number[][]
local function ignition(width, height)
  local noise, out = require('iris.noise'), {}
  local seed = math.random() * 100
  for row = 1, height do
    out[row] = {}
    local rise = height > 1 and (row - 1) / (height - 1) or 1
    for col = 1, width do
      out[row][col] = 0.45 * (1 - rise) + 0.55 * noise.fbm(col / 5 + seed, row / 2.2 + seed, 3)
    end
  end
  return out
end

---The cell at an age: nil while untouched, else its character, text colour and background.
---@param age number how far along the whole window is, 0 to 1
---@param at number when this cell catches fire
---@param under string the background the window sits on
---@return string|nil char
---@return string|nil fg
---@return string|nil bg
local function burning(age, at, under)
  local local_age = age * 1.45 - at * 0.95
  if local_age < 0 then
    return nil
  elseif local_age < 0.14 then
    local heat = local_age / 0.14
    return nil, along(FIRE, heat * 0.6), along(FIRE, 0.2 + heat * 0.6)
  elseif local_age < 0.32 then
    local cool = (local_age - 0.14) / 0.18
    return cool < 0.5 and '▒' or '░', along(SMOKE, cool), along({ FIRE[4], FIRE[5], under }, cool)
  elseif local_age < 0.5 then
    return '░', along({ SMOKE[2], under }, (local_age - 0.32) / 0.18), under
  end
  return ' ', nil, under
end

---Plays a close effect over a snapshot, then takes the copy away.
---@param snap FogSnapshot
---@param effect 'burn'|IrisNode|fun(win: integer, done: fun())
---@param duration integer milliseconds
function M.play(snap, effect, duration)
  local win = copy(snap)
  local buf = api.nvim_win_get_buf(win)
  local function done()
    if api.nvim_win_is_valid(win) then
      pcall(api.nvim_win_close, win, true)
    end
  end
  if type(effect) == 'function' then
    local ok, err = pcall(effect, win, vim.schedule_wrap(done))
    if not ok then
      done()
      vim.notify('fog: the close effect failed: ' .. tostring(err), vim.log.levels.ERROR)
    end
    return
  end

  local paint = require('fog.paint')
  local under = paint.background()
  local graph = effect ~= 'burn' and require('iris.engine.graph').compile(effect)
  local fire = ignition(snap.width, snap.height)
  local chars = vim.tbl_map(function(line)
    return vim.fn.split(line, [[\zs]])
  end, snap.lines)
  local start, timer = vim.uv.now(), assert(vim.uv.new_timer())

  local function frame()
    if timer:is_closing() then
      return
    elseif not api.nvim_win_is_valid(win) then
      return timer:close()
    end
    local age = math.min(1, (vim.uv.now() - start) / duration)
    api.nvim_buf_clear_namespace(buf, fx, 0, -1)
    local rows = {}
    for row = 1, snap.height do
      rows[row] = row
    end
    local result = graph
      and require('iris.engine.graph').run(graph, {
        time = age,
        width = snap.width,
        height = snap.height,
        top = 1,
        bottom = snap.height,
        rows = rows,
        probe = { color = require('iris.color').hex_to_rgb(under), transparent = false },
        under = function()
          return require('iris.color').hex_to_rgb(under)
        end,
      })
    for row = 1, math.min(snap.height, #snap.lines) do
      local chunks, start_col = {}, nil
      local function flush(col)
        if start_col then
          pcall(api.nvim_buf_set_extmark, buf, fx, row - 1, 0, {
            virt_text = chunks,
            virt_text_pos = 'overlay',
            virt_text_win_col = start_col,
          })
        end
        chunks, start_col = {}, nil
        return col
      end
      for col = 1, snap.width do
        local char, fg, bg
        if result then
          local out = result.at(row, col)
          bg = out and require('iris.color').rgb_to_hex(out) or nil
        else
          char, fg, bg = burning(age, fire[row][col], under)
        end
        if bg then
          start_col = start_col or col - 1
          chunks[#chunks + 1] = { char or chars[row] and chars[row][col] or ' ', group(fg, bg) }
        else
          flush(col)
        end
      end
      flush()
    end
    -- What is left fades out at the end, showing what it covered, the frame
    -- and its title with it.
    vim.wo[win].winblend = math.floor(math.max(0, age - 0.6) / 0.4 * 100)
    local frame_color = along({ FIRE[3], SMOKE[1], under }, math.max(0, age - 0.25) / 0.75)
    local edge = group(frame_color, under)
    vim.wo[win].winhighlight = ('FloatBorder:%s,FloatTitle:%s'):format(edge, edge)
    if age >= 1 then
      timer:stop()
      timer:close()
      done()
    end
  end
  timer:start(
    0,
    math.floor(1000 / FPS),
    vim.schedule_wrap(function()
      -- A frame that fails must not leave the copy on screen.
      local ok, err = pcall(frame)
      if not ok then
        if not timer:is_closing() then
          timer:close()
        end
        done()
        vim.notify('fog: the close effect failed: ' .. tostring(err), vim.log.levels.ERROR)
      end
    end)
  )
end

---Whether an effect can play: iris is needed for all but a function.
---@param effect any
---@return boolean
function M.available(effect)
  return effect ~= false
    and effect ~= nil
    and (type(effect) == 'function' or pcall(require, 'iris.noise') and pcall(require, 'iris.color'))
end

return M
