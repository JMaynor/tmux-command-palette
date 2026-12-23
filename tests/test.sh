#!/usr/bin/env bash
# Loads the plugin into a private tmux server, checks what the palette lists,
# then drives a real client (attached inside a second private server) through
# the popup. Never touches your own sessions.
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
IN=cpt-in-$$ OUT=cpt-out-$$
inner() { tmux -L "$IN" "$@"; }
outer() { tmux -L "$OUT" "$@"; }
trap 'inner kill-server 2>/dev/null; outer kill-server 2>/dev/null' EXIT
fails=0
check() { # check DESCRIPTION COMMAND...
	if "${@:2}"; then echo "ok   $1"; else echo "FAIL $1"; fails=$((fails + 1)); fi
}
list() { TMUX="$(inner display -p '#{socket_path}'),0,0" "$ROOT/scripts/palette.sh" --list "$@"; }

unset TMUX
inner -f /dev/null new -d -s main -x 120 -y 40
inner bind-key -N "My custom note" X display-message custom-binding
inner run-shell "'$ROOT/tmux-command-palette.tmux'"

check "palette bound to prefix C-p" grep -q 'display-popup' <<<"$(inner list-keys -T prefix C-p)"
check "'window' finds window commands" grep -q '^rename-window | Rename the current window' <<<"$(list window)"
check "'window' skips unrelated commands" bash -c '! grep -q "^clock-mode" <<<"$1"' _ "$(list window)"
check "words match in any order" grep -q '^split-window -h -c ' <<<"$(list current split)"
check "name matches rank first" grep -q '^kill-window ' <<<"$(list kill window | head -1)"
check "key hints from list-keys" grep -q '^new-window | .* | C-b c$' <<<"$(list new-window)"
check "uncatalogued bindings listed" grep -q '^display-message custom-binding | .*C-b X$' <<<"$(list custom)"
check "binding notes used as descriptions" grep -q "^display-message custom-binding | My custom note | C-b X$" <<<"$(list custom)"
check "palette lists itself? no" bash -c '! grep -q "command-palette-cmd" <<<"$1"' _ "$(list)"

# End to end: a client attached to the inner server, inside an outer pane.
outer -f /dev/null new -d -x 120 -y 40 "tmux -L $IN attach -t main"
sleep 1
outer send-keys C-b C-p
sleep 1
check "popup draws the palette" grep -q 'new-session' <<<"$(outer capture-pane -p)"
outer send-keys -l new-window
sleep 0.5
outer send-keys Enter
sleep 1
check "Enter runs the command" test "$(inner display -p -t main '#{session_windows}')" = 2

outer send-keys C-b C-p
sleep 1
outer send-keys -l rename-window
sleep 0.5
outer send-keys Enter
sleep 1
outer send-keys C-u
outer send-keys -l renamed
outer send-keys Enter
sleep 0.5
check "prompts run in the client's context" test "$(inner display -p -t main '#{window_name}')" = renamed

outer send-keys C-b C-p
sleep 1
outer send-keys Escape
sleep 1
check "Esc closes the popup" bash -c '! grep -q "new-session" <<<"$1"' _ "$(outer capture-pane -p)"

((fails == 0)) && echo "all passed" || { echo "$fails failed"; exit 1; }
