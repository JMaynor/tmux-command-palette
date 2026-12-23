#!/usr/bin/env bash
# tmux-command-palette: binds a key that opens a searchable command palette.
#
#   set -g @command-palette-key 'C-p'        # prefix-table key ('' = none)
#   set -g @command-palette-root-key ''      # key without the prefix, e.g. 'M-p'
#   set -g @command-palette-width '80%'
#   set -g @command-palette-height '60%'

SCRIPT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/scripts/palette.sh"

# Print option $1, or $2 when it is unset. An option set to '' stays ''.
opt() {
	if [[ -n $(tmux show -gq "$1") ]]; then tmux show -gqv "$1"; else printf '%s' "$2"; fi
}

version=$(tmux -V | sed 's/[^0-9.]*\([0-9]*\)\.\([0-9]*\).*/\1\2/')
version=${version:-99} # "tmux master" and such
if ((version < 32)); then
	tmux display-message "tmux-command-palette needs tmux 3.2 or newer"
	exit 0
fi

popup=(display-popup -w "$(opt @command-palette-width 80%)" -h "$(opt @command-palette-height 60%)")
((version >= 33)) && popup+=(-T " command palette ")
# The popup only records the chosen command. It runs after the popup closes,
# in the key binding's own context, so prompts, menus and choosers work.
cmd=(set -g @command-palette-cmd "" '\;' "${popup[@]}" -E "'$SCRIPT'" '\;' run-shell -C "#{@command-palette-cmd}")

key=$(opt @command-palette-key C-p)
root_key=$(opt @command-palette-root-key '')
[[ -n $key ]] && tmux bind-key -N "Open the command palette" "$key" "${cmd[@]}"
[[ -n $root_key ]] && tmux bind-key -n -N "Open the command palette" "$root_key" "${cmd[@]}"
exit 0
