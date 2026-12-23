# tmux-command-palette

A searchable command palette for tmux and psmux. Press `Prefix + Ctrl-p`, type in some portion
of the command and hit Enter.

```
┌─ command palette ──────────────────────────────────────────────────────┐
│ > win                                                           55/127 │
│────────────────────────────────────────────────────────────────────────│
│ new-window          Create a new window                          C-b c │
│ new-window -c       Create a new window in the current directory       │
│ rename-window       Rename the current window                    C-b , │
│ kill-window         Kill the current window                      C-b & │
│ ...                                                                    │
│────────────────────────────────────────────────────────────────────────│
│ new-window -c "#{pane_current_path}"                                   │
└────────────────────────────────────────────────────────────────────────┘
```

Every row shows the key that it's bound to, so the palette doubles as a cheat
sheet. The bottom line shows the full command that will get run.

Needs tmux 3.2+ (3.3+ for the popup title), bash, and awk. Nothing else, deliberately
trying to introduce as few dependencies as possible. Plugin's only been tested on a
couple machines thus far, so caveat emptor.

## Install

### tmux

If you're using the [tmux plugin manager](https://github.com/tmux-plugins/tpm):

```tmux
set -g @plugin 'JMaynor/tmux-command-palette'
```

Then `Prefix + I`.

Or if not, manually clone this repo wherever and add the line `run-shell /path/to/tmux-command-palette/tmux-command-palette.tmux` to your `.tmux.conf`.

You may need to restart the tmux server once before the command palette will start loading, I've had an instance where the keybinding wouldn't seem to register until after restarting.

### psmux

The same repo works with [psmux](https://github.com/psmux/psmux). TPM only
runs `*.tmux` files and PPM only runs `tmux-command-palette.ps1`, so each side
ignores the other's files. Put the same line in `~/.psmux.conf`:

```tmux
set -g @plugin 'JMaynor/tmux-command-palette'
```

Then `Prefix + I`. Needs PowerShell 7, which psmux already requires.

Manual: `run-shell 'pwsh -NoProfile -File "C:/path/to/tmux-command-palette/tmux-command-palette.ps1"'`
(forward slashes, psmux strips backslashes).

The psmux version also has its own pickers for `choose-tree`,
`choose-session` and `choose-buffer`, which a script can't open in psmux.
It asks for input inside the palette and lists recently used commands first.
It reads two more options:

```tmux
set -g @command-palette-show-bindings 'on'  # list custom/plugin bindings
set -g @command-palette-history 'on'        # recent commands first, kept in ~/.psmux/command-palette-history
```

To add commands, edit `scripts/catalog.ps1`. Tests:
`pwsh -NoProfile -File tests/test_command_palette.ps1`.

## Usage

| Key | Action |
|-----|--------|
| type | Filter. Every word must appear in the name or description, in any order (`split cur`) |
| `Enter` | Run the highlighted command |
| `Up` / `Down`, `C-p` / `C-n` | Move |
| `PageUp` / `PageDown`, `Home` / `End` | Move faster |
| `C-u` / `C-w` | Clear the query / delete a word |
| `Esc` | Clear the query, or close if it's empty |

Name-matches will rank above description-only matches.

About 100 commands from `scripts/catalog{.txt/.ps1}` should be listed, plus every
other key binding in your prefix and root tables (your own and other
plugins'), described by their `bind-key -N` note when they have one.

Commands run as if you'd pressed their key. The popup closes first, then
the command runs in the key binding's context. So commands that need input
use tmux's own `command-prompt`, `kill-*` asks with `confirm-before`, and
`choose-tree`, `customize-mode` and similar open normally.

## Options

Set these before TPM runs.

```tmux
set -g @command-palette-key 'C-p'        # prefix-table key, '' for none
set -g @command-palette-root-key 'M-p'   # key without the prefix (default: none)
set -g @command-palette-width '80%'
set -g @command-palette-height '60%'
```

## Styling

The palette follows your tmux theme. The highlighted row uses `menu-selected-style`
(tmux 3.4+) or `mode-style`. The border, title and background are tmux's own
popup, so `popup-style`, `popup-border-style` and `popup-border-lines` apply.

## Adding commands

Edit `scripts/catalog.txt`, one `name | description | command` per line. Or
just bind a key with a note (`bind-key -N "Do the thing" ...`) and it shows
up on its own.

## Tests

```sh
tests/test.sh
```

Starts private tmux servers, so it's safe to run inside your own session.
