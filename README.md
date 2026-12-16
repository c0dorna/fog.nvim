# fog-of-war.nvim

Code you have never looked at is covered in fog. Looking at it lifts the fog
and leaves a trace. Acknowledging it makes it part of the map.

A teammate's merge, a pull, a coding agent working in the next pane: they all
change files in places you would not think to open. Commit age can hint at
that, but it cannot tell what *you* have seen. This plugin keeps track of
exactly that, per line.

| State | Looks like | Ends when |
|---|---|---|
| Undiscovered | shifted background, `▓` in the sign column | it stays on screen for a moment |
| Discovered | `░` in the sign column | you acknowledge it |
| Known | nothing | somebody else changes it |

What you write and save in Neovim is known from the start. Everything else is
fog: a repository you open for the first time, and whatever happened while
Neovim was closed.

## Install

Neovim 0.10+, git 2.31+, and
[iris.nvim](https://github.com/paulo-granthon/iris.nvim), which does the colour
work. With [lazy.nvim](https://github.com/folke/lazy.nvim):

```lua
{
  'paulo-granthon/fog-of-war.nvim',
  dependencies = { { 'paulo-granthon/iris.nvim', branch = 'v2-fixes' } },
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
Install a hook that tells my Neovim plugin fog-of-war.nvim when you write files.

1. Find the plugin's `fog` script. Print its absolute path with:
   nvim --headless "+lua io.stdout:write(require('fog-of-war').cli())" +qa
   If that fails, look for fog-of-war.nvim/bin/fog under
   ~/.local/share/nvim/lazy. Stop and tell me if it is not there.

2. Add these hooks to my user level configuration. In Claude Code that is
   ~/.claude/settings.json. Keep every hook that is already there, append to
   the existing lists, and show me the diff before saving. Replace FOG with the
   absolute path from step 1.

   - PreToolUse, matcher "Write|Edit|NotebookEdit|Bash":
       FOG write on "$CLAUDE_PROJECT_DIR"
   - PostToolUse and PostToolUseFailure, same matcher:
       FOG write off "$CLAUDE_PROJECT_DIR"
   - Stop, no matcher:
       FOG write off "$CLAUDE_PROJECT_DIR"

   In another agent, use whatever runs before and after a tool that changes
   files. Without hooks of that kind, add a line to its instruction file asking
   it to run `FOG write on` before editing files and `FOG write off` after.

3. The script prints nothing, needs no running Neovim, and exits 0 outside a
   git repository, so it must never block a tool call.

4. Verify: run `FOG write on`, check that a file appeared in
   ~/.local/share/nvim/fog-of-war/writers, run `FOG write off`, check that it
   is gone. Then confirm the configuration file is still valid.
```

</details>

## Commands

| Command | Effect |
|---|---|
| `:Fog` | Toggle the minimap |
| `:Fog next` / `:Fog prev` | Go to the next place to explore, across files |
| `:Fog ack` | Acknowledge the block under the cursor, or the selected lines |
| `:Fog ack file` / `:Fog ack all` | Acknowledge what you have seen in the file or project |
| `:Fog! ack file` / `:Fog! ack all` | The same, unseen lines included |
| `:Fog status` | Explain the line under the cursor, or the selected lines: state, author, commit, what is left |
| `:Fog write on` ... `:Fog write off` | Announce that what you write in between is new to discover |
| `:Fog cover all` / `:Fog cover <rev>` | Start over: put the fog back over everything, or over what changed since `rev`. Asks first |
| `:Fog sync` | Look for changes now and report them in one line |
| `:Fog enable` / `disable` / `toggle` | Master switch |
| `:Fog help [command]` | Show every command, or explain one |

**A repository you already know** starts covered like any other.
`:Fog! ack all` takes all of it as known. `:Fog cover HEAD~20` then puts the fog
back over the last twenty commits only.

**`:Fog write on`** is for when whoever is typing is not whoever will need to
know the code, such as on somebody else's machine. Say it before you start and
`:Fog write off` when you are done: what you typed in between becomes
undiscovered, what came before or after does not. Outside Neovim the same
announcement is `fog write on` and `fog write off`, from `bin/fog`. That one
makes Neovim follow the files closely; it never marks your own saves.

### Minimap

Every place left to explore, as a tree, with the same signs and colours.

| Key | Effect |
|---|---|
| `<CR>` | Go there |
| `o`, `<Tab>` | Fold or unfold |
| `a` | Acknowledge what was seen below this node |
| `A` | Acknowledge everything below this node |
| `r` | Sync |
| `q`, `<Esc>` | Close |

## Configuration

These are the defaults.

```lua
require('fog-of-war').setup({
  enabled = true,
  delay = 1200,                            -- ms on screen before a line is discovered
  fade = { duration = 500, steps = 8 },    -- steps = 0 cuts instead of dissolving
  signs = { undiscovered = '▓', discovered = '░', priority = 20 },

  color = '#e0af68',                       -- you, and anything not committed yet
  me = {},                                 -- your emails besides git's user.email
  contributors = {
    enabled = true,                        -- false paints everybody with `color`
    colors = {},                           -- ['jane@example.com'] = '#ff0000'
  },

  background = nil,                        -- the colour to shift, detected when nil
  effects = function(color)                -- any iris recolor effects
    return { require('iris.fx').toward({ color = color, amount = 0.16 }) }
  end,

  minimap = { width = 48, border = 'rounded' },
  max_file_size = 1024 * 1024,             -- bytes; larger files are never fogged
  data = vim.fn.stdpath('data') .. '/fog-of-war',
})
```

**Contributors** come from `git blame`. A colour follows the email, so a person
looks the same in every repository. Uncommitted content has no author yet and
uses your own colour.

**The fog is made of iris effects.** `effects` receives the contributor's
colour and returns what to do to the background. A colder, darker fog:

```lua
effects = function(color)
  local fx = require('iris.fx')
  return { fx.toward({ color = color, amount = 0.25 }), fx.brightness(0.7) }
end
```

With a transparent colorscheme there is no background to shift, so the terminal
is asked for its own. Set `background` if yours does not answer.

The fog's sign covers those of gitsigns and diagnostics until you acknowledge
the line. `signcolumn = 'yes:2'` makes room for both.

## How it works

Each worktree gets a private git index and object directory under `data`. A sync
snapshots the worktree into it and compares that with the previous snapshot.
Whatever differs is new, unless a save made in this editor explains it. Nothing
is ever written to your repository, and gitignored files are left out.

The last few versions of each changed file are remembered with their marks, so
switching branches and back restores the fog as it was, and a line acknowledged
on one branch is not new again when it arrives through a merge. A worktree
opened for the first time starts from what you know in its sibling.

Syncs run when Neovim starts, gains focus, reads or writes a file, leaves a
terminal, or hears from `fog`, and take under 100 ms in the background on a
repository with ten thousand files.

## Limits

- Only files in a git worktree.
- Deleted lines leave nothing to mark.
- Files in an encoding other than UTF-8 may show less fog than they should.

## Development

`make` checks formatting, lints and runs the tests. They need iris.nvim next to
this checkout, installed through lazy.nvim, or at `IRIS_PATH`.
