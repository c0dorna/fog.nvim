---Text with highlights, in a float for a glance or in a window for reading.
local M = {}

local config = require('fog.config')

local ns = vim.api.nvim_create_namespace('fog-popup')

---Chunks of text and highlight, per line. A line whose first chunk has `right` set
---is pushed against the right edge.
---@alias FogText { [1]: string, [2]: string|nil, right?: boolean }[][]

-- What closes a status window, in its top right corner.
M.BUTTON = '[q]'

---@param lines FogText
---@return string[]
local function plain(lines)
  return vim.tbl_map(function(chunks)
    return table.concat(vim.tbl_map(function(chunk)
      return (chunk[1]:gsub('%c', ' '))
    end, chunks))
  end, lines)
end

---@param buf integer
---@param lines FogText
local function highlight(buf, lines)
  vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  for row, chunks in ipairs(lines) do
    local col = 0
    for _, chunk in ipairs(chunks) do
      if chunk[2] then
        vim.api.nvim_buf_set_extmark(buf, ns, row - 1, col, { end_col = col + #chunk[1], hl_group = chunk[2] })
      end
      col = col + #chunk[1]
    end
  end
end

---Where a float of this size goes by the cursor of the current window: below it when
---there is room, above it when not, as hover windows do. In a window not much wider
---than the float, it sits in the middle of it instead, so it never hangs off one side.
---@param width integer
---@param height integer
---@param title string
---@return table config for `nvim_open_win` or `nvim_win_set_config`
local function beside_cursor(width, height, title)
  local border = (config.options.status or {}).border or config.options.minimap.border or 'rounded'
  local opts = vim.lsp.util.make_floating_popup_options(width, height, { border = border, title = ' ' .. title .. ' ' })
  opts.focusable = true
  local win = vim.api.nvim_get_current_win()
  local room = vim.api.nvim_win_get_width(win)
  if room < width + 50 and vim.api.nvim_win_get_config(win).relative == '' then
    local line, frame = vim.fn.winline(), border == 'none' and 0 or 2
    local below = line + height + frame <= vim.api.nvim_win_get_height(win)
    opts.relative, opts.win, opts.anchor = 'win', win, 'NW'
    opts.row = below and line or math.max(0, line - 1 - height - frame)
    opts.col = math.max(0, math.floor((room - width - frame) / 2))
  end
  return opts
end

---The width the lines need, the button in the corner and right-aligned lines included.
---@param text string[]
---@param least integer
---@return integer
local function width_of(text, least)
  local width = least
  for i, line in ipairs(text) do
    -- The first line shares its row with the button.
    local extra = i == 1 and #M.BUTTON + 2 or 0
    width = math.max(width, math.min(vim.fn.strdisplaywidth(line) + extra, vim.o.columns - 4))
  end
  return width
end

---Pushes the right-aligned lines to the edge and puts the button in the corner. Both
---need the final width, so this comes after it is known.
---@param text string[]
---@param lines FogText
---@param width integer
---@return integer col where the button starts, in bytes
local function lay_out(text, lines, width)
  for i, line in ipairs(lines) do
    if line[1] and line[1].right then
      local pad = math.max(0, width - vim.fn.strdisplaywidth(text[i]))
      text[i] = (' '):rep(pad) .. text[i]
      table.insert(line, 1, { (' '):rep(pad) })
    end
  end
  text[1] = text[1] or ''
  local pad = math.max(1, width - #M.BUTTON - vim.fn.strdisplaywidth(text[1]))
  local col = #text[1] + pad
  text[1] = text[1] .. (' '):rep(pad) .. M.BUTTON
  return col
end

---A float at the cursor that stays until it is closed: unlike a hover window it does not
---go away when the cursor moves, so it can follow it. `place` moves it.
---@param title string
---@param lines FogText
---@return integer win
function M.show(title, lines)
  local buf, text = vim.api.nvim_create_buf(false, true), plain(lines)
  local width = width_of(text, 1)
  vim.b[buf].fog_button = lay_out(text, lines, width)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, text)
  vim.bo[buf].modifiable, vim.bo[buf].bufhidden = false, 'wipe'
  highlight(buf, lines)
  local win = vim.api.nvim_open_win(buf, false, beside_cursor(width, math.min(#text, vim.o.lines - 4), title))
  vim.wo[win].wrap, vim.wo[win].linebreak = true, true
  return win
end

---Moves a float back beside the cursor of the current window, at its present size, and
---gives it a title.
---@param win integer
---@param title string
function M.place(win, title)
  local height = math.min(vim.api.nvim_win_text_height(win, {}).all, vim.o.lines - 4)
  vim.api.nvim_win_set_config(win, beside_cursor(vim.api.nvim_win_get_width(win), height, title))
end

---Puts something else into a float that is open. It never gets narrower, so it
---does not twitch while numbers change.
---@param win integer
---@param lines FogText
function M.update(win, lines)
  local buf, text = vim.api.nvim_win_get_buf(win), plain(lines)
  local width = width_of(text, vim.api.nvim_win_get_width(win))
  vim.b[buf].fog_button = lay_out(text, lines, width)
  if vim.deep_equal(text, vim.api.nvim_buf_get_lines(buf, 0, -1, false)) then
    return
  end
  local cursor = vim.api.nvim_win_get_cursor(win)
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, text)
  vim.bo[buf].modifiable = false
  highlight(buf, lines)
  -- Someone reading in it keeps their place.
  pcall(vim.api.nvim_win_set_cursor, win, cursor)
  vim.api.nvim_win_set_config(win, { width = width })
  local height = math.min(vim.api.nvim_win_text_height(win, {}).all, vim.o.lines - 4)
  vim.api.nvim_win_set_config(win, { height = height })
end

---A buffer in a split that stays until it is closed, `q` included. The next
---page takes over the same window.
---@param name string
---@param lines FogText
---@return integer buf
function M.page(name, lines)
  local buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, plain(lines))
  highlight(buf, lines)
  local win
  for _, candidate in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    win = vim.w[candidate].fog_page and candidate or win
  end
  if win then
    vim.api.nvim_win_set_buf(win, buf)
    vim.api.nvim_set_current_win(win)
  else
    win = vim.api.nvim_open_win(buf, true, {
      split = 'below',
      win = -1,
      height = math.min(#lines, math.floor(vim.o.lines / 2)),
    })
    vim.w[win].fog_page = true
  end
  vim.wo[win].number, vim.wo[win].relativenumber, vim.wo[win].signcolumn = false, false, 'no'
  vim.wo[win].wrap, vim.wo[win].linebreak = true, true
  vim.bo[buf].bufhidden, vim.bo[buf].modifiable = 'wipe', false
  pcall(vim.api.nvim_buf_set_name, buf, 'fog://' .. name)
  vim.keymap.set('n', 'q', '<cmd>close<cr>', { buffer = buf, nowait = true })
  return buf
end

return M
