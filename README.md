# <img src="assets/fog.png" height="120" align="center" alt=""> Fog-Of-War

Code you have never looked at is covered in fog. Looking at it lifts the fog
and leaves a trace. Acknowledging it makes it part of the map.

A teammate's merge, a pull, a coding agent working in the next pane: they all
change files in places you would not think to open. Commit age can hint at
that, but it cannot tell what *you* have seen. This plugin keeps track of
exactly that, per line.

![A teammate's change and an agent's newer one under fog of their own colours, cleared by looking, explained by :Fog status as the cursor moves, then the map and the timeline beside the code, where a batch is acknowledged](assets/demo.gif)

| State | Looks like | Ends when |
|---|---|---|
| Undiscovered | shifted background, `▓` in the sign column | it stays on screen for a moment |
| Discovered | `░` in the sign column | you acknowledge it |
| Known | nothing | somebody else changes it |

What you write and save in Neovim is known from the start. Everything else is
fog: a project you open for the first time, and whatever happened while Neovim
was closed. Files git ignores count like any other, and so do folders without
git.

## Install

Neovim 0.10+. Git is optional and adds authors and commits.
[iris.nvim](https://github.com/c0dorna/iris.nvim) is optional too: with
it the fog is mist that drifts, and burns away from the cursor outwards when you
discover lines, without it a plain tint. With [lazy.nvim](https://github.com/folke/lazy.nvim):

```lua
{
  'c0dorna/fog.nvim',
  dependencies = { 'c0dorna/iris.nvim' }, -- optional
  lazy = false, -- it has to see your saves to know they are yours
  opts = {},
  keys = {
    { ';f', '<cmd>Fog<cr>', desc = 'Fog: minimap' },
    { ';n', '<cmd>Fog next<cr>', desc = 'Fog: next place to explore' },
    { ';p', '<cmd>Fog prev<cr>', desc = 'Fog: previous place to explore' },
    { ';a', '<cmd>Fog ack<cr>', desc = 'Fog: acknowledge this block' },
    { ';a', ':Fog ack<cr>', mode = 'x', desc = 'Fog: acknowledge the selection' },
  },
}
```

No mappings are set for you.

### Connect your coding agent

Optional. Agent edits are found either way; with a hook they show up the moment
they land instead of the next time Neovim looks.

<details>
<summary><b>Prompt to paste into Claude Code, or any agent with hooks</b></summary>

```text
Install a hook that tells my Neovim plugin fog.nvim when you write files.

1. Find the plugin's `fog` script. Print its absolute path with:
   nvim --headless "+lua io.stdout:write(require('fog').cli())" +qa
   If that fails, look for fog.nvim/bin/fog under
   ~/.local/share/nvim/lazy. Stop and tell me if it is not there.

2. Add these hooks to my user level configuration. In Claude Code that is
   ~/.claude/settings.json. Keep every hook that is already there, append to
   the existing lists, and show me the diff before saving. Replace FOG with the
   absolute path from step 1.

   - PreToolUse, matcher "Write|Edit|NotebookEdit|Bash":
       FOG begin "$CLAUDE_PROJECT_DIR"
   - PostToolUse and PostToolUseFailure, same matcher:
       FOG commit "$CLAUDE_PROJECT_DIR"
   - Stop, no matcher:
       FOG commit "$CLAUDE_PROJECT_DIR"

   In another agent, use whatever runs before and after a tool that changes
   files. Without hooks of that kind, add a line to its instruction file asking
   it to run `FOG begin` before editing files and `FOG commit` after.

3. The script prints nothing and needs no running Neovim, so it must never
   block a tool call.

4. Verify: run `FOG begin`, check that a file appeared in
   ~/.local/share/nvim/fog/writers, run `FOG commit`, check that it
   is gone. Then confirm the configuration file is still valid.
```

</details>

## Commands

Every command is `:Fog` and a subcommand. `:Fog help [command]` explains any of
them from inside Neovim.

### map

```vim
:Fog                   " open the map, or close it when it is open
:Fog map               " the same
:Fog map close         " close it, from anywhere
:Fog map vertical      " open it as a split on the right (the default, see minimap.layout)
:Fog map horizontal    " open it as a split along the bottom
```

```text
Keys inside it, also listed along its bottom:
<CR>         go to the place under the cursor, the map staying open
o, <Tab>     fold or unfold
a            acknowledge what was discovered below this line
A            acknowledge everything below this line, undiscovered included
u            take the last acknowledgement back
U            undiscover what was discovered below this line
r            sync
<, >         the map one step of the timeline earlier or later
[, ]         the map one batch earlier or later
t            the timeline, and back
```

![The map opening as a split on the right, listing a file and its places with counts and authors, and closing with :Fog map](assets/commands/map.gif)

The map is every place left to explore, as a tree: directories, files and the
blocks in them, with the signs and colours they have in the text, who wrote each
block and the first words of it. What each directory and file holds is counted
on the right, and files nobody ever opened are counted per directory and listed
once you unfold it. It is a split, so the keys that move between windows reach
it, and it stays open while you work until you close it on purpose: `:q` in it,
`:Fog map` again, or `:Fog map close`. Icons come from mini.icons or
nvim-web-devicons when either is installed, else from a Nerd Font.

#### Going to a place

![Moving down the map to a place and pressing Enter: the file opens at that block beside the map, then a file is folded and unfolded](assets/commands/map-jump.gif)

`<CR>` on a place opens its file at that block in the window you came from, and
the map stays open beside it. On a file it goes to its first place. `o` or
`<Tab>` folds and unfolds; directories with nothing new inside start folded.

#### Acknowledging from the map

![A on a file acknowledges all of it and it leaves the map, u brings it back, U puts the fog back over what was discovered](assets/commands/map-ack.gif)

`a` acknowledges what was discovered below the line under the cursor, and `A`
everything there, undiscovered included. `u` takes the last acknowledgement
back, and `U` puts the fog back over what was discovered there.

#### The map as it was

![Pressing < steps the map back through the timeline, the title naming the batch and step, then > steps forward and [ ] jump by batch](assets/commands/map-past.gif)

`<` and `>` show the map as it was one step of the timeline earlier or later,
and `[` and `]` one batch. The title says which batch and step is on display,
and a `+` marks what that step brought. Past the last step is the present.

### timeline

```vim
:Fog timeline              " open the map on its history, or close it when it is open
:Fog timeline horizontal   " the same, along the bottom (vertical: on the right)
```

```text
Keys inside it, also listed along its bottom:
<CR>         show the map as it was at that step
a            acknowledge what was discovered of the batch under the cursor
A            acknowledge all of that batch
u            take the last acknowledgement back
b            show bursts of finds as one step, or each find apart
t            the map as it is now, and from there back to the list
```

![The timeline listing three batches with their steps and acknowledgements, latest first, then closing](assets/commands/timeline.gif)

History comes in batches. A batch is everything between two acknowledgements:
each time new code appears is a step of it, and the acknowledgement is its end.
The timeline lists them, latest first, with how much of each is left. Colours
tell batches apart wherever the fog is drawn: the hue is whoever wrote the code,
the brightness its age. The latest batch with something left is the brightest,
and older ones fade toward the background.

#### Showing a step

![Enter on a step shows the map as it was then, < goes one step further back, t returns to the present map and t again to the list](assets/commands/timeline-show.gif)

`<CR>` on a step shows the map as it was right after it; from there `<`, `>`,
`[` and `]` move through history as in the map. `t` goes to the map as it is
now, and from there back to the list.

#### Acknowledging a batch

![A on a batch acknowledges all of it, the fog leaving its lines, then u takes it back](assets/commands/timeline-ack.gif)

Once you are familiar with an older batch, `a` on it acknowledges what was
discovered of it, `A` all of it, and `u` takes that back. `:Fog ack batch`
does the same by number.

#### Bursts

![Three finds a few seconds apart shown as one step, then b shows them as three steps and b again as one](assets/commands/timeline-bursts.gif)

Finds within `timeline.burst` seconds of the previous one, 10 by default, are
one step, as when a build writes a directory full of files. The step counts
everything in its burst, and the map at that step points out all of it. `b`
shows the finds apart, and `b` again as one.

### status

```vim
:Fog status            " explain the line under the cursor
:[range]Fog status     " explain those lines, place by place; in visual mode, the selection
```

![:Fog status on a discovered block: its state, when it was found and seen, who wrote it in which commit, what is left, what to do next and the rest of its batch](assets/commands/status.gif)

A window by the cursor that explains a line: its state, when it was found,
discovered and acknowledged, who wrote it and in which commit, the block it
belongs to, how much is left in the file and the project, and what to do next.
Below that, everything its batch changed, step by step, with the change in
question in a colour of its own, in the list and in the text. Then what the
plugin is doing in the background, and in the bottom right corner how long the
window took to put together. All of it stays up to date while it is open.

#### It follows the cursor

![Moving the cursor down: the window moves along, and once the cursor leaves the block it explains the next one](assets/commands/status-follow.gif)

The window moves along with the cursor. Inside the same block it stays as it
is; on another block it explains that one instead, and its title says which
lines it is about. In a window not much wider than it, it sits in the middle.

#### A selection

![Selecting ten lines and running :Fog status: one line per place in them, with its author, commit, date and batch](assets/commands/status-selection.gif)

With a range or a selection it explains those lines place by place: one line
each, with its state, author, commit, date and batch.

#### Moving into it

![Ctrl-w j moves into the window below the cursor, j scrolls it, Ctrl-w k goes back, and :Fog status again moves in too](assets/commands/status-enter.gif)

Running it again on the same block moves into it, from a mapping or the command
line. The keys that move between windows reach it too when it lies in their
direction: `<C-w>h`, `j`, `k`, `l` and any mapping of yours that does only that.
Inside it, the opposite key goes back. While you are in it, the cursor moves
there and not in the text.

#### Closing it

![q closes it, then insert mode closes it, then typing a command other than :Fog status closes it](assets/commands/status-close.gif)

`q` closes it, from inside it or from the window it is about; whatever `q` was
in that buffer comes back. Insert mode, another window or buffer, or a `:`
command other than `:Fog status` closes it too. From inside it, a command is
about it, so `:q` closes only it.

#### The close button

![The mouse moves over the [q] in the top right corner, which lights up, and a click closes the window](assets/commands/status-button.gif)

The `[q]` in its top right corner closes it with a click, or with `<CR>` on it.
With iris.nvim it glows under the mouse, which needs `mousemoveevent`: fog turns
it on only while the window is open, and `status.hover = false` leaves it alone.

#### Burning away

![With status.close set to burn, q makes the window catch fire from the bottom, turn to smoke and fade, showing the code beneath](assets/commands/status-burn.gif)

With iris.nvim and `status = { close = 'burn' }`, the window burns away as it
closes. It is off by default. `status.close` also takes a wiring of iris nodes,
run over the window's cells with its age from 0 to 1 as the time, or a function
of the window and a callback for when it is over. `status.duration` is how long
it takes.

### next, prev

```vim
:Fog next              " go to the next place to explore, across files
:Fog prev              " go to the previous one
```

![:Fog next three times goes from the open file to the next place in another file and on, then :Fog prev goes back one](assets/commands/next-prev.gif)

Goes to the closest place to explore after or before the cursor, opening another
file when this one has none left that way. Undiscovered places come first, then
files nobody ever opened, then places discovered but not acknowledged.

### ack

```vim
:Fog ack               " acknowledge the block under the cursor
:[range]Fog ack        " acknowledge those lines; in visual mode, the selection
:Fog ack file          " acknowledge what was discovered in this file
:Fog ack all           " acknowledge what was discovered in the project
:Fog ack batch         " acknowledge what was discovered of the batch under the cursor
:Fog ack batch 1-4 7   " acknowledge what was discovered of batches 1 to 4 and 7
:Fog! ack file         " with !, undiscovered lines too, in every scope but the block,
:Fog! ack all          "   and files nobody ever opened
```

![:Fog ack on a block: its sign goes away and the line is known](assets/commands/ack.gif)

Acknowledging is saying you know the code now: the sign goes away and the lines
are known until somebody changes them. Without `!` only what you have seen is
acknowledged, so nothing becomes known without having been on your screen.

#### A range

![Selecting three lines of a block and running :Fog ack acknowledges just those lines](assets/commands/ack-range.gif)

With a range or a selection, exactly those lines and nothing else.

#### A file, or everything

![:Fog ack file acknowledges what was seen in the file, :Fog! ack file the rest of it, :Fog undo brings it back, and :Fog! ack all takes the whole project as known](assets/commands/ack-scopes.gif)

`file` and `all` acknowledge what was discovered in the file or the project, and
with `!` everything there. A project you already know starts covered like any
other: `:Fog! ack all` takes all of it as known.

#### A batch

![:Fog! ack batch on a block acknowledges all of its batch, :Fog undo brings it back, and :Fog! ack batch 3 does the same by number](assets/commands/ack-batch.gif)

`batch` acknowledges the batch under the cursor, or the batches you name, in the
colours the status window and the timeline show them in.

### undo

```vim
:Fog undo              " take the last acknowledgement back; again for the one before it
```

![:Fog! ack all clears every sign, then :Fog undo brings the fog back exactly as it was](assets/commands/undo.gif)

The lines are again what they were before the acknowledgement, even if the file
has changed since. Repeat it for the ones before, up to fifty. Not possible past
a `cover`.

### undiscover

```vim
:Fog undiscover            " put the fog back over what was discovered in the block under the cursor
:[range]Fog undiscover     " over those lines; in visual mode, the selection
:Fog undiscover file       " over what was discovered in this file
:Fog undiscover all        " over what was discovered in the project
```

![:Fog undiscover on a discovered block: the fog comes back over it and stays while it is on screen](assets/commands/undiscover.gif)

Takes discoveries back. The fog stays while you look at it: only the next time
you open the file does looking count again.

### cover

```vim
:Fog cover all         " put the fog back over everything; asks first
:Fog cover HEAD~20     " over what changed since that revision, and take the rest as known
:Fog! cover all        " with !, without asking
```

![:Fog cover all asks first, and after y every line of the file is undiscovered again](assets/commands/cover.gif)

Starts over. `all` makes every line undiscovered again; a revision does so for
what changed since then and takes everything else as known, so `:Fog cover
HEAD~20` covers the last twenty commits only. It throws away what was discovered
and acknowledged, so it asks first. A revision needs git.

### begin, commit, rollback

```vim
:Fog begin             " announce that what you save from now on is new to discover
:Fog commit            " end it: what was saved under it is to be discovered
:Fog rollback          " cancel it: what was saved under it is known
```

![After :Fog begin a line is typed and saved, and :Fog commit covers it in fog](assets/commands/begin-commit.gif)

For when whoever is typing is not whoever will need to know the code, such as
on somebody else's machine. Every save until `:Fog commit` is to be discovered,
text typed before but not saved yet included, and nothing is discovered by
being on your screen meanwhile. Leaving Neovim commits. Outside Neovim the same
announcement is `fog begin` and `fog commit`, from `bin/fog`; that one makes
Neovim follow the files closely and never marks your own saves.

#### Rollback

![After :Fog begin a line is typed and saved, and :Fog rollback leaves it known](assets/commands/rollback.gif)

`:Fog rollback` changes your mind: what was saved under the announcement is
known, and the text stays.

### sync

```vim
:Fog sync              " look for changes now, and report them in one line
```

![A file changes outside Neovim, and :Fog sync reports it and covers the new lines in fog](assets/commands/sync.gif)

Fog looks for changes on its own when Neovim starts, gains focus, reads or
writes a file, or hears from `bin/fog`. `:Fog sync` looks now, and says how many
files changed since the last look, in how many ranges, and how much is
undiscovered or was never opened.

### enable, disable, toggle

```vim
:Fog enable            " show the fog, and keep track of what you see
:Fog disable           " hide it and stop
:Fog toggle            " one or the other
```

![:Fog toggle hides every sign and tint, and :Fog toggle again brings them back](assets/commands/toggle.gif)

The master switch. What is written while it is off is undiscovered once it is
on again.

### help

```vim
:Fog help              " every command, in a split that q closes
:Fog help ack          " one of them, explained
```

![:Fog help opens the list of commands in a split, and :Fog help ack explains that one](assets/commands/help.gif)

Every command with a line about it, or one command with everything it accepts.

## Configuration

These are the defaults.

```lua
require('fog').setup({
  enabled = true,
  delay = 1200,                            -- ms on screen before a line is discovered
  animation = { fps = 12, fade = 1000 },   -- only with iris.nvim, fps = 0 holds it still
  signs = { undiscovered = '▓', discovered = '░', priority = 20 },

  color = '#e0af68',                       -- you, and anything not committed yet
  selected = '#4fd6ff',                    -- what the status window is about
  me = {},                                 -- your emails besides git's user.email
  contributors = {
    enabled = true,                        -- false paints everybody with `color`
    colors = {},                           -- ['jane@example.com'] = '#ff0000'
  },

  background = nil,                        -- the colour to shift, detected when nil
  effects = nil,                           -- false: plain tint, or a function, see below

  minimap = {
    layout = 'vertical',                   -- a split on the right, or 'horizontal' along the bottom
    width = 48,                            -- of the vertical split
    height = 16,                           -- of the horizontal one
    icons = true,                          -- mini.icons or nvim-web-devicons if installed, else a Nerd Font
  },
  timeline = { burst = 10 },               -- seconds: finds this close together are one step
  status = {
    border = 'rounded',
    hover = true,                          -- only with iris.nvim: light up [q] under the mouse
    close = false,                         -- only with iris.nvim: 'burn', an iris wiring or a function
    duration = 500,                        -- ms the close effect takes
  },
  max_file_size = 1024 * 1024,             -- bytes; larger files count as one place
  data = vim.fn.stdpath('data') .. '/fog',
})
```

**Contributors** come from `git blame`. A colour follows the email, so a person
looks the same in every repository. Uncommitted content has no author yet and
uses your own colour.

**With iris.nvim the fog can be made of anything iris can wire.** `effects`
receives the contributor's colour, faded for older batches, and how much of it
is left, 1 for the latest. It returns layers applied in order over the
background: wirings of iris nodes, or effects made with `iris.fx.custom`. Calm
water instead of mist:

```lua
effects = function(color, strength)
  local n, recipes = require('iris.node'), require('iris.recipes')
  return {
    n.blend({ over = recipes.oceanic({ speed = 0.05, intensity = 0.4 }), mode = 'screen', alpha = 0.4 * strength }),
    n.mix({ b = color, amount = 0.2 * strength }),
  }
end
```

With a transparent colorscheme there is no background to shift, so the terminal
is asked for its own. Set `background` if yours does not answer.

The fog's sign covers those of gitsigns and diagnostics until you acknowledge
the line. `signcolumn = 'yes:2'` makes room for both.

## How it works

A file nobody opened is undiscovered, and nothing needs to be stored to know
that. What is remembered is what you have seen: the state of each line next to a
short fingerprint of it, which is enough to find the line again after the file
changes. The text itself is never copied, so secrets stay where they are.

A sync lists the directory on background threads and compares it with the last
listing. Files that changed are read again, and whatever is new in them is fog,
unless a save made in this editor explains it. Your files and repository are
only ever read.

The last few versions of each file are remembered, so switching branches and
back restores the fog as it was, and a line acknowledged on one branch is not
new again when it arrives through a merge. A git worktree opened for the first
time starts from what you know in its sibling.

Syncs run when Neovim starts, gains focus, reads or writes a file, leaves a
terminal, or hears from `fog`. In very large directories full listings are
spaced out, while the files you have open are always up to date.

## Limits

- A repository inside another directory is a project of its own.
- A file outside any repository belongs to the working directory, or only to its
  own directory when that is home or above.
- Symbolic links, and what git keeps in `.git`, are left out.
- Deleted lines leave nothing to mark.
- After acknowledging a project without opening its files, the first 256 MB of
  them are read in the background. A change to a file beyond that makes all of
  it undiscovered, not only the lines that changed.

## Development

`make` checks formatting, lints and runs the tests. They need iris.nvim next to
this checkout, installed through lazy.nvim, or at `IRIS_PATH`.

## License

GPL-3.0, see [LICENSE](LICENSE).
