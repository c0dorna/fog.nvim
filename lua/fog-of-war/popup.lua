---Text with highlights, in a float for a glance or in a window for reading.
local M = {}

local config = require('fog-of-war.config')

local ns = vim.api.nvim_create_namespace('fog-of-war-popup')

---@alias FogText { [1]: string, [2]: string|nil }[][] chunks of text and highlight, per line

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

---A small float at the cursor. It closes once the cursor moves; asking for the
---same thing again moves into it.
---@param title string
---@param lines FogText
---@return integer win
function M.show(title, lines)
  local buf, win = vim.lsp.util.open_floating_preview(plain(lines), '', {
    border = config.options.minimap.border,
    title = ' ' .. title .. ' ',
    focus_id = 'fog-of-war-' .. title,
  })
  highlight(buf, lines)
  return win
end

---Puts something else into a float that is open. It never gets narrower, so it
---does not twitch while numbers change.
---@param win integer
---@param lines FogText
function M.update(win, lines)
  local buf, text, width = vim.api.nvim_win_get_buf(win), plain(lines), vim.api.nvim_win_get_width(win)
  if vim.deep_equal(text, vim.api.nvim_buf_get_lines(buf, 0, -1, false)) then
    return
  end
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, text)
  vim.bo[buf].modifiable = false
  highlight(buf, lines)
  for _, line in ipairs(text) do
    width = math.max(width, math.min(vim.fn.strdisplaywidth(line), vim.o.columns - 4))
  end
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
    win = vim.w[candidate].fog_of_war_page and candidate or win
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
    vim.w[win].fog_of_war_page = true
  end
  vim.wo[win].number, vim.wo[win].relativenumber, vim.wo[win].signcolumn = false, false, 'no'
  vim.wo[win].wrap, vim.wo[win].linebreak = true, true
  vim.bo[buf].bufhidden, vim.bo[buf].modifiable = 'wipe', false
  pcall(vim.api.nvim_buf_set_name, buf, 'fog-of-war://' .. name)
  vim.keymap.set('n', 'q', '<cmd>close<cr>', { buffer = buf, nowait = true })
  return buf
end

return M
