if vim.g.loaded_fog_of_war then
  return
end
vim.g.loaded_fog_of_war = true

local function fog()
  return require('fog-of-war')
end

---@type table<string, { run: fun(args: string[], opts: table), complete?: string[] }>
local subcommands = {
  map = {
    run = function()
      fog().minimap()
    end,
  },
  next = {
    run = function()
      fog().next()
    end,
  },
  prev = {
    run = function()
      fog().prev()
    end,
  },
  ack = {
    run = function(args, opts)
      fog().ack(args[1], { unseen = opts.bang, range = opts.range > 0 and { opts.line1, opts.line2 } or nil })
    end,
    complete = { 'hunk', 'file', 'all' },
  },
  write = {
    run = function(args)
      local on = nil
      if args[1] then
        on = args[1] == 'on'
      end
      fog().write(on)
    end,
    complete = { 'on', 'off' },
  },
  cover = {
    run = function(args)
      fog().cover(args[1])
    end,
  },
  sync = {
    run = function()
      fog().sync(0)
    end,
  },
  enable = {
    run = function()
      fog().enable()
    end,
  },
  disable = {
    run = function()
      fog().disable()
    end,
  },
  toggle = {
    run = function()
      fog().toggle()
    end,
  },
}

vim.api.nvim_create_user_command('Fog', function(opts)
  local args = vim.list_slice(opts.fargs, 2)
  local command = subcommands[opts.fargs[1] or 'map']
  local allowed = command and command.complete
  if not command or (allowed and args[1] and not vim.tbl_contains(allowed, args[1])) then
    return vim.notify('fog-of-war: unknown command: ' .. opts.args, vim.log.levels.ERROR)
  end
  command.run(args, opts)
end, {
  nargs = '*',
  bang = true,
  range = true,
  desc = 'fog-of-war: open the minimap, or run a subcommand',
  complete = function(lead, line)
    local words = vim.split(line:gsub('^.*Fog!?%s+', ''), '%s+')
    local pool = #words <= 1 and vim.tbl_keys(subcommands) or (subcommands[words[1]] or {}).complete or {}
    table.sort(pool)
    return vim.tbl_filter(function(candidate)
      return vim.startswith(candidate, lead)
    end, pool)
  end,
})
