---Every `:Fog` subcommand, together with the help it shows about itself.
local M = {}

local function fog()
  return require('fog')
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
    usage = ':Fog [map [close|vertical|horizontal]]',
    brief = 'Toggle the minimap',
    detail = {
      'Every place left to explore, as a tree. Files nobody ever opened are',
      'counted per directory and listed once you unfold it. Inside it:',
      '',
      '  <CR>        go there, the map staying open',
      '  o, <Tab>    fold or unfold',
      '  a           acknowledge what was seen below this node',
      '  A           acknowledge everything below this node',
      '  u           take the last acknowledgement back',
      '  U           undiscover what was discovered below this node',
      '  r           sync',
      '  <, >        the map as it was one step earlier or later',
      '  t           the timeline, see :Fog help timeline',
      '',
      'It opens as a split on the right, or along the bottom with horizontal',
      '(the default is the minimap.layout option). It stays open while you work.',
      'It closes with :q inside it, with :Fog map again, or with :Fog map close',
      'from anywhere.',
    },
    complete = { 'close', 'vertical', 'horizontal' },
    run = function(args)
      fog().minimap(args[1])
    end,
  },
  {
    name = 'next',
    usage = ':Fog next',
    brief = 'Go to the next place to explore',
    detail = {
      'Walks across files. Undiscovered places come first, then files nobody ever',
      'opened, then what was discovered but not acknowledged.',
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
      'Whether it is undiscovered, discovered or known, and when it was found,',
      'discovered and acknowledged. Who wrote it and in which commit, the block it',
      'belongs to, how much is left, and what to do next.',
      'A selection gets a summary and one line per place in it.',
      '',
      'While it is open, the change in question has a colour of its own, in the text',
      'and in the list of what its batch changed, step by step. The other changes',
      'have the colour of the batch, a check mark means acknowledged.',
      '',
      'Times are missing where there is nothing to tell: for what was on screen',
      'before this was installed, or taken as known by :Fog cover.',
      '',
      'Below that, what the plugin is doing, up to date for as long as the window is',
      'open: files opened out of all, the last look for changes, reading changed',
      'files, reading acknowledged files to follow them by line, looking up authors,',
      'and the longest Neovim ever had to wait for any of it.',
      'Where there is no file, only that and what is left.',
      '',
      'It follows the cursor: moving to another block, or changing the selection,',
      'shows that instead, and the window moves along. Entering insert mode, going',
      'to another window or buffer, or starting a : command closes it. Run it again',
      'without : (from a mapping) to move into the window, q closes it there.',
    },
    run = function(_, opts)
      fog().status({ range = opts.range > 0 and { opts.line1, opts.line2 } or nil })
    end,
  },
  {
    name = 'ack',
    usage = ':[range]Fog[!] ack [hunk|file|all|batch [number]...]',
    brief = 'Acknowledge lines, which makes them known',
    detail = {
      '  hunk    the block under the cursor (default)',
      '  file    what you have seen in this file',
      '  all     what you have seen in the project',
      '  batch   what you have seen of the batch under the cursor, wherever it is.',
      '          Or of those you name: :Fog ack batch 3, :Fog ack batch 1-4 7',
      '',
      'With a range or a selection, exactly those lines. With batch, the batches in it.',
      'With ! file, all and batch include lines that were never on screen, and files',
      'that were never opened.',
      '',
      'Every acknowledgement ends a batch, see :Fog help timeline.',
      ':Fog undo takes the last one back.',
    },
    complete = { 'hunk', 'file', 'all', 'batch' },
    run = function(args, opts)
      local batches
      for i = 2, #args do
        local from, to = args[i]:match('^(%d+)%-?(%d*)$')
        if args[1] ~= 'batch' or not from then
          return vim.notify('fog: not a batch: ' .. args[i] .. ', see :Fog help ack', vim.log.levels.ERROR)
        end
        batches = batches or {}
        for _, index in ipairs(fog().batches()) do
          batches[index] = index >= tonumber(from) and index <= (tonumber(to) or tonumber(from)) or batches[index]
        end
      end
      if batches and not next(batches) then
        return vim.notify('fog: nothing is left of that batch')
      end
      fog().ack(args[1], {
        unseen = opts.bang,
        range = opts.range > 0 and { opts.line1, opts.line2 } or nil,
        batches = batches,
      })
    end,
  },
  {
    name = 'undo',
    usage = ':Fog undo',
    brief = 'Take the last acknowledgement back',
    detail = {
      'Its lines are discovered or undiscovered again, as they were before it, and',
      'files that were never opened count as such again. Lines are found even if',
      'the file has changed since. Run it again for the acknowledgement before, up',
      'to fifty of them. The batch it ended is open again.',
      '',
      ':Fog cover throws away what there is to take back.',
    },
    run = function()
      fog().undo()
    end,
  },
  {
    name = 'undiscover',
    usage = ':[range]Fog undiscover [hunk|file|all]',
    brief = 'Take discoveries back, until the file is opened again',
    detail = {
      '  hunk    the block under the cursor (default)',
      '  file    what you have discovered in this file',
      '  all     what you have discovered in the project',
      '',
      'With a range or a selection, exactly those lines. They are undiscovered',
      'again, and stay so while the file is on screen. Once you open it the next',
      'time, looking at them discovers them as usual. Coming back to a file that',
      'was on no window counts as opening it, and so does :edit.',
      '',
      'Only for what is not acknowledged yet. For the rest there is :Fog undo.',
    },
    complete = { 'hunk', 'file', 'all' },
    run = function(args, opts)
      fog().undiscover(args[1], { range = opts.range > 0 and { opts.line1, opts.line2 } or nil })
    end,
  },
  {
    name = 'timeline',
    usage = ':Fog timeline [vertical|horizontal]',
    brief = 'Browse how the map looked at any moment',
    detail = {
      'History comes in batches. One batch is everything between two',
      'acknowledgements. Each time new code appears is a step of it, and the',
      'acknowledgement is its end. Opens the minimap on the list of them:',
      '',
      '  <CR>        show the map as it was at that step',
      '  <, >        one step earlier or later',
      '  [, ]        one batch earlier or later',
      '  a           acknowledge what was seen of the batch on this line of the list',
      '  A           acknowledge all of that batch',
      '  u           take the last acknowledgement back',
      '  b           show bursts of finds as one step, or each find apart',
      '  t           the map as it is now, and from there back to the list',
      '',
      ':Fog timeline again closes it, :Fog map switches to the map.',
      '',
      'A + marks the files a step brought something new to.',
      '',
      'Fog is at its brightest for the latest batch with something left, and darker',
      'the older the batch is. The list shows the same colours, and how many lines',
      'of each batch are left.',
    },
    complete = { 'vertical', 'horizontal' },
    run = function(args)
      fog().timeline(args[1])
    end,
  },
  {
    name = 'begin',
    usage = ':Fog begin',
    brief = 'Announce that what you save from now on is new to discover',
    detail = {
      'For when whoever is typing is not whoever will need to know the code:',
      '',
      '  :Fog begin       I start now',
      '  ...              edit and save as usual',
      '  :Fog commit      I am done, all of it is to be discovered',
      '  :Fog rollback    never mind, all of it is known after all',
      '',
      'Covers every save, so text that was typed but not saved when you began is',
      'included. Nothing is discovered by being on screen until it ends. Leaving',
      'Neovim commits.',
      '',
      'Writers outside Neovim do the same with `fog begin` and `fog commit` from',
      'bin/fog. That never marks your own saves.',
    },
    run = function()
      fog().begin()
    end,
  },
  {
    name = 'commit',
    usage = ':Fog commit',
    brief = 'End the announcement, keep what was written to be discovered',
    detail = {
      'What you save from now on is known again, and what is undiscovered is',
      'discovered by being on screen again. Text not saved yet still counts as',
      'written under the announcement. Has nothing to do with git commit.',
    },
    run = function()
      fog().commit()
    end,
  },
  {
    name = 'rollback',
    usage = ':Fog rollback',
    brief = 'Cancel the announcement, take what was written as known',
    detail = {
      'Only concerns the fog: the text stays as it is. What others changed in the',
      'meantime stays to be discovered.',
    },
    run = function()
      fog().rollback()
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
      'that cannot be undone. The timeline keeps it. Asks first, unless given a !.',
      'A revision needs git.',
      '',
      'Not needed for a project you open for the first time: all of it is',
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
      'ranges, and how much is undiscovered or was never opened.',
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
    name = 'reload',
    usage = ':Fog[!] reload',
    brief = 'Load the plugin again after an update, without a restart',
    detail = {
      'With ! in every Neovim of yours that is open, also those running a version',
      'from before this command. From a shell, `fog reload` does the same, which',
      'helps when the editor at hand is too broken to take a command.',
      '',
      'An announcement goes on, and unsaved text stays yours. When the new version',
      'does not load, the old one goes on.',
    },
    run = function(_, opts)
      fog().reload(opts.bang)
    end,
  },
  {
    name = 'help',
    usage = ':Fog help [command]',
    brief = 'Show this overview, or explain one command',
    detail = { 'The full manual is in :help fog.' },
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
  require('fog.popup').page('help' .. (command and '/' .. name or ''), lines)
end

---@param opts table what nvim_create_user_command passes on
function M.run(opts)
  local args = vim.list_slice(opts.fargs, 2)
  local command = M.by_name[opts.fargs[1] or 'map']
  local allowed = command and command.complete
  if not command or (allowed and args[1] and not vim.tbl_contains(allowed, args[1])) then
    return vim.notify(('fog: unknown command: %s, see :Fog help'):format(opts.args), vim.log.levels.ERROR)
  end
  command.run(args, opts)
end

---@param lead string
---@param line string
---@return string[]
function M.complete(lead, line)
  local words = vim.split(line:gsub('^.*Fog!?%s+', ''), '%s+')
  local pool = M.by_name.help.complete
  if #words > 2 and words[1] == 'ack' and words[2] == 'batch' then
    pool = vim.tbl_map(tostring, fog().batches())
  elseif #words > 1 then
    pool = #words == 2 and (M.by_name[words[1]] or {}).complete or {}
  end
  pool = vim.tbl_filter(function(candidate)
    return vim.startswith(candidate, lead)
  end, pool)
  table.sort(pool)
  return pool
end

return M
