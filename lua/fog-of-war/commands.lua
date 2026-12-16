---Every `:Fog` subcommand, together with the help it shows about itself.
local M = {}

local function fog()
  return require('fog-of-war')
end

---@class FogCommand
---@field name string
---@field usage string
---@field brief string one line, for the overview
---@field detail string[] what else there is to know
---@field complete? string[] the only values its argument may have
---@field run fun(args: string[], opts: table)

---@type FogCommand[]
M.list = {
  {
    name = 'map',
    usage = ':Fog [map]',
    brief = 'Toggle the minimap',
    detail = {
      'Every place left to explore, as a tree. Inside it:',
      '',
      '  <CR>        go there',
      '  o, <Tab>    fold or unfold',
      '  a           acknowledge what was seen below this node',
      '  A           acknowledge everything below this node',
      '  r           sync',
      '  q, <Esc>    close',
    },
    run = function()
      fog().minimap()
    end,
  },
  {
    name = 'next',
    usage = ':Fog next',
    brief = 'Go to the next place to explore',
    detail = {
      'Walks across files. Undiscovered places come first; once there are none',
      'left it walks the discovered ones.',
    },
    run = function()
      fog().next()
    end,
  },
  {
    name = 'prev',
    usage = ':Fog prev',
    brief = 'Go to the previous place to explore',
    detail = { 'Like :Fog next, in the other direction.' },
    run = function()
      fog().prev()
    end,
  },
  {
    name = 'status',
    usage = ':[range]Fog status',
    brief = 'Explain the line under the cursor, or the selection',
    detail = {
      'Whether it is undiscovered, discovered or known, who wrote it and in which',
      'commit, the block it belongs to, how much is left, and what to do next.',
      'A selection gets a summary and one line per place in it.',
      '',
      'Run it again to move into the window, q closes it.',
    },
    run = function(_, opts)
      fog().status({ range = opts.range > 0 and { opts.line1, opts.line2 } or nil })
    end,
  },
  {
    name = 'ack',
    usage = ':[range]Fog[!] ack [hunk|file|all]',
    brief = 'Acknowledge lines, which makes them known',
    detail = {
      '  hunk    the block under the cursor (default)',
      '  file    what you have seen in this file',
      '  all     what you have seen in the project',
      '',
      'With a range or a selection, exactly those lines.',
      'With ! file and all include lines that were never on screen.',
    },
    complete = { 'hunk', 'file', 'all' },
    run = function(args, opts)
      fog().ack(args[1], { unseen = opts.bang, range = opts.range > 0 and { opts.line1, opts.line2 } or nil })
    end,
  },
  {
    name = 'write',
    usage = ':Fog write [on|off]',
    brief = 'Announce that what you write from now on is new to discover',
    detail = {
      'For when whoever is typing is not whoever will need to know the code:',
      '',
      '  :Fog write on     I start now',
      '  ...               edit and save as usual',
      '  :Fog write off    I am done',
      '',
      'What was written in between becomes undiscovered once saved. What you',
      'typed before or after does not. Nothing is discovered by being on screen',
      'while this is on. Toggles without an argument, and ends with Neovim.',
      '',
      'Writers outside Neovim do the same with `fog write on` and',
      '`fog write off` from bin/fog. That never marks your own saves.',
    },
    complete = { 'on', 'off' },
    run = function(args)
      local on = nil
      if args[1] then
        on = args[1] == 'on'
      end
      fog().write(on)
    end,
  },
  {
    name = 'cover',
    usage = ':Fog[!] cover <all|rev>',
    brief = 'Start over: put the fog back, after asking',
    detail = {
      '  :Fog cover all        every line is undiscovered again',
      '  :Fog cover HEAD~20    what the last twenty commits changed is',
      '                        undiscovered, everything else becomes known',
      '',
      'Throws away what you have discovered and acknowledged in the project, and',
      'that cannot be undone. Asks first, unless given a !.',
      '',
      'Not needed for a repository you open for the first time: all of it is',
      'undiscovered already.',
    },
    run = function(args, opts)
      if not args[1] then
        return M.help('cover')
      end
      fog().cover(args[1], { force = opts.bang })
    end,
  },
  {
    name = 'sync',
    usage = ':Fog sync',
    brief = 'Look for changes now, and say what was found',
    detail = {
      'Tells how many files changed since the last look, in how many separate',
      'ranges, and how much is undiscovered in total.',
      '',
      'Rarely needed: it also happens on focus, on reading and writing files, and',
      'when idle. So changes may have been found before you asked.',
    },
    run = function()
      fog().survey()
    end,
  },
  {
    name = 'enable',
    usage = ':Fog enable',
    brief = 'Switch the fog on',
    detail = { 'What was written while it was off is undiscovered.' },
    run = function()
      fog().enable()
    end,
  },
  {
    name = 'disable',
    usage = ':Fog disable',
    brief = 'Switch the fog off',
    detail = { 'Nothing is drawn or followed. What you know so far is kept.' },
    run = function()
      fog().disable()
    end,
  },
  {
    name = 'toggle',
    usage = ':Fog toggle',
    brief = 'Switch the fog on or off',
    detail = { 'See :Fog help enable and :Fog help disable.' },
    run = function()
      fog().toggle()
    end,
  },
  {
    name = 'help',
    usage = ':Fog help [command]',
    brief = 'Show this overview, or explain one command',
    detail = { 'The full manual is in :help fog-of-war.' },
    run = function(args)
      M.help(args[1])
    end,
  },
}

---@type table<string, FogCommand>
M.by_name = {}
for _, command in ipairs(M.list) do
  M.by_name[command.name] = command
end
M.by_name.help.complete = vim.tbl_map(function(command)
  return command.name
end, M.list)

---@param name? string nil shows the overview
function M.help(name)
  local lines, command = {}, M.by_name[name]
  if command then
    lines = { { { command.usage, 'Function' } }, { { command.brief .. '.' } }, { { '' } } }
    for _, line in ipairs(command.detail) do
      lines[#lines + 1] = { { line } }
    end
  else
    local width = 0
    for _, entry in ipairs(M.list) do
      width = math.max(width, #entry.usage)
    end
    for _, entry in ipairs(M.list) do
      lines[#lines + 1] = { { entry.usage, 'Function' }, { (' '):rep(width - #entry.usage + 2) .. entry.brief } }
    end
    vim.list_extend(lines, { { { '' } }, { { ':Fog help <command> tells more about one of them.', 'Comment' } } })
  end
  require('fog-of-war.popup').page('help' .. (command and '/' .. name or ''), lines)
end

---@param opts table what nvim_create_user_command passes on
function M.run(opts)
  local args = vim.list_slice(opts.fargs, 2)
  local command = M.by_name[opts.fargs[1] or 'map']
  local allowed = command and command.complete
  if not command or (allowed and args[1] and not vim.tbl_contains(allowed, args[1])) then
    return vim.notify(('fog-of-war: unknown command: %s, see :Fog help'):format(opts.args), vim.log.levels.ERROR)
  end
  command.run(args, opts)
end

---@param lead string
---@param line string
---@return string[]
function M.complete(lead, line)
  local words = vim.split(line:gsub('^.*Fog!?%s+', ''), '%s+')
  local pool = M.by_name.help.complete
  if #words > 1 then
    pool = #words == 2 and (M.by_name[words[1]] or {}).complete or {}
  end
  pool = vim.tbl_filter(function(candidate)
    return vim.startswith(candidate, lead)
  end, pool)
  table.sort(pool)
  return pool
end

return M
