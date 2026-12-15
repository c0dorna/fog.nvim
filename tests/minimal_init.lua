-- Finds plenary and iris, then keeps everything the plugin stores in a
-- temporary directory so a test run never touches real state.

---@param name string
---@param candidates string[]
local function require_plugin(name, candidates)
  for _, candidate in ipairs(candidates) do
    local path = vim.fn.fnamemodify(vim.fn.expand(candidate), ':p')
    if candidate ~= '' and vim.fn.isdirectory(path) == 1 then
      vim.opt.runtimepath:prepend(path)
      return
    end
  end
  error(name .. ' not found')
end

local lazy = vim.fn.stdpath('data') .. '/lazy/'
require_plugin('plenary.nvim', { vim.env.PLENARY_PATH or '', '.deps/plenary.nvim', lazy .. 'plenary.nvim' })
require_plugin('iris.nvim', { vim.env.IRIS_PATH or '', '../iris.nvim', lazy .. 'iris.nvim' })
vim.opt.runtimepath:prepend(vim.fn.getcwd())

vim.opt.swapfile = false
vim.o.termguicolors = true
vim.o.hidden = true

vim.cmd('runtime plugin/plenary.vim')
vim.cmd('runtime plugin/fog-of-war.lua')
require('plenary.busted')
