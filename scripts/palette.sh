#!/usr/bin/env bash
# tmux-command-palette: a filterable list of tmux commands, drawn in a
# display-popup. Picking one stores its command line in the
# @command-palette-cmd option and exits. The key binding then runs it with
# `run-shell -C`, after the popup has closed, so it behaves exactly like a
# key binding would.
#
#   palette.sh                    interactive (run by the key binding)
#   palette.sh --list [query]     print the matching entries and exit

CATALOG="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/catalog.txt"
SEP=$'\037'

# Print one row per entry: name, description, command, keys, then lowercase
# "name description" and lowercase name for filtering. Catalog entries come first, then every other prefix or root
# key binding, described by its note (`bind-key -N`) when it has one.
load_entries() {
	local prefix
	prefix=$(tmux show -gqv prefix)
	{
		tmux list-keys -N -T prefix | sed 's/^/N prefix /'
		tmux list-keys -N -T root | sed 's/^/N root /'
		tmux list-keys -T prefix
		tmux list-keys -T root
	} 2>/dev/null | awk -v catalog="$CATALOG" -v prefix="${prefix:-C-b}" '
		function trim(s) { gsub(/^[ \t]+|[ \t]+$/, "", s); return s }
		function row(name, desc, cmd) {
			print name SEP desc SEP cmd SEP keys[cmd] SEP tolower(name " " desc) SEP tolower(name)
		}
		BEGIN { SEP = "\037" }
		FILENAME == catalog {
			if ($0 ~ /^[ \t]*(#|$)/) next
			n = split($0, f, "|")
			name = trim(f[1]); cmd = (n > 2) ? trim(f[3]) : ""
			if (cmd == "") cmd = name
			row(name, trim(f[2]), cmd); seen[cmd] = 1
			next
		}
		$1 == "N" {
			note = $0; sub(/^N [^ ]+ [^ ]+ +/, "", note)
			notes[$2 SUBSEP $3] = note
			next
		}
		/^bind-key / {
			line = $0; sub(/^bind-key +(-r +)?-T +/, "", line)
			t = line; sub(/ .*/, "", t); sub(/^[^ ]+ +/, "", line)
			k = line; sub(/ .*/, "", k); sub(/^[^ ]+ +/, "", line)
			if (k ~ /^\\./) k = substr(k, 2)
			if (t == "root" && k ~ /^(Mouse|Wheel|Double|Triple|SecondClick)/) next
			if (line ~ /command-palette/) next
			label = (t == "prefix") ? prefix " " k : k
			if (line in keys) keys[line] = keys[line] ", " label
			else { keys[line] = label; order[++nb] = line }
			if (!(line in note_of) && ((t SUBSEP k) in notes)) note_of[line] = notes[t SUBSEP k]
		}
		END {
			for (i = 1; i <= nb; i++)
				if (!(order[i] in seen)) row(order[i], note_of[order[i]], order[i])
		}
	' - "$CATALOG"
}

# Fill MATCH with the indexes of entries containing every word of QUERY.
# Entries whose name holds every word rank above description-only matches.
filter() {
	local q words w i in_name rest=()
	q=$(printf '%s' "$QUERY" | tr '[:upper:]' '[:lower:]')
	read -ra words <<<"$q"
	MATCH=()
	for i in "${!NAME[@]}"; do
		in_name=1
		for w in "${words[@]}"; do
			[[ ${HAY[i]} == *"$w"* ]] || continue 2
			[[ ${LNAME[i]} == *"$w"* ]] || in_name=0
		done
		if ((in_name)); then MATCH+=("$i"); else rest+=("$i"); fi
	done
	MATCH+=("${rest[@]}")
	SEL=0 TOP=0
}

# Turn a tmux style such as "bg=yellow,fg=black,bold" into an ANSI escape.
sgr() {
	local part v n i out= names=(black red green yellow blue magenta cyan white)
	for part in ${1//,/ }; do
		case $part in
		fg=* | bg=*)
			v=${part#*=} n=3
			[[ $part == bg=* ]] && n=4
			case $v in
			default | terminal) out+="${n}9;" ;;
			colour* | color*) out+="${n}8;5;${v##*r};" ;;
			'#'??????) out+="${n}8;2;$((16#${v:1:2}));$((16#${v:3:2}));$((16#${v:5:2}));" ;;
			*)
				for i in "${!names[@]}"; do
					[[ $v == "${names[i]}" ]] && out+="${n}${i};"
					[[ $v == "bright${names[i]}" ]] && out+="$((n * 10 + 60 + i));"
				done
				;;
			esac
			;;
		bold | bright) out+="1;" ;;
		dim) out+="2;" ;;
		italics) out+="3;" ;;
		underscore) out+="4;" ;;
		blink) out+="5;" ;;
		reverse) out+="7;" ;;
		esac
	done
	[[ -n $out ]] && printf '\033[%sm' "${out%;}"
}

draw() {
	local out line r i key nw dw sel_cmd cnt=${#MATCH[@]} h=$((ROWS - 4))
	local counter="$cnt/${#NAME[@]}"
	((SEL >= cnt)) && SEL=$((cnt - 1))
	((SEL < 0)) && SEL=0
	((SEL < TOP)) && TOP=$SEL
	((SEL >= TOP + h)) && TOP=$((SEL - h + 1))

	printf -v line ' > %-*s %s' $((COLS - 5 - ${#counter})) "$QUERY" "$counter"
	out=$'\e[?25l\e[H'"$line"$'\e[K\n'"$RULE"$'\n'
	for ((r = 0; r < h; r++)); do
		i=${MATCH[TOP + r]}
		if [[ -n $i ]]; then
			key=${KEYS[i]:0:24} nw=$NAMEW
			dw=$((COLS - nw - ${#key} - 6))
			((dw < 0)) && dw=0
			if ((TOP + r == SEL)); then
				printf -v line '%s %-*.*s  %-*.*s  %s \e[0m' "$SELSTYLE" $nw $nw "${NAME[i]}" $dw $dw "${DESC[i]}" "$key"
			else
				printf -v line ' %-*.*s  \e[2m%-*.*s\e[0m  \e[1m%s\e[0m' $nw $nw "${NAME[i]}" $dw $dw "${DESC[i]}" "$key"
			fi
			out+=$line
		fi
		out+=$'\e[K\n'
	done
	[[ -n ${MATCH[SEL]} ]] && sel_cmd=${CMD[${MATCH[SEL]}]}
	out+="$RULE"$'\n\e[2m '"${sel_cmd:0:COLS-2}"$'\e[0m\e[K'
	out+=$'\e[1;'$((4 + ${#QUERY}))$'H\e[?25h'
	printf '%s' "$out"
}

# Read one key press into KEY, keeping escape sequences (arrows etc.) whole.
read_key() {
	local c
	IFS= read -rsn1 -d '' KEY || return
	[[ $KEY == $'\e' ]] || return 0
	IFS= read -rsn1 -d '' -t "$ESC_WAIT" c || return 0
	KEY+=$c
	case $c in
	'[' | O)
		while IFS= read -rsn1 -d '' -t "$ESC_WAIT" c; do
			KEY+=$c
			[[ $c == [A-Za-z~] ]] && break
		done
		;;
	esac
}

NAME=() DESC=() CMD=() KEYS=() HAY=() LNAME=()
while IFS=$SEP read -r n d c k h l; do
	NAME+=("$n") DESC+=("$d") CMD+=("$c") KEYS+=("$k") HAY+=("$h") LNAME+=("$l")
done < <(load_entries)

if [[ $1 == --list ]]; then
	shift
	QUERY="$*"
	filter
	for i in "${MATCH[@]}"; do printf '%s | %s | %s\n' "${NAME[i]}" "${DESC[i]}" "${KEYS[i]}"; done
	exit 0
fi

read -r ROWS COLS < <(stty size)
printf -v RULE '%*s' "$COLS" ''
RULE=${RULE// /─}
NAMEW=0
for n in "${NAME[@]}"; do ((${#n} > NAMEW)) && NAMEW=${#n}; done
((NAMEW > 28)) && NAMEW=28
((NAMEW > COLS / 2)) && NAMEW=$((COLS / 2))
SELSTYLE=$(sgr "$(tmux show -gqv menu-selected-style)")
[[ -n $SELSTYLE ]] || SELSTYLE=$(sgr "$(tmux show -gqv mode-style)")
[[ -n $SELSTYLE ]] || SELSTYLE=$'\e[7m'
ESC_WAIT=0.05
((BASH_VERSINFO[0] < 4)) && ESC_WAIT=1 # bash 3 has no fractional timeouts

stty -echo 2>/dev/null
QUERY=
filter
while :; do
	draw
	read_key || exit 0
	case $KEY in
	$'\n' | $'\r')
		[[ -n ${MATCH[SEL]} ]] || continue
		tmux set -g @command-palette-cmd "${CMD[${MATCH[SEL]}]}"
		exit 0
		;;
	$'\e') [[ -n $QUERY ]] || exit 0; QUERY= && filter ;;
	$'\x03' | $'\x07') exit 0 ;;
	$'\e[A' | $'\eOA' | $'\x10') ((SEL--)) ;;
	$'\e[B' | $'\eOB' | $'\x0e') ((SEL++)) ;;
	$'\e[5~') ((SEL -= ROWS - 4)) ;;
	$'\e[6~') ((SEL += ROWS - 4)) ;;
	$'\e[H' | $'\eOH' | $'\e[1~') SEL=0 ;;
	$'\e[F' | $'\eOF' | $'\e[4~') SEL=${#MATCH[@]} ;;
	$'\x7f' | $'\b') QUERY=${QUERY%?} && filter ;;
	$'\x15') QUERY= && filter ;;
	$'\x17')
		QUERY=${QUERY%"${QUERY##*[! ]}"}
		if [[ $QUERY == *' '* ]]; then QUERY="${QUERY% *} "; else QUERY=; fi
		filter
		;;
	*) [[ $KEY == [[:print:]] ]] && QUERY+=$KEY && filter ;;
	esac
done
