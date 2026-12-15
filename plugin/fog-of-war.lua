if vim.g.loaded_fog_of_war then
  return
end
vim.g.loaded_fog_of_war = true

vim.api.nvim_create_user_command('Fog', function(opts)
  require('fog-of-war.commands').run(opts)
end, {
  nargs = '*',
  bang = true,
  range = true,
  desc = 'fog-of-war: open the minimap, or run a subcommand',
  complete = function(...)
    return require('fog-of-war.commands').complete(...)
  end,
})
