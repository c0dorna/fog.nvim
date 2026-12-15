---A small float at the cursor. It closes once the cursor moves; asking for the
---same thing again moves into it, unless the answer has changed since.
local M = {}

local config = require('fog-of-war.config')

local ns = vim.api.nvim_create_namespace('fog-of-war-popup')

---@param title string
---@param lines { [1]: string, [2]: string|nil }[][] chunks of text and highlight, per line
---@return integer buf
---@return integer win
function M.show(title, lines)
  local text = vim.tbl_map(function(chunks)
    return table.concat(vim.tbl_map(function(chunk)
      return (chunk[1]:gsub('%c', ' '))
    end, chunks))
  end, lines)
  local buf, win = vim.lsp.util.open_floating_preview(text, '', {
    border = config.options.minimap.border,
    title = ' ' .. title .. ' ',
    focus_id = 'fog-of-war-' .. vim.fn.sha256(table.concat(text, '\n')),
  })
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
  return buf, win
end

return M
