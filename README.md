# <img src="assets/fog.png" height="120" align="center" alt=""> Fog-Of-War

Code you have never looked at is covered in fog. Looking at it lifts the fog
and leaves a trace. Acknowledging it makes it part of the map.

A teammate's merge, a pull, a coding agent working in the next pane: they all
change files in places you would not think to open. Commit age can hint at
that, but it cannot tell what *you* have seen. This plugin keeps track of
exactly that, per line.

![A teammate's change and an agent's newer one under fog of their own colours, cleared by looking, explained by :Fog status and acknowledged batch by batch](assets/demo.gif)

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

| Command | Effect |
|---|---|
| `:Fog` | Toggle the minimap. It stays open until `:q` in it, `:Fog` again, or `:Fog map close` |
| `:Fog next` / `:Fog prev` | Go to the next place to explore, across files |
| `:Fog ack` | Acknowledge the block under the cursor, or the selected lines |
| `:Fog ack file` / `:Fog ack all` | Acknowledge what you have seen in the file or project |
| `:Fog! ack file` / `:Fog! ack all` | The same, unseen lines and unopened files included |
| `:Fog ack batch` / `:Fog ack batch 1-4 7` | Acknowledge what you have seen of the batch under the cursor, or of those you name |
| `:Fog undo` | Take the last acknowledgement back, again for the one before it |
| `:Fog undiscover` | Take the discovery of this block or the selected lines back. Add `file` or `all` for more |
| `:Fog status` | Explain the line under the cursor, or the selected lines: state, when it was found, discovered and acknowledged, author, commit, what is left. Also shows live what the plugin is doing. It follows the cursor to the next block, and closes on insert mode, another window or a `:` command |
| `:Fog timeline` | Browse how the map looked at any moment |
| `:Fog begin` ... `:Fog commit` | Announce that what you save in between is new to discover |
| `:Fog rollback` | Cancel the announcement: what you saved since `begin` is known |
| `:Fog cover all` / `:Fog cover <rev>` | Start over: put the fog back over everything, or over what changed since `rev`. Asks first |
| `:Fog sync` | Look for changes now and report them in one line |
| `:Fog enable` / `disable` / `toggle` | Master switch |
| `:Fog reload` / `:Fog! reload` | Load the plugin again after an update, here or in every open Neovim. From a shell, `bin/fog reload` reaches every open Neovim too, older versions included |
| `:Fog help [command]` | Show every command, or explain one |

**A project you already know** starts covered like any other. `:Fog! ack all`
takes all of it as known. `:Fog cover HEAD~20` then puts the fog back over the
last twenty commits only.

**`:Fog begin`** is for when whoever is typing is not whoever will need to know
the code, such as on somebody else's machine. Every save until `:Fog commit` is
to be discovered, text typed before but not saved yet included, and nothing is
discovered by being on your screen meanwhile. `:Fog rollback` changes your mind.
Outside Neovim the same announcement is `fog begin` and `fog commit`, from
`bin/fog`. That one makes Neovim follow the files closely; it never marks your
own saves.

**Changed your mind?** `:Fog undo` makes lines what they were before they were
acknowledged, even if the file has changed since. `:Fog undiscover` puts the fog
back over what you discovered, and it stays while you look at it: only the next
time you open the file does looking count again.

### Timeline

History comes in batches. A batch is everything between two acknowledgements:
each time new code appears is a step of it, and the acknowledgement is its end.
`:Fog timeline` lists them, and the minimap shows the map as it was at any step.

Colours tell batches apart wherever the fog is drawn. The hue is whoever wrote
the code. The brightness is the age: the latest batch with something left is the
brightest, and older ones fade toward the background. Once you are familiar with
the older ones, `:Fog ack batch 1-4` takes them out of the way, and so does `a`
on a batch in the timeline.

`:Fog status` lists everything the batch under the cursor changed, step by step.
The change you are looking at has a colour of its own, in the list and in the
text, next to the others in the colour of the batch.

### Minimap

Every place left to explore, as a tree, with the same signs and colours. Files
nobody ever opened are counted per directory and listed once unfolded.

| Key | Effect |
|---|---|
| `<CR>` | Go there, the map staying open |
| `o`, `<Tab>` | Fold or unfold |
| `a` | Acknowledge what was seen below this node, or of this batch in the timeline |
| `A` | Acknowledge everything below this node, or of this batch |
| `u` | Take the last acknowledgement back |
| `U` | Undiscover what was discovered below this node |
| `r` | Sync |
| `<`, `>` | The map one step earlier or later |
| `[`, `]` | The map one batch earlier or later |
| `t` | The timeline, and back |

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

  minimap = { width = 48, border = 'rounded' },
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
