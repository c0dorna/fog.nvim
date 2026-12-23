if vim.g.loaded_fog then
  return
end
vim.g.loaded_fog = true

vim.api.nvim_create_user_command('Fog', function(opts)
  require('fog.commands').run(opts)
end, {
  nargs = '*',
  bang = true,
  range = true,
  desc = 'fog: open the minimap, or run a subcommand',
  complete = function(...)
    return require('fog.commands').complete(...)
  end,
})
