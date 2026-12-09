# core.sh — messages, string and path-text helpers, the terminal and small file helpers.
# Part of lib.sh: sourced by lib.sh, never run on its own.

# die/warn: one prefix for every script (DIE_TAG overrides it). A refused start
# is also in the error log, and shown as a dialog when there is no terminal to
# see it (a tool started from the menu would just not open).
die() {
  echo "${DIE_TAG:-${P_NAME:-sandbox}}: $*" >&2
  err_log "$*"
  if [[ ! -t 2 && -n ${WAYLAND_DISPLAY:-}${DISPLAY:-} ]] && command -v "$P_DIALOG" >/dev/null; then
    "$P_DIALOG" --error --title "$P_ERROR_TITLE" --text "$*" 2>/dev/null || true
  fi
  exit 1
}
warn() { echo "${DIE_TAG:-${P_NAME:-sandbox}}: warning: $*" >&2; }

# The REPLY forms (strip, home_of) run per config line: no $(...) subshell.
# strip S -> REPLY = S without spaces at both ends
strip() { REPLY=${1#"${1%%[![:space:]]*}"}; REPLY=${REPLY%"${REPLY##*[![:space:]]}"}; }
trim()  { strip "$1"; printf '%s' "$REPLY"; }

# home_of S -> REPLY = S with a leading ~ as $HOME (of whoever runs the tool)
home_of() {
  REPLY=$1
  if   [[ $REPLY == "~" ]];   then REPLY=$HOME
  elif [[ $REPLY == "~/"* ]]; then REPLY=$HOME/${REPLY:2}; fi
}
expand_home() { home_of "$1"; printf '%s' "$REPLY"; }

# $HOME, /home/<user>/... and /root/... -> "~/..." (display only)
tildify() {
  if   [[ $1 == "$HOME"/* ]];           then printf '~/%s' "${1#"$HOME"/}"
  elif [[ $1 =~ ^/home/[^/]+/(.*)$ ]];  then printf '~/%s' "${BASH_REMATCH[1]}"
  elif [[ $1 =~ ^/root/(.*)$ ]];        then printf '~/%s' "${BASH_REMATCH[1]}"
  else printf '%s' "$1"
  fi
}

# overlaps A B -> A is, contains or sits inside B (symlinks resolved first)
overlaps() {
  local a b; a=$(readlink -m -- "$1"); b=$(readlink -m -- "$2")
  [[ $a == "$b" || $a == "$b"/* || $b == "$a"/* ]]
}

# newest_of GLOB  ->  the highest-versioned executable file matching GLOB
# (exec-newest: tools whose updater drops new versions into a versions/ dir)
newest_of() {
  local m
  local -a all=()
  while IFS= read -r m; do
    if [[ -f $m && -x $m ]]; then all+=("$m"); fi
  done < <(compgen -G "$1")
  (( ${#all[@]} )) || return 1
  printf '%s\n' "${all[@]}" | sort -V | tail -1
}

# tty_fix: undo what a program that crashed in raw mode leaves behind (no
# echo, Enter = ^M, keys not delivered), so prompts (ours and sudo's) work.
# Only these bits: your own stty settings (e.g. -ixon) stay.
tty_fix() { tty_in_fg && tty_set echo icanon icrnl isig opost onlcr; true; }

# tty_in_fg: true when our job owns the terminal. Started with "&", changing
# the terminal settings stops us (SIGTTOU: "suspended (tty output)") forever.
tty_in_fg() {
  local s; s=$(</proc/$$/stat) 2>/dev/null || return 1
  read -r -a s <<<"${s##*) }"                  # state ppid pgrp session tty tpgid
  [[ ${s[2]} == "${s[5]}" ]]
}
# tty_set ARGS: stty on the terminal; never stops even if we just lost it.
tty_set() { ( trap '' TTOU; stty "$@" </dev/tty ) 2>/dev/null; }

# tty_read VAR [PROMPT]: read one line from the keyboard (readline: arrows,
# backspace, Ctrl-U, paste and UTF-8 all work), after tty_fix. Echo goes to the terminal, never into a $(...) of the caller.
tty_read() {
  local _l _rc=0
  { : </dev/tty; } 2>/dev/null || { printf -v "$1" ''; return 1; }   # no terminal
  tty_fix
  IFS= read -e -r -p "${2:-}" _l </dev/tty >/dev/tty 2>/dev/tty || _rc=$?
  printf -v "$1" '%s' "$_l"
  return $_rc
}
