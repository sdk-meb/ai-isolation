#!/usr/bin/env bash
# =============================================================================
# ai-sandbox-admin — manage your sandboxed AI tools  (install: bash install.sh)
#
#   add [name]       find a tool and sandbox it (asks a few questions)
#   update [name]    change a tool, or: update secrets
#   remove <name>    put a tool's real program back (its data is kept)
#   remove --all     the same for every tool (config kept)
#   list             every tool and its status; offers to wrap what isn't
#   check            test the sandbox walls from the current folder
#   uninstall        remove the programs (--purge: and every trace, log included)
#
# Config: ~/.config/ai-sandbox/. Every change is logged: undo with ai-sandbox-undo.
# =============================================================================
set -euo pipefail

SRC="$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")"
LIB_DIR=""      # written by install: the installed lib folder (empty = source folder)

# shellcheck source=lib.sh
source "${LIB_DIR:-$SRC}/lib.sh"      # also loads paths.conf: every name and folder (P_*)

# --- where the programs live (paths.conf) ----------------------------------------
SYS_BIN=$P_SYSTEM_BIN                 SYS_LIB=$P_SYSTEM_LIB     # root install
USR_BIN=$P_USER_BIN                   USR_LIB=$P_USER_LIB       # user install

# --- per-user files (always in the user's home) --------------------------------
CONF=$P_USER_CONF                     # tools.conf, policy.conf, secrets.conf
TOOLS=$CONF/$P_TOOLS_FILE
MARK="# $P_HOOK_MARK"                 # rc-file marker (kept for uninstall)

# which install is active (root install wins: it is the preferred one)
runner()        { if [[ -x $SYS_BIN/$P_NAME ]]; then echo "$SYS_BIN/$P_NAME"
                  elif [[ -x $USR_BIN/$P_NAME ]]; then echo "$USR_BIN/$P_NAME"
                  else return 1; fi; }
installed_lib() { if [[ -x $SYS_BIN/$P_NAME ]]; then echo "$SYS_LIB"
                  elif [[ -x $USR_BIN/$P_NAME ]]; then echo "$USR_LIB"
                  else echo "$SRC"; fi; }

need_user() {
  [[ $EUID -ne 0 ]] || die "run this as your normal user: the config is per user ($(tildify "$CONF"))"
}
need_installed() { runner >/dev/null || die "not installed yet: run  bash install.sh  in the source folder"; }

# other_tools NAME -> your other tools, space-separated
other_tools() { conf_tools "$TOOLS" | grep -vx -e "$1" -e "$P_TEST_PROFILE" | tr '\n' ' ' || true; }
# runs_ok "B C" OTHERS -> true if every name is one of OTHERS (else says which isn't)
runs_ok() {
  local b ok=0
  for b in $1; do [[ " $2 " == *" $b "* ]] || { echo "  no tool [$b]"; ok=1; }; done
  return $ok
}

# -----------------------------------------------------------------------------
# small interactive helpers (always read the keyboard, even inside loops)
# -----------------------------------------------------------------------------
ask() {        # ask "question" "default"  -> prints the answer
  local a
  tty_read a "$1 [$2]: "
  printf '%s' "${a:-$2}"
}
ask_yn() {     # ask_yn "question" y|n  -> exit status (no terminal = NO)
  local a hint="y/N"
  [[ $2 == y ]] && hint="Y/n"
  # check for a terminal first; don't silence read's stderr, it carries the prompt
  if ! { : </dev/tty; } 2>/dev/null; then echo "$1 -> no (no terminal)" >&2; return 1; fi
  tty_read a "$1 [$hint] " || { echo "$1 -> no (no input)" >&2; return 1; }
  a=${a:-$2}
  [[ $a == [yY]* ]]
}
choose() {     # choose "prompt" item...  -> CHOICE_I (0-based)
  local prompt=$1 i=1 item n
  shift
  for item in "$@"; do printf '  %2d) %s\n' "$i" "$item"; i=$((i + 1)); done
  while :; do
    tty_read n "$prompt"
    if [[ $n =~ ^[0-9]+$ ]] && (( n >= 1 && n <= $# )); then CHOICE_I=$((n - 1)); return 0; fi
    echo "  enter a number from 1 to $#"
  done
}

choose_many() {  # choose_many "prompt" item...  -> CHOICES (0-based), e.g. "1 4" or "1,4"
  local prompt=$1 i=1 item n x ok
  shift
  for item in "$@"; do printf '  %2d) %s\n' "$i" "$item"; i=$((i + 1)); done
  while :; do
    tty_read n "$prompt"
    CHOICES=() ok=yes
    for x in ${n//,/ }; do
      if [[ $x =~ ^[0-9]+$ ]] && (( x >= 1 && x <= $# )); then CHOICES+=($((x - 1))); else ok=no; fi
    done
    if [[ $ok == yes ]] && (( ${#CHOICES[@]} )); then return 0; fi
    echo "  enter one or more numbers from 1 to $# (e.g. 1 or 1 3)"
  done
}

# -----------------------------------------------------------------------------
# executables and menu launchers whose name contains <q>
# (system folders + YOUR home only)
# -----------------------------------------------------------------------------
search_bins() {
  local -a dirs
  read -ra dirs <<<"$P_SEARCH_DIRS"
  find -L "${dirs[@]}" -maxdepth 3 -type f -perm /111 -iname "*$1*" 2>/dev/null \
    | grep -vF -e "/$P_NAME" -e "/$P_REAL_PREFIX" | grep -v '\.desktop$' | sort -u || true
}
search_desktop() {
  local f d
  local -a dirs
  read -ra dirs <<<"$P_DESKTOP_DIRS"
  for d in "${dirs[@]}"; do for f in "$d"/*.desktop; do
    [[ -f $f ]] || continue
    if grep -qiE "^(Name|Exec)=.*$1" "$f"; then echo "$f"; fi
  done; done
}

# -----------------------------------------------------------------------------
# wrapping: <dir>/<tool> -> <dir>/<prefix><tool>  + a wrapper at <dir>/<tool>
#   tools.conf:  exec    = <dir>/<prefix><tool>   (the real program, renamed)
#                wrapped = <dir>/<tool>           (now the wrapper)
# -----------------------------------------------------------------------------
wrapper_text() {     # wrapper_text NAME PRE RUNNER [ORIG]  (ORIG = an extra program of the tool)
  local via=""
  [[ -z ${4:-} ]] || via="--via '$4' "
  cat <<EOF
#!/bin/sh
# $P_WRAPPER_TAG — runs '$1' sandboxed (made by $P_ADMIN).
# Real program: $2
# Undo: $P_ADMIN remove $1
exec $3 run $via$1 "\$@"
EOF
}

# sudo_first  ->  get sudo NOW (before anything is changed), with a retry
# after a wrong password; false = no sudo, change nothing
sudo_first() {
  while :; do
    tty_fix
    if "$P_SUDO" -v; then return 0; fi
    ask_yn "sudo failed (wrong password?). Try again?" y || return 1
  done
}

# priv_for DIR MODE  ->  sets PRIV=() if DIR is writable, PRIV=(sudo) if not
# (never sudo in quiet mode: that runs at every shell start)
priv_for() {
  PRIV=()
  [[ -w $1 ]] && return 0
  if [[ $2 == quiet ]] || ! command -v "$P_SUDO" >/dev/null; then return 1; fi
  echo "note:       $1 is not writable by you, using $P_SUDO"
  tty_fix                                               # a raw terminal would eat the password
  "$P_SUDO" -v || return 1                              # password now, or give up cleanly
  PRIV=("$P_SUDO")
}

# wrap_original NAME ORIG PRE RUNNER MODE [extra]
#   MODE ask   = ask before the first rename (list)
#        yes   = already confirmed (add)
#        quiet = only re-wrap something that was wrapped before (shell hook)
#   extra      = ORIG is not the tool's main program (its wrapper says --via ORIG)
wrap_original() {
  local name=$1 orig=$2 pre=$3 run=$4 mode=${5:-ask} want
  local -a PRIV=()
  if [[ ${6:-} == extra ]]; then want=$(wrapper_text "$name" "$pre" "$run" "$orig")
  else want=$(wrapper_text "$name" "$pre" "$run"); fi

  if is_wrapper "$orig" && [[ ! -e $pre && ! -L $pre ]]; then
    # the real program is gone: typically `apt remove` of a diverted package
    # (dpkg deletes the diverted file but knows nothing about our wrapper)
    warn "[$name] the real program $pre is gone (package removed?) — $orig is an orphan wrapper."
    warn "        clean up with:  $P_ADMIN remove $name"
    return 0
  fi
  if is_wrapper "$orig"; then
    # same exec + real program = ok (comment lines may differ between versions)
    [[ $(grep -E '^(exec |# Real program:)' "$orig") != "$(grep -E '^(exec |# Real program:)' <<<"$want")" ]] \
      || { [[ $mode == quiet || ${OK_QUIET:-0} == 1 ]] || echo "ok:         $orig"; return 0; }
  elif [[ -e $orig || -L $orig ]]; then
    if [[ -e $pre || -L $pre ]]; then
      echo "re-wrap:    $orig was replaced (update?)"
    elif [[ $mode == quiet ]]; then
      return 0                                           # never wrapped yet: list/add decide
    elif [[ $mode == ask ]] && ! ask_yn "[$name] move $orig -> $pre and put a wrapper at $orig?" y; then
      warn "[$name] skipped: $orig still runs UNSANDBOXED"; return 0
    fi
  elif [[ ! -e $pre && ! -L $pre ]]; then
    [[ $mode == quiet ]] || warn "[$name] neither $orig nor $pre exists: nothing to wrap"
    return 0
  fi

  priv_for "$(dirname "$orig")" "$mode" \
    || { warn "[$name] can't write $(dirname "$orig"): run '$P_ADMIN list'"; return 0; }

  # Re-wrap after an update: the log already says "wrapper at $orig, real
  # program at $pre", and that is exactly what we restore. So this is NOT
  # logged as a change (undoing it would bring back the stale old version
  # and block undoing the install); only a note is logged. The old version
  # at $pre is obsolete (the update meant to replace it) and is dropped.
  local rewrap=no desc=$ACT_DESC
  if ! is_wrapper "$orig" && [[ -e $orig || -L $orig ]] && [[ -e $pre || -L $pre ]]; then
    rewrap=yes; ACT_DESC=""
  fi

  if ! is_wrapper "$orig" && [[ -e $orig || -L $orig ]]; then
    if [[ $rewrap == no && ! -L $orig ]] && pkg_owns "$orig" && command -v dpkg-divert >/dev/null; then
      # owned by a Debian package: dpkg moves it, and future upgrades of the
      # package install straight to $pre instead of over the wrapper
      act_divert "$orig" "$pre" \
        || { ACT_DESC=$desc; warn "[$name] dpkg-divert of $orig failed"; return 0; }
      echo "diverted:   $orig -> $pre (dpkg-divert: package upgrades go there)"
    else
      act_mv "$orig" "$pre" \
        || { ACT_DESC=$desc; warn "[$name] could not move $orig"; return 0; }   # a symlink is moved as a symlink
      echo "renamed:    $orig -> $pre"
    fi
  fi
  act_write "$orig" 755 <<<"$want" \
    || { ACT_DESC=$desc; warn "[$name] could not write the wrapper at $orig — real program is at $pre"; return 0; }
  ACT_DESC=$desc
  if [[ $rewrap == yes ]]; then _act_log note "re-wrapped $orig after an update; new real program at $pre"; fi
  echo "wrapper:    $orig  ->  $run run $name"
}

unwrap_original() {  # unwrap_original NAME ORIG PRE  -> put the real program back
  local name=$1 orig=$2 pre=$3
  local -a PRIV=()
  if is_wrapper "$orig"; then
    priv_for "$(dirname "$orig")" ask || { warn "[$name] can't write $(dirname "$orig")"; return 0; }
    if is_diverted "$orig"; then
      act_rm "$orig" && act_undivert "$orig" "$pre" \
        || { warn "[$name] could not undo the dpkg diversion of $orig"; return 0; }
      echo "restored:   $orig (dpkg diversion removed)"
    elif [[ -e $pre || -L $pre ]]; then
      act_mv "$pre" "$orig" || { warn "[$name] could not move $pre back"; return 0; }
      echo "restored:   $orig"
    else
      act_rm "$orig" || { warn "[$name] could not remove $orig"; return 0; }
      warn "[$name] $pre is missing; removed the wrapper only"
    fi
  elif [[ -e $pre || -L $pre ]]; then
    warn "[$name] $orig is not our wrapper (an update replaced it?); left as is. Old copy: $pre"
  fi
}

# follow_newest NAME PRE GLOB MODE — exec-newest: point the renamed real
# program at the newest version (an updater may only have added a new
# version to versions/). Not logged as a change, for the same reason as a
# re-wrap: undoing the install should leave the NEWEST version in place.
follow_newest() {
  local name=$1 pre=$2 n desc
  local -a PRIV=()
  [[ -L $pre ]] && n=$(newest_of "$3") || return 0
  [[ $(readlink -f -- "$pre") != "$(readlink -f -- "$n")" ]] || return 0
  priv_for "$(dirname "$pre")" "$4" || return 0
  desc=$ACT_DESC; ACT_DESC=""
  "${PRIV[@]}" ln -sfn -- "$n" "$pre"
  ACT_DESC=$desc
  _act_log note "pointed $pre at the newest version $n"
  echo "newer:      $pre -> $n"
}

# for_wrapped CALLBACK  ->  CALLBACK NAME ORIG PRE [extra]  for every `wrapped =`
# of every tool (the main program first, then its extra programs)
for_wrapped() {
  local name i
  for name in $(conf_tools "$TOOLS"); do
    conf_load "$TOOLS" "$name" || continue
    for i in "${!T_WRAPS[@]}"; do
      if (( i == 0 )); then "$1" "$name" "${T_WRAPS[i]}" "${T_EXECS[i]}"
      else "$1" "$name" "${T_WRAPS[i]}" "${T_EXECS[i]}" extra; fi
    done
  done
}

cmd_verify() {       # quick check, run by shell-hook.sh at every shell start
  local quiet=${1:-} run
  if (( EUID == 0 )); then [[ $quiet == -q ]] && return 0; need_user; fi
  [[ -f $TOOLS ]] || return 0
  run=$(runner) || return 0
  local mode=ask; [[ $quiet == -q ]] && mode=quiet
  if [[ $quiet == -q ]]; then local CONF_HINTS=0; fi   # no hints at every shell start
  _verify_one() {
    wrap_original "$1" "$2" "$3" "$run" "$mode" "${4:-}"
    if [[ -n $T_EXECNEWEST && -z ${4:-} ]]; then follow_newest "$1" "$3" "$T_EXECNEWEST" "$mode"; fi
  }
  for_wrapped _verify_one
}

wrap_all() {
  need_user
  local run name i
  run=$(runner) || need_installed
  ensure_conf "$CONF" "$(installed_lib)"

  for name in $(conf_tools "$TOOLS"); do
    [[ $name != "$P_TEST_PROFILE" ]] || { warn "'$name' is reserved, skipped"; continue; }
    conf_load "$TOOLS" "$name" || die "fix [$name] in $TOOLS"
    (( ! ${#T_RUN[@]} )) || continue      # run = ...: not installed, nothing to wrap
    if [[ -z $T_WRAPPED ]]; then
      warn "[$name] has no 'wrapped =' line, so nothing starts it sandboxed."
      warn "        set  exec = <dir>/$P_REAL_PREFIX<x>  +  wrapped = <dir>/<x>  (or: remove + add)"
      warn "        or, for a tool that is not installed:  run = <command>  (start it with: $P_NAME $name)"
      continue
    fi
    local mode=${SYNC_MODE:-ask}    # yes = already confirmed (list)
    wrap_original "$name" "$T_WRAPPED" "$T_EXEC" "$run" "$mode"
    for i in "${!T_WRAPS[@]}"; do
      (( i == 0 )) || wrap_original "$name" "${T_WRAPS[i]}" "${T_EXECS[i]}" "$run" "$mode" extra
    done
    if [[ -n $T_EXECNEWEST ]]; then follow_newest "$name" "$T_EXEC" "$T_EXECNEWEST" "$mode"; fi
  done
}

cmd_list() {
  # first use after a root install: create your config from the defaults
  if (( EUID != 0 )) && runner >/dev/null; then ensure_conf "$CONF" "$(installed_lib)"; fi
  [[ -f $TOOLS ]] || { echo "no tools yet ($TOOLS): $P_ADMIN add"; return 0; }
  echo "Config:  $(_show "$TOOLS") (globals) + $(_show "$(conf_tools_dir "$TOOLS")")/<tool>.conf   (also $P_POLICY_FILE, $P_SECRETS_CONF there)"
  echo
  list_tools "$TOOLS"
  # old form: tools still written as [sections] of tools.conf
  local -a old=()
  mapfile -t old < <(conf_old_tools "$TOOLS")
  if (( ${#old[@]} )) && (( EUID != 0 )); then
    echo
    echo "${#old[@]} tool(s) still in $P_TOOLS_FILE as [sections] (old form): ${old[*]}"
    if ask_yn "Move each to its own file in $P_TOOLS_DIR/ now? (undo: $P_UNDO last)" y; then
      move_old_tools "${old[@]}"
    else
      echo "Not moved. They keep working; each start of add/list/update reminds you."
    fi
  fi
  # offer to fix what can be fixed (as your user, once installed)
  (( LIST_TODO )) || return 0
  if (( EUID == 0 )) || ! runner >/dev/null; then return 0; fi
  echo
  if ask_yn "Wrap the $LIST_TODO not-synced/replaced tool(s) now?" y; then
    echo; SYNC_MODE=yes OK_QUIET=1 wrap_all
  else
    echo "Nothing changed. They still run UNSANDBOXED."
  fi
}

# move_old_tools NAME... -> each [NAME] section of tools.conf becomes
# tools.d/NAME.conf (same lines), in one logged run
move_old_tools() {
  local n s e f tmp
  for n in "$@"; do
    f=$(conf_tool_file "$TOOLS" "$n")
    if [[ -e $f ]]; then warn "[$n] is in $P_TOOLS_FILE and in $(_show "$f"): keep one by hand"; continue; fi
    read -r s e < <(sec_bounds "$TOOLS" "$n")
    tmp=$(mktemp)
    sed -n "$((s + 1)),${e}p" "$TOOLS" > "$tmp"
    save_tool "$n" "$tmp"; rm -f "$tmp"
    echo "moved:      [$n] -> $(_show "$f")"
  done
}

cmd_check() {
  local run
  run=$(runner) || need_installed
  AI_SANDBOX_BIN=$run exec bash "$(installed_lib)/$P_CHECK_SCRIPT"
}

cmd_remove_all() {
  need_user
  for_wrapped unwrap_original
  echo "Every real program is back in place (config kept in $CONF)."
}

# -----------------------------------------------------------------------------
# install / uninstall
# -----------------------------------------------------------------------------
add_hook() {         # add_hook RCFILE HOOKFILE
  [[ -f $1 ]] || return 0
  if ! grep -qF "$MARK" "$1"; then
    act_hook "$1" "$MARK" "[ -r $2 ] && . $2"
  fi
  echo "shell hook: $1"
}
remove_hook() {
  [[ -f $1 ]] && grep -qF "$MARK" "$1" || return 0
  act_write "$1" keep < <(unhook "$1" "$MARK")
  echo "cleaned:    $1"
}

# sets BIN LIBDIR RCS for the current mode
pick_mode() {
  if (( EUID == 0 )); then
    BIN=$SYS_BIN LIBDIR=$SYS_LIB; read -ra RCS <<<"$P_SYSTEM_RC"
  else
    BIN=$USR_BIN LIBDIR=$USR_LIB; read -ra RCS <<<"$P_USER_RC"
  fi
}

# Only from the SOURCE folder: install.sh runs `ai-sandbox-admin.sh install`.
# The installed copy can't install itself (it has nothing newer to copy).
# install_script SRC DST VAR VALUE  ->  install SRC as DST (755) with its
# empty  VAR=""  line set to VALUE (where it finds the installed files)
install_script() {
  local src=$1 dst=$2 var=$3 val=$4
  [[ $val != *"'"* && $val != *"|"* && $val != *$'\n'* ]] || die "refusing path with ' | or a newline: $val"
  grep -q "^$var=\"\"" "$src" || die "$src has no '$var=\"\"' line to fill in"
  act_write "$dst" 755 < <(sed "s|^$var=\"\"|$var='$val'|" "$src")
}

cmd_install() {
  [[ -f $SRC/$P_SRC_LAUNCHER ]] || die "install from the source folder:  bash install.sh"
  command -v "$P_BWRAP" >/dev/null || die "install bubblewrap first (as root: apt install bubblewrap)"
  local f rc
  pick_mode

  if (( EUID == 0 )); then
    echo "System install: programs root-owned in $SYS_BIN (preferred)."
    if [[ -n ${SUDO_USER:-} ]]; then warn "sudo works, but a real root login (su -) is preferred"; fi
  else
    [[ ! -x $SYS_BIN/$P_NAME ]] || die "root already installed it system-wide; just run: $P_ADMIN list"
    warn "user install into $(_show "$USR_BIN"). It works, but a ROOT install is preferred"
    warn "(su -, then bash install.sh): the programs are then root-owned and"
    warn "nothing running as you can modify them."
  fi

  # FIRST, before any change: the undo tool next to the log. If this install
  # stops anywhere, `<state>/ai-sandbox-undo last` reverses what it did. It
  # stays there after an uninstall too (and does `uninstall --purge`).
  _act_init
  act_keep_undo "$SRC/$P_SRC_UNDO" "$SRC"
  echo "undo:       $(act_state_dir)/$P_UNDO last    (reverses this install, even if it stops half-way)"

  act_mkdir "$BIN" 755
  act_mkdir "$LIBDIR" 755
  install_script "$SRC/$P_SRC_LAUNCHER" "$BIN/$P_NAME"  LIB_DIR "$LIBDIR"
  install_script "$SRC/$P_SRC_ADMIN"    "$BIN/$P_ADMIN" LIB_DIR "$LIBDIR"
  install_script "$SRC/$P_SRC_UNDO"     "$BIN/$P_UNDO"  LIB_DIR "$LIBDIR"
  local -a files
  read -ra files <<<"$P_INSTALL_FILES"
  for f in "${files[@]}"; do
    if [[ $f == "$P_HOOK_SCRIPT" ]]; then   # the hook calls the installed admin by its full path
      act_write "$LIBDIR/$f" 644 < <(sed "s|^ADMIN=\"\"|ADMIN='$BIN/$P_ADMIN'|; s|^COMPLETION=\"\"|COMPLETION='$LIBDIR/$P_COMPLETION_SCRIPT'|" "$SRC/$f")
    elif [[ $f == "$P_COMPLETION_SCRIPT" ]]; then
      act_write "$LIBDIR/$f" 644 < <(sed "s|^_AIS_LAUNCHER=\"\"|_AIS_LAUNCHER='$BIN/$P_NAME'|; s|^_AIS_ADMIN=\"\"|_AIS_ADMIN='$BIN/$P_ADMIN'|; s|^_AIS_UNDO=\"\"|_AIS_UNDO='$BIN/$P_UNDO'|" "$SRC/$f")
    else
      act_install "$SRC/$f" "$LIBDIR/$f" 644      # tools/policy.conf = defaults for new users
    fi
  done
  echo "programs:   $BIN/$P_NAME, $BIN/$P_ADMIN, $BIN/$P_UNDO, $LIBDIR/"
  if (( EUID == 0 )); then      # the admin's own secrets rules (each user gets one at first use)
    act_mkdir "$(dirname "$SECRETS_CONF")" 755
    ensure_secrets_conf "$SECRETS_CONF" etc 644
    echo "secrets:    $LIBDIR/$P_SECRETS_LIST (built-in), $SECRETS_CONF (yours)"
  fi

  # aisup (optional)
  if [[ -f $P_SECCOMP_HEADER ]] && command -v "$P_CC" >/dev/null; then
    # built next to its place, as a logged temp file: a stop leaves nothing unknown
    local b=$LIBDIR/.$P_SUPERVISOR-build$P_TMP_SUFFIX
    local -a cflags libs
    read -ra cflags <<<"$P_CC_FLAGS"; read -ra libs <<<"$P_CC_LIBS"
    [[ -e $b ]] || _act_log tmp "$b"
    if "$P_CC" "${cflags[@]}" -o "$b" "$SRC/$P_SRC_SUPERVISOR" "${libs[@]}" \
       && act_install "$b" "$LIBDIR/$P_SUPERVISOR" 755; then
      echo "built:      $LIBDIR/$P_SUPERVISOR"
    else
      warn "$P_SUPERVISOR build failed — tools with aisup=yes will refuse to start"
    fi
    rm -f "$b"
  else
    warn "$P_SUPERVISOR not built (apt install libseccomp-dev gcc, then install again) — tools with aisup=yes will refuse to start"
  fi

  # microphone / speaker guard (optional)
  if command -v "$P_CC" >/dev/null; then
    local g=$LIBDIR/.$P_AUDIO_GUARD-build$P_TMP_SUFFIX
    local -a gflags
    read -ra gflags <<<"$P_CC_FLAGS"
    [[ -e $g ]] || _act_log tmp "$g"
    if "$P_CC" "${gflags[@]}" -o "$g" "$SRC/$P_SRC_AUDIO_GUARD" \
       && act_install "$g" "$LIBDIR/$P_AUDIO_GUARD" 755; then
      echo "built:      $LIBDIR/$P_AUDIO_GUARD"
    else
      warn "$P_AUDIO_GUARD build failed — no tool gets a microphone or speaker"
    fi
    rm -f "$g"
  else
    warn "$P_AUDIO_GUARD not built (apt install gcc, then install again) — no tool gets a microphone or speaker"
  fi

  command -v "$P_PASTA" >/dev/null \
    || warn "$P_PASTA not found (apt install passt) — tools with net = private will refuse to start"

  for rc in "${RCS[@]}"; do add_hook "$rc" "$LIBDIR/$P_HOOK_SCRIPT"; done

  echo
  if (( EUID == 0 )); then
    echo "Done. Each user now runs once, as themselves:   $P_ADMIN list"
    echo "(that creates $(tildify "$CONF")/ and wraps their tools)."
  else
    wrap_all
    echo "Done."
  fi
}

# uninstall [--purge]: --purge then undoes every logged change and deletes
# the log, backups and the empty folders it made (done by the undo copy next
# to the log: by then this program is gone). Your tools' own data stays.
cmd_uninstall() {
  local rc purge=no
  case ${1:-} in
    "") ;; --purge) purge=yes ;;
    *) die "usage: $P_ADMIN uninstall [--purge]" ;;
  esac
  pick_mode
  if (( EUID == 0 )); then
    echo "Removing the system install. Users should first run:  $P_ADMIN remove --all"
    echo "(otherwise their wrapped tools point to a missing $P_NAME and won't start)."
  fi
  if [[ $purge == yes ]]; then
    echo "--purge: uninstall, then undo EVERY logged change (wrappers, shell hooks, config,"
    echo "folders), then delete the log and backups: no undo afterwards. Changes you made"
    echo "since are kept (and stop the purge). Your tools' own data stays."
    ask_yn "Purge everything?" n || return 0
  elif (( EUID == 0 )); then
    ask_yn "Continue?" n || return 0
  fi
  if (( EUID != 0 )); then
    [[ -x $USR_BIN/$P_NAME ]] || [[ ! -x $SYS_BIN/$P_NAME ]] \
      || die "this is a system install: root removes it. To stop using it yourself: $P_ADMIN remove --all"
    for_wrapped unwrap_original
  fi

  for rc in "${RCS[@]}"; do remove_hook "$rc"; done
  act_rm "$LIBDIR"
  act_rm "$BIN/$P_NAME"
  act_rm "$BIN/$P_UNDO"
  if (( EUID == 0 )) && [[ -f $SECRETS_CONF ]]; then   # only if you never edited it
    if cmp -s "$SECRETS_CONF" <(secrets_conf_template etc); then
      act_rm "$(dirname "$SECRETS_CONF")"
    else echo "kept:       $SECRETS_CONF (you edited it; delete by hand: rm -r $(dirname "$SECRETS_CONF"))"; fi
  fi

  if (( EUID != 0 )) && [[ $purge == no ]]; then   # (--purge: undo removes it)
    if ask_yn "Also delete your config in $CONF?" n; then act_rm "$CONF"; else echo "kept:       $CONF"; fi
  fi
  act_rm "$BIN/$P_ADMIN"
  echo "Uninstalled. The tools' own data (their folders in your home) is untouched."
  local undo; undo=$(act_state_dir)/$P_UNDO
  if [[ $purge == yes ]]; then
    [[ -x $undo ]] || die "no undo tool at $undo: can't purge"
    echo; exec "$undo" -y _purge
  fi
  echo "Changed your mind?  $undo last"
}

# -----------------------------------------------------------------------------
# add: interactive
# -----------------------------------------------------------------------------
# -----------------------------------------------------------------------------
# add, step 3: find a tool's config/state in your home, rate each candidate,
# and let you pick exactly what it may see.
# -----------------------------------------------------------------------------
name_aliases() {   # name_aliases QUERY NAME -> extra names known to be used (or '-')
  local r                                   # paths.conf: aliases = GLOB=NAME,NAME ...
  local -a rules
  read -ra rules <<<"$P_ALIASES"            # (read does not expand the globs)
  for r in "${rules[@]}"; do
    # shellcheck disable=SC2053             # the glob is meant to match
    if [[ "$1 $2" == ${r%%=*} ]]; then printf '%s\n' "${r#*=}" | tr , ' '; return 0; fi
  done
  echo "-"
}

# home_candidates NAME...  ->  paths (one per line) in the usual config/state
# places whose name contains one of NAMEs (case-insensitive)
home_candidates() {
  local n
  local -a scan
  read -ra scan <<<"$P_HOME_SCAN"
  for n in "$@"; do
    [[ -n $n ]] || continue
    find "${scan[@]}" -mindepth 1 -maxdepth 1 -iname "*$n*" ! -iname "$P_NAME*" 2>/dev/null
  done | sort -u
}

# rate_path PATH NAME...  ->  sets R_KIND (dir|file|link?) R_SCORE (0-5)
#   R_WHY (one-line hint) R_DEF (w|r|f|n suggested) R_LOCK (non-empty = can't add)
rate_path() {
  local p=$1 base loc exact=no n o owner op rp shared=""
  shift
  R_LOCK="" R_DEF=n R_SCORE=0
  if   [[ -d $p ]]; then R_KIND=dir
  elif [[ -f $p ]]; then R_KIND=file
  elif [[ -e $p || -L $p ]]; then R_KIND=other
  else R_KIND=missing; fi

  # never allowed: a known secret (checked first, so a path that doesn't
  # exist yet is refused too). Another tool's data is allowed (shared), with a hint.
  if o=$(touches_secret "$p"); then
    R_SCORE=0 R_LOCK=x R_WHY="SECRET ($(tildify "$o")) - never visible inside"; return 0
  fi
  rp=$(readlink -m -- "$p")
  while IFS=$'\t' read -r owner op; do
    op=$(readlink -m -- "$op")
    if [[ $rp == "$op" || $rp == "$op"/* || $op == "$rp"/* ]]; then
      [[ " $shared " == *" [$owner] "* ]] || shared+=" [$owner]"
    fi
  done < <(conf_data_paths "$TOOLS")
  case $R_KIND in
    missing) R_WHY="does not exist yet${shared:+ - hint: SHARED with$shared}"; R_LOCK=missing; return 0 ;;
    other)   R_WHY="dangling symlink or special file"; R_LOCK=x; return 0 ;;
  esac

  base=$(basename "$p" | tr 'A-Z' 'a-z'); base=${base#.}; base=${base%.*}
  for n in "$@"; do
    n=$(tr 'A-Z' 'a-z' <<<"$n")
    if [[ $base == "$n" ]]; then exact=yes; fi
  done
  case $(dirname "$p") in
    "$P_XDG_CACHE")       loc=cache ;;
    "$P_XDG_STATE")       loc=state ;;
    "$P_XDG_DATA")        loc=share ;;
    "$P_XDG_CONFIG")      loc=config ;;
    *)                    loc=home ;;
  esac

  if [[ $exact == no ]]; then
    R_SCORE=1 R_WHY="name only CONTAINS it: probably another program - check"
    [[ $loc == cache ]] && R_SCORE=0
    if [[ -n $shared ]]; then R_WHY+=" - hint: SHARED with${shared}, both will see it"; fi
    return 0
  fi
  case $loc/$R_KIND in
    config/dir)          R_SCORE=5 R_DEF=w R_WHY="main config: settings, login, extensions" ;;
    home/dir) if [[ $(basename "$p") == .* ]]; then
                R_SCORE=5 R_DEF=w R_WHY="main config: settings, login, extensions"
              else
                R_SCORE=2 R_DEF=n R_WHY="plain folder in your home (projects?), not config - check"
              fi ;;
    home/file|config/file) R_SCORE=4 R_DEF=f R_WHY="config file: settings/login (lost each run if skipped)" ;;
    share/*)             R_SCORE=4 R_DEF=w R_WHY="app data (history, models, state)" ;;
    state/*)             R_SCORE=3 R_DEF=w R_WHY="state/logs: works without, forgets between runs" ;;
    cache/*)             R_SCORE=2 R_DEF=n R_WHY="cache: optional, rebuilt each run if skipped" ;;
  esac
  [[ $R_KIND == file && $R_DEF == w ]] && R_DEF=f
  if [[ -n $shared ]]; then R_WHY+=" - hint: SHARED with${shared}, both will see it"; fi
  return 0
}

stars() { local s="" i; for ((i = 1; i <= 5; i++)); do if (( i <= $1 )); then s+="#"; else s+="."; fi; done; printf '%s' "$s"; }

# pick_home_paths NAME...  ->  fills rw ro rwfile (of the caller, add step 3)
pick_home_paths() {
  local -a cand=() kinds=() scores=() whys=() defs=() locks=() order=()
  local c i k ans hint def
  secrets_load "$(installed_lib)"
  mapfile -t cand < <(home_candidates "$@")
  for c in "${cand[@]}"; do
    rate_path "$c" "$@"
    kinds+=("$R_KIND") scores+=("$R_SCORE") whys+=("$R_WHY") defs+=("$R_DEF") locks+=("$R_LOCK")
  done
  # most important first
  mapfile -t order < <(for i in "${!cand[@]}"; do printf '%s %s\n' "${scores[i]}" "$i"; done | sort -k1,1nr -k2,2n | cut -d' ' -f2)

  echo
  if (( ${#cand[@]} == 0 )); then
    echo "Nothing in your home matches: $*"
  else
    echo "Found in your home (importance 5 = it won't work right without it):"
    echo "   #  type  importance   path"
    k=1
    for i in "${order[@]}"; do
      case ${defs[i]} in w) def="read-write" ;; f) def="read-write file" ;; r) def="read-only" ;; *) def="skip" ;; esac
      [[ -z ${locks[i]} ]] || def="BLOCKED"
      printf '  %2d  %-4s  %s %d/5    %s%s\n' "$k" "${kinds[i]}" "$(stars "${scores[i]}")" "${scores[i]}" \
             "$(tildify "${cand[i]}")" "$([[ ${kinds[i]} == dir ]] && echo /)"
      printf '                           %s  -> suggested: %s\n' "${whys[i]}" "$def"
      k=$((k + 1))
    done
    echo
    if ask_yn "Use the suggested answers?" y; then
      for i in "${order[@]}"; do
        [[ -z ${locks[i]} ]] || continue
        case ${defs[i]} in
          w) rw+=("$(tildify "${cand[i]}")") ;; r) ro+=("$(tildify "${cand[i]}")") ;;
          f) rwfile+=("$(tildify "${cand[i]}")") ;;
        esac
      done
    else
      for i in "${order[@]}"; do
        c=$(tildify "${cand[i]}")
        if [[ -n ${locks[i]} ]]; then echo "  $c  skipped: ${whys[i]}"; continue; fi
        def=${defs[i]}; [[ $def == f ]] && def=w
        if [[ ${kinds[i]} == dir ]]; then hint="w=read-write r=read-only n=skip"
        else hint="w=read-write n=skip"; fi
        ans=$(ask "  $c$([[ ${kinds[i]} == dir ]] && echo /) [${kinds[i]} ${scores[i]}/5] $hint" "$def")
        case ${kinds[i]}/$ans in
          dir/w*)  rw+=("$c") ;;
          dir/r*)  ro+=("$c") ;;
          file/w*) rwfile+=("$c") ;;
        esac
      done
    fi
  fi

  # anything the search can't guess (e.g. a folder nested somewhere else)
  local x p
  while :; do
    x=$(ask "Add another path by hand? (path, or '-' = done)" "-")
    [[ $x == - ]] && break
    p=$(expand_home "$x")
    [[ $p == /* ]] || { echo "  use a full path (or ~/...)"; continue; }
    rate_path "$p" "$@"
    if [[ $R_LOCK == missing ]]; then
      echo "  $x does not exist yet: it will be created as a folder at the first run"
    elif [[ -n $R_LOCK ]]; then echo "  refused: $R_WHY"; continue; fi
    if [[ -f $p ]]; then
      ask_yn "  $x is a file: read-write?" y && rwfile+=("$(tildify "$p")")
    else
      ans=$(ask "  $x/ w=read-write r=read-only" w)
      case $ans in w*) rw+=("$(tildify "$p")") ;; r*) ro+=("$(tildify "$p")") ;; esac
    fi
  done
}

# add_command QUERY "COMMAND ARGS" — the rest of `add` for a tool that is
# not installed: no rename, no wrapper; a section with `run = COMMAND`.
add_command() {
  local q=$1 cmd=$2 def name type project g_type g_project g_aisup x
  conf_global "$TOOLS" type;    g_type=$REPLY
  conf_global "$TOOLS" project; g_project=$REPLY
  conf_global "$TOOLS" aisup;   g_aisup=$REPLY
  def=$(printf '%s' "$q" | tr 'A-Z' 'a-z' | sed 's/[^a-z0-9_-]/-/g')
  name=$(ask "Profile name (its [section] in $P_TOOLS_FILE; you start it with: $P_NAME <name>)" "$def")
  [[ $name =~ ^[A-Za-z0-9_-]+$ && $name != "$P_TEST_PROFILE" && $name != secrets ]] \
    || die "bad name '$name' ($P_TEST_PROFILE and secrets are reserved)"
  if conf_has_tool "$TOOLS" "$name"; then die "'$name' already exists (remove it first)"; fi
  type=$(ask "Type: cli (terminal) or gui (window)" "$g_type")
  [[ $type == cli || $type == gui ]] || die "type must be cli or gui"
  echo "Its project folder is where it starts and what it may write: for a source"
  echo "checkout run with e.g. 'pnpm ...', that is the checkout."
  project=$(ask "Folder it may write (cwd = where it is started)" "$g_project")
  [[ -n $project ]] || die "it needs a project folder (or cwd)"

  # its own config / state in your home (invisible inside unless picked)
  local -a ro=() rw=() rwfile=() names=()
  local more
  echo
  more=$(ask "Other names its files in your home may use, space-separated ('-' = none)" "$(name_aliases "$q" "$name")")
  names=("$q"); [[ $name == "$q" ]] || names+=("$name")
  [[ $more == - ]] || { read -ra x <<<"$more"; names+=("${x[@]}"); }
  pick_home_paths "${names[@]}"

  local envs aisup=no runs="-" others
  envs=$(ask "Env variables to pass in, e.g. API keys ('-' = none)" "-")
  if ask_yn "Ask before it runs unknown programs (aisup)?" "$([[ $g_aisup == yes ]] && echo y || echo n)"; then aisup=yes; fi
  others=$(other_tools "$name")
  if [[ -n ${others// /} ]]; then
    echo "Your other sandboxed tools: $others"
    while :; do
      runs=$(ask "Tools it may run, with their files ('-' = none)" "-")
      [[ $runs == - ]] && break
      runs=${runs//,/ }
      runs_ok "$runs" "$others" && break
    done
  fi

  local section
  section=$(
    printf '# added by %s on %s: not installed, start it with: %s %s\n' "$P_ADMIN" "$(date +%F)" "$P_NAME" "$name"
    printf 'run = %s\n' "$cmd"
    [[ $type == "$g_type" ]]       || printf 'type = %s\n' "$type"
    [[ $project == "$g_project" ]] || printf 'project = %s\n' "$project"
    for x in "${rw[@]}";     do printf 'rw = %s\n' "$x"; done
    for x in "${rwfile[@]}"; do printf 'rw-file = %s\n' "$x"; done
    for x in "${ro[@]}";     do printf 'ro = %s\n' "$x"; done
    [[ $envs == - ]] || printf 'env-pass = %s\n' "$envs"
    [[ $runs == - ]] || printf 'runs = %s\n' "$runs"
    [[ $aisup == "$g_aisup" ]] || printf 'aisup = %s\n' "$aisup"
  )
  echo
  echo "This will be saved as $(_show "$(conf_tool_file "$TOOLS" "$name")"):"
  echo "$section"
  echo
  local tmp; tmp=$(mktemp)
  printf '%s\n' "$section" > "$tmp"
  if ! conf_load "$TOOLS" "$name" "$tmp"; then rm -f "$tmp"; die "[$name] refused (see above) — nothing saved"; fi
  ask_yn "Save?" y || { rm -f "$tmp"; echo "nothing saved"; return 0; }
  save_tool "$name" "$tmp"; rm -f "$tmp"
  echo "Done. Nothing was moved or wrapped: '${cmd%% *}' itself still runs unsandboxed."
  echo "Start it sandboxed with:  $P_NAME $name [args...]"
  echo "Settings like net or open-ports:  $P_ADMIN update $name"
}

cmd_add() {
  need_user
  need_installed
  ensure_conf "$CONF" "$(installed_lib)"
  local q=${1:-}
  if [[ -z $q ]]; then tty_read q 'AI tool to search for (e.g. claude, cursor, aider): '; fi
  [[ $q =~ ^[A-Za-z0-9._-]+$ ]] || die "use letters, digits, . _ - only"

  # --- 1. find the program(s) -----------------------------------------------
  # One tool can have several programs (e.g. a CLI script + the app binary):
  # pick them all; the FIRST one is the main program.
  echo "Searching for '$q' ..."
  local -a bins=() labels=() apps=() picks=() exes=() reals=()
  local b real i x
  mapfile -t bins < <(search_bins "$q")
  mapfile -t apps < <(search_desktop "$q")
  for b in "${bins[@]}"; do
    real=$(readlink -f "$b")
    if [[ $real != "$b" ]]; then labels+=("$b  ->  $real"); else labels+=("$b"); fi
  done
  labels+=("type a path by hand" "not installed: a command to run (source checkout, npx ..., a test)" "cancel")
  echo
  choose_many "Which program(s) belong to the AI tool? (one or more, e.g. 1 or 1 3; main one first) " "${labels[@]}"

  # run = COMMAND: nothing is moved or wrapped; `ai-sandbox NAME` starts it
  local cmd="" exe
  for i in "${CHOICES[@]}"; do
    if   (( i <  ${#bins[@]} )); then picks+=("${bins[i]}")
    elif (( i == ${#bins[@]} )); then
      tty_read x 'Full path(s), separated by spaces: '
      read -ra x <<<"$x"; picks+=("${x[@]}")
    elif (( i == ${#bins[@]} + 1 )); then
      (( ${#CHOICES[@]} == 1 )) || die "a command to run goes alone, not with other programs"
      echo "The command and its first arguments, e.g.:  pnpm dsh   npx -y @scope/tool   ~/src/x/run.sh"
      echo "(words split on spaces, no quotes; what you type after '$P_NAME <name>' is added at the end)"
      tty_read cmd 'Command: '
      cmd=$(trim "$cmd")
      [[ -n $cmd ]] || die "no command"
      [[ $cmd != *[\'\"\\]* ]] || die "no quotes or backslashes: the words are split on spaces"
      read -ra x <<<"$cmd"
      exe=$(expand_home "${x[0]}")
      if [[ $exe != /* ]]; then exe=$(type -P -- "$exe") || die "'${x[0]}' is not on your PATH (give a full path)"; fi
      [[ -f $exe && -x $exe ]] || die "'$exe' is not an executable file"
      ! is_wrapper "$exe" || die "'$exe' is a $P_NAME wrapper: that tool is already sandboxed"
    else echo "cancelled"; return 0
    fi
  done
  if [[ -n $cmd ]]; then add_command "$q" "$cmd"; return; fi

  # check each one; two picks that are the SAME program (a symlink and its
  # target) are wrapped once: the target. Wrapping both would make the moved
  # symlink point at a wrapper (a sandbox inside a sandbox).
  local exe r j dup
  for exe in "${picks[@]}"; do
    exe=$(expand_home "$exe")
    [[ -f $exe && -x $exe ]] || die "'$exe' is not an executable file"
    [[ $exe != *"'"* ]] || die "'$exe': paths with a quote are not supported"
    ! is_wrapper "$exe" || die "'$exe' is already a $P_NAME wrapper"
    r=$(readlink -f "$exe")
    ! is_wrapper "$r" || die "'$exe' leads to $r, which is already a $P_NAME wrapper"
    dup=-1
    for j in "${!reals[@]}"; do if [[ ${reals[j]} == "$r" ]]; then dup=$j; fi; done
    if (( dup < 0 )); then exes+=("$exe"); reals+=("$r"); continue; fi
    if [[ ${exes[dup]} == "$exe" ]]; then continue; fi              # picked twice
    if [[ $exe == "$r" ]]; then                                     # keep the real file
      echo "note:       ${exes[dup]} is a symlink to $exe: wrapping $exe covers both"
      exes[dup]=$exe
    else
      echo "note:       $exe is a symlink to $r: wrapping ${exes[dup]} covers both"
    fi
  done
  exe=${exes[0]} real=${reals[0]}
  local appdir; appdir=$(dirname "$real")
  local electron=no
  for r in "${reals[@]}"; do [[ ! -e $(dirname "$r")/resources/app.asar ]] || electron=yes; done

  # --- 2. name + type + project ---------------------------------------------
  # suggestions = your global lines in tools.conf; a value equal to the
  # global one is not written into the section (the global applies)
  local def name type guess project g_type g_project g_aisup
  conf_global "$TOOLS" type;    g_type=$REPLY
  conf_global "$TOOLS" project; g_project=$REPLY
  conf_global "$TOOLS" aisup;   g_aisup=$REPLY
  guess=$g_type
  def=$(basename "$exe" | tr 'A-Z' 'a-z' | sed 's/\.appimage$//; s/[^a-z0-9_-]/-/g')
  name=$(ask "Profile name (its [section] in $P_TOOLS_FILE)" "$def")
  [[ $name =~ ^[A-Za-z0-9_-]+$ && $name != "$P_TEST_PROFILE" && $name != secrets ]] \
    || die "bad name '$name' ($P_TEST_PROFILE and secrets are reserved)"
  if conf_has_tool "$TOOLS" "$name"; then die "'$name' already exists (remove it first)"; fi

  if (( ${#apps[@]} )) || [[ $electron == yes ]]; then guess=gui; fi
  type=$(ask "Type: cli (terminal) or gui (window)" "$guess")
  [[ $type == cli || $type == gui ]] || die "type must be cli or gui"

  project=$(ask "Folder it may write (cwd = where it is started)" "$g_project")
  [[ -n $project ]] || die "it needs a project folder (or cwd)"

  # --- 2b. the rename ------------------------------------------------------
  # Each real program is moved aside and a wrapper takes its place, so EVERY
  # caller (shell, menu launcher, IDE, script, absolute path) is sandboxed.
  local prefix d
  local -a pres=()
  echo
  if (( ${#exes[@]} == 1 )); then
    echo "$exe will become a small wrapper that runs:  $P_NAME run $name ..."
    echo "and the real program is moved next to it under a prefix."
  else
    echo "These ${#exes[@]} programs will become small wrappers that run:  $P_NAME run $name ..."
    printf '  %s\n' "${exes[@]}"
    echo "and each real program is moved next to its wrapper under a prefix."
  fi
  prefix=$(ask "Prefix for the real program" "$P_REAL_PREFIX")
  [[ $prefix =~ ^[A-Za-z0-9._-]+$ ]] || die "bad prefix '$prefix'"
  for x in "${exes[@]}"; do
    d=$(dirname "$x")
    pres+=("$d/$prefix$(basename "$x")")
    [[ ! -e ${pres[-1]} && ! -L ${pres[-1]} ]] || die "${pres[-1]} already exists"
    if [[ ! -w $d ]]; then
      echo "Note: $d is not writable by you: the rename will use $P_SUDO."
      command -v "$P_SUDO" >/dev/null || die "$P_SUDO is not installed; ask root to make $d writable or run this as a user who can"
    fi
  done
  for i in "${!exes[@]}"; do echo "  ${exes[i]}  ->  ${pres[i]}"; done
  ask_yn "Move these and put the wrappers in their place?" y || { echo "cancelled"; return 0; }

  # --- 3. its own config / state in your home -------------------------------
  # Everything in your home is INVISIBLE inside (home is an empty tmpfs that
  # is thrown away after each run). Only what you pick here is kept.
  local -a ro=() rw=() rwfile=() names=()
  local c rel ans more
  echo
  echo "Its files in your home may use other names (e.g. VS Code: code -> ~/.vscode)."
  more=$(ask "Other names to search for, space-separated ('-' = none)" "$(name_aliases "$q" "$name")")
  names=("$q"); [[ $name == "$q" ]] || names+=("$name")
  [[ $more == - ]] || { read -ra x <<<"$more"; names+=("${x[@]}"); }
  pick_home_paths "${names[@]}"

  # program installed inside your home: its folder must be visible (read-only).
  # - an npm package needs its WHOLE package folder (vendor/, node_modules/),
  #   not just the bin/ folder its entry script sits in
  # - a versions/ folder (Claude Code style): new versions land there and the
  #   launcher is left alone, so also run the newest one (exec-newest)
  local newest=""
  if [[ $(basename "$appdir") == versions ]]; then newest="$(tildify "$appdir")/*"; fi
  local appdir_t covered p progdir
  for r in "${reals[@]}"; do
    [[ $r == "$HOME"/* ]] || continue
    covered=no progdir=$(dirname "$r")
    if [[ $r =~ ^(.*/node_modules/(@[^/]+/)?[^/]+)/ ]]; then progdir=${BASH_REMATCH[1]}; fi
    appdir_t=$(tildify "$progdir")
    for p in "${ro[@]}" "${rw[@]}"; do
      if [[ $appdir_t == "$p" || $appdir_t == "$p"/* ]]; then covered=yes; fi
    done
    if [[ $covered == no ]] && ask_yn "Give read-only access to the program folder $appdir_t ?" y; then
      ro+=("$appdir_t")
    fi
  done

  # --- 4. args, env, aisup ---------------------------------------------------
  # (menu launchers need nothing: they start the wrapped paths)

  local args_def="-" args envs aisup=no
  local -a allow=()
  if [[ $electron == yes ]]; then                         # Electron app
    args_def="--ozone-platform=wayland --password-store=basic"
  fi
  args=$(ask "Extra program arguments ('-' = none)" "$args_def")
  envs=$(ask "Env variables to pass in, e.g. API keys ('-' = none)" "-")
  if ask_yn "Ask before it runs unknown programs (aisup)?" "$([[ $g_aisup == yes ]] && echo y || echo n)"; then aisup=yes; fi
  # other sandboxed tools it starts (vscode -> copilot, a CLI -> a GUI app):
  # they run inside its sandbox, which then also gets their files
  local runs="-" others
  others=$(other_tools "$name")
  if [[ -n ${others// /} ]]; then
    echo "Your other sandboxed tools: $others"
    while :; do
      runs=$(ask "Tools it may run, with their files ('-' = none)" "-")
      [[ $runs == - ]] && break
      runs=${runs//,/ }
      runs_ok "$runs" "$others" && break
    done
  fi
  if [[ $type == gui ]]; then                              # app's own helpers
    for r in "${reals[@]}"; do
      [[ $r != "$HOME"/* ]] || continue
      d="$(dirname "$r")/*"
      [[ " ${allow[*]} " == *" $d "* ]] || allow+=("$d")
    done
  fi

  # --- 5. show, confirm, save ------------------------------------------------
  local section
  section=$(
    printf '# added by %s on %s\n' "$P_ADMIN" "$(date +%F)"
    for i in "${!exes[@]}"; do
      if (( i == 1 )); then printf '# more programs of this tool (exec/wrapped pairs, in order)\n'; fi
      printf 'exec = %s\n'    "$(tildify "${pres[i]}")"   # the real program, renamed
      printf 'wrapped = %s\n' "$(tildify "${exes[i]}")"   # the original path, now the wrapper
    done
    [[ -z $newest ]] || printf 'exec-newest = %s\n' "$newest"   # always run the newest version
    [[ $type == "$g_type" ]]       || printf 'type = %s\n' "$type"
    [[ $project == "$g_project" ]] || printf 'project = %s\n' "$project"
    for x in "${rw[@]}";     do printf 'rw = %s\n' "$x"; done
    for x in "${rwfile[@]}"; do printf 'rw-file = %s\n' "$x"; done
    for x in "${ro[@]}";     do printf 'ro = %s\n' "$x"; done
    [[ $args == - ]] || printf 'args = %s\n' "$args"
    [[ $envs == - ]] || printf 'env-pass = %s\n' "$envs"
    for x in "${allow[@]}";  do printf 'exec-allow = %s\n' "$x"; done
    [[ $runs == - ]] || printf 'runs = %s\n' "$runs"
    [[ $aisup == "$g_aisup" ]] || printf 'aisup = %s\n' "$aisup"
  )
  echo
  echo "This will be saved as $(_show "$(conf_tool_file "$TOOLS" "$name")"):"
  echo "$section"
  echo
  # same checks as at every start; shared files only give a hint
  local tmp; tmp=$(mktemp)
  printf '%s\n' "$section" > "$tmp"
  if ! conf_load "$TOOLS" "$name" "$tmp"; then rm -f "$tmp"; die "[$name] refused (see above) — nothing saved"; fi
  ask_yn "Save?" y || { rm -f "$tmp"; echo "nothing saved"; return 0; }
  # a folder you can't write needs sudo for the move: ask for it BEFORE
  # saving, so a wrong password leaves nothing half done
  local need_sudo=no
  for x in "${exes[@]}"; do if [[ ! -w $(dirname "$x") ]]; then need_sudo=yes; fi; done
  if [[ $need_sudo == yes ]]; then
    echo "$P_SUDO is needed to move the program(s):"
    sudo_first || { rm -f "$tmp"; echo "no $P_SUDO — nothing saved, nothing moved"; return 1; }
  fi
  save_tool "$name" "$tmp"; rm -f "$tmp"
  for i in "${!exes[@]}"; do
    if (( i == 0 )); then wrap_original "$name" "${exes[i]}" "${pres[i]}" "$(runner)" yes
    else wrap_original "$name" "${exes[i]}" "${pres[i]}" "$(runner)" yes extra; fi
  done
  # say what really happened (a move can still fail, e.g. sudo timed out)
  local -a bad=()
  for x in "${exes[@]}"; do is_wrapper "$x" || bad+=("$x"); done
  if (( ${#bad[@]} )); then
    warn "[$name] saved, but NOT wrapped yet: ${bad[*]} still run(s) UNSANDBOXED"
    warn "        finish it with:  $P_ADMIN list     (or undo: $P_ADMIN remove $name)"
    return 1
  fi
  echo "Done. ${exes[*]} now start(s) sandboxed, from anywhere."
}

# drop_section FILE NAME -> FILE without the lines from "[NAME]" up to the
# next "[section]" (the old form of a tool in tools.conf)
drop_section() {
  awk -v sec="[$2]" '
    { t = $0; sub(/#.*/, "", t); gsub(/^[ \t]+|[ \t]+$/, "", t) }
    t ~ /^\[.*\]$/ { skip = (t == sec) }
    !skip
  ' "$1"
}
# save_tool NAME FILE -> FILE becomes tools.d/NAME.conf (600); an old [NAME]
# section of tools.conf goes in the same run (undo brings both back)
save_tool() {
  local f; f=$(conf_tool_file "$TOOLS" "$1")
  act_mkdir "$(dirname "$f")" 700
  act_write "$f" 600 < "$2"
  if conf_old_tools "$TOOLS" | grep -qx -- "$1"; then act_write "$TOOLS" keep < <(drop_section "$TOOLS" "$1"); fi
}

cmd_remove() {
  need_user
  local name=${1:-}
  if [[ $name == --all ]]; then cmd_remove_all; return; fi
  if [[ -z $name ]]; then list_tools "$TOOLS"; tty_read name 'Tool to remove: '; fi
  conf_has_tool "$TOOLS" "$name" || die "'$name' is not configured"
  # rename mode: put the real program back first
  conf_load "$TOOLS" "$name" || true
  local i
  for i in "${!T_WRAPS[@]}"; do unwrap_original "$name" "${T_WRAPS[i]}" "${T_EXECS[i]}"; done
  local f; f=$(conf_tool_file "$TOOLS" "$name")
  if [[ -f $f ]]; then act_rm "$f"; else f=$TOOLS; fi
  if conf_old_tools "$TOOLS" | grep -qx -- "$name"; then act_write "$TOOLS" keep < <(drop_section "$TOOLS" "$name"); fi
  echo "removed [$name]: $(_show "$f") (undo: $P_UNDO last)"
  [[ -z $T_POLICY$T_SECRETS ]] || echo "Its own files are kept: ${T_POLICY:+$(_show "$T_POLICY") }${T_SECRETS:+$(_show "$T_SECRETS")}"
  if (( ${#T_RUN[@]} )); then echo "Its data is untouched."
  else echo "Its data is untouched; '$name' now runs unsandboxed again."; fi
}

# -----------------------------------------------------------------------------
# update: change a tool you already added, or the secrets rules, from a menu
# (no hand-editing; same checks as add; logged, so ai-sandbox-undo reverses it)
# -----------------------------------------------------------------------------
# SEC = the lines of the [section] being edited (header excluded, comments kept)
sec_key() {      # sec_key LINE -> its key ("key = v", or a bare "key" that clears it)
  strip "${1%%#*}"
  if [[ $REPLY == *=* ]]; then strip "${REPLY%%=*}"; printf '%s' "$REPLY"
  elif [[ -n $REPLY && $REPLY != "["* ]]; then printf '%s' "$REPLY"; fi
}
sec_val() { local l; l=$(trim "${1%%#*}"); trim "${l#*=}"; }
sec_all() {      # sec_all KEY -> every value of KEY, space-joined (status 1 if none)
  local l out="" found=1
  for l in "${SEC[@]}"; do
    if [[ $(sec_key "$l") == "$1" ]]; then out+="${out:+ }$(sec_val "$l")"; found=0; fi
  done
  printf '%s' "$out"; return $found
}
sec_append() {   # sec_append LINE -> after the last non-blank line (keeps the gap before the next section)
  local i=${#SEC[@]}
  while (( i > 0 )) && [[ -z $(trim "${SEC[i-1]}") ]]; do i=$((i - 1)); done
  SEC=("${SEC[@]:0:i}" "$1" "${SEC[@]:i}")
}
sec_set() {      # sec_set KEY VALUE -> one KEY line in place of all of them ('' = none)
  local l done=no
  local -a out=()
  for l in "${SEC[@]}"; do
    if [[ $(sec_key "$l") == "$1" ]]; then
      if [[ $done == no && -n $2 ]]; then out+=("$1 = $2"); fi
      done=yes; continue
    fi
    out+=("$l")
  done
  SEC=("${out[@]}")
  if [[ $done == no && -n $2 ]]; then sec_append "$1 = $2"; fi
}
sec_has() {      # sec_has KEY VALUE -> a KEY line with exactly VALUE exists
  local l
  for l in "${SEC[@]}"; do
    if [[ $(sec_key "$l") == "$1" && $(sec_val "$l") == "$2" ]]; then return 0; fi
  done
  return 1
}
sec_bounds() {   # sec_bounds FILE NAME -> "HEADER_LINE LAST_LINE" of [NAME]
  awk -v sec="[$2]" '
    { t = $0; sub(/#.*/, "", t); gsub(/^[ \t]+|[ \t]+$/, "", t) }
    t ~ /^\[.*\]$/ { if (s && !e) e = NR - 1; if (t == sec && !s) s = NR }
    END { if (s) print s, (e ? e : NR) }' "$1"
}
sec_show() {     # the section's settings, without comments and blank lines
  local l
  for l in "${SEC[@]}"; do
    l=$(trim "${l%%#*}")
    [[ -z $l ]] || printf '    %s\n' "$l"
  done
}

g() { conf_global "$TOOLS" "$1"; echo "${REPLY:-none} (global)"; }   # g KEY -> its global value, for the menu

update_tool() {
  local name=$1 s e l x p ans key tmp
  conf_has_tool "$TOOLS" "$name" || die "'$name' is not configured (add it with: $P_ADMIN add)"
  local -a SEC=() before=() idx=() items=()
  # its file (tools.d/NAME.conf); an old [section] of tools.conf is moved
  # there when saved
  local tfile; tfile=$(conf_tool_file "$TOOLS" "$name")
  if [[ -f $tfile ]]; then mapfile -t SEC < "$tfile"
  else
    read -r s e < <(sec_bounds "$TOOLS" "$name")
    mapfile -t SEC < <(sed -n "$((s + 1)),${e}p" "$TOOLS")
    echo "note: [$name] is still a [section] of $P_TOOLS_FILE; saving moves it to $(_show "$tfile")"
  fi
  before=("${SEC[@]}")
  secrets_load "$(installed_lib)"

  while :; do
    echo
    echo "[$name] now:"
    sec_show
    echo
    choose "Change what? " \
      "project: folder it may write      (now: $(sec_all project || g project))" \
      "type: cli or gui                  (now: $(sec_all type || g type))" \
      "add a folder or file it may see   (rw / ro / rw-file)" \
      "remove a setting                  (a path, env-set, exec-allow, ...)" \
      "program arguments                 (now: $(sec_all args || echo -))" \
      "env variables passed in           (now: $(sec_all env-pass || echo -))" \
      "aisup: ask before unknown programs (now: $(sec_all aisup || g aisup))" \
      "other sandboxed tools it may run  (now: $(sec_all runs || echo -))" \
      "its own policy file               (now: $(sec_all policy || echo "$P_POLICY_FILE, the shared one"))" \
      "its own secrets file              (now: $(sec_all secrets || echo "$P_SECRETS_CONF, the shared one"))" \
      "network                           (now: $(sec_all net || { conf_global "$TOOLS" net; echo "${REPLY:-$P_NET_UNSET, not set}"; }))" \
      "localhost ports                   (it may use: $(sec_all host-ports || g host-ports || echo -); opened to you: $(sec_all open-ports || g open-ports || echo -))" \
      "microphone                        (now: $(sec_all mic || { conf_global "$TOOLS" mic; echo "${REPLY:-$P_AUDIO_UNSET, not set}"; }))" \
      "speaker                           (now: $(sec_all speaker || { conf_global "$TOOLS" speaker; echo "${REPLY:-$P_AUDIO_UNSET, not set}"; }))" \
      "its settings visible inside       (show-config, now: $(sec_all show-config || { conf_global "$TOOLS" show-config; echo "${REPLY:-no}"; }))" \
      "save" \
      "quit without saving"
    case $CHOICE_I in
      0) x=$(ask "Folder it may write (cwd = where it is started)" "$(sec_all project || { conf_global "$TOOLS" project; echo "$REPLY"; })")
         if [[ $x != cwd ]]; then
           p=$(expand_home "$x")
           if [[ $p != /* ]]; then echo "  use cwd, a full path or ~/..."; continue; fi
           p=$(readlink -m -- "$p")
           if [[ $p == / || $p == "$HOME" ]]; then echo "  refused: that is your whole home (or /)"; continue; fi
           if l=$(touches_secret "$p"); then echo "  refused: it would expose the secret $(_show "$l")"; continue; fi
           x=$(_show "$p")
         fi
         sec_set project "$x" ;;
      1) choose "Type: " "cli (terminal)" "gui (window: Wayland, GPU)"
         if (( CHOICE_I == 0 )); then sec_set type cli; else sec_set type gui; fi ;;
      2) x=$(ask "Path it may see (~/... or /..., '-' = cancel)" "-")
         [[ $x != - ]] || continue
         p=$(expand_home "$x")
         if [[ $p != /* ]]; then echo "  use a full path (or ~/...)"; continue; fi
         p=$(readlink -m -- "$p")
         rate_path "$p" "$name"
         if [[ $R_LOCK == missing ]]; then echo "  $(_show "$p") does not exist yet: it will be created as a folder at the first run"
         elif [[ -n $R_LOCK ]]; then echo "  refused: $R_WHY"; continue; fi
         if [[ -f $p ]]; then
           ask_yn "  $(_show "$p") is a file: let it read and write it?" y || continue
           key=rw-file
         else
           ans=$(ask "  $(_show "$p")/  w=read-write r=read-only" w)
           case $ans in w*) key=rw ;; r*) key=ro ;; *) echo "  nothing added"; continue ;; esac
         fi
         if sec_has "$key" "$(_show "$p")"; then echo "  already there"; continue; fi
         sec_append "$key = $(_show "$p")" ;;
      3) idx=() items=()
         for x in "${!SEC[@]}"; do
           key=$(sec_key "${SEC[x]}")
           case $key in
             ''|exec|wrapped|exec-newest|run) ;;   # the programs: change those with remove + add
             *) idx+=("$x"); items+=("$(trim "${SEC[x]%%#*}")") ;;
           esac
         done
         (( ${#idx[@]} )) || { echo "  nothing to remove"; continue; }
         choose_many "Remove which? (one or more, e.g. 1 or 1 3) " "${items[@]}" "cancel"
         local -a del=() keep=()
         for x in "${CHOICES[@]}"; do if (( x < ${#idx[@]} )); then del+=("${idx[x]}"); fi; done
         for x in "${!SEC[@]}"; do [[ " ${del[*]} " == *" $x "* ]] || keep+=("${SEC[x]}"); done
         SEC=("${keep[@]}") ;;
      4) x=$(ask "Extra program arguments ('-' = none)" "$(sec_all args || echo -)")
         [[ $x == - ]] && x=""; sec_set args "$x" ;;
      5) x=$(ask "Env variables to pass in, e.g. API keys ('-' = none)" "$(sec_all env-pass || echo -)")
         [[ $x == - ]] && x=""
         if [[ -n $x && ! $x =~ ^[A-Za-z_][A-Za-z0-9_]*([[:space:]]+[A-Za-z_][A-Za-z0-9_]*)*$ ]]; then
           echo "  variable NAMES only, space-separated (e.g. ANTHROPIC_API_KEY OPENAI_API_KEY)"; continue
         fi
         sec_set env-pass "$x" ;;
      6) x=$(sec_all aisup) || { conf_global "$TOOLS" aisup; x=$REPLY; }
         if ask_yn "Ask before it runs unknown programs (aisup)?" "$([[ $x == yes ]] && echo y || echo n)"
         then sec_set aisup yes; else sec_set aisup no; fi ;;
      7) local others
         others=$(other_tools "$name")
         if [[ -z ${others// /} ]]; then echo "  you have no other sandboxed tools"; continue; fi
         echo "Your other sandboxed tools: $others"
         x=$(ask "Tools it may run, with their files ('-' = none)" "$(sec_all runs || echo -)")
         [[ $x == - ]] && x=""; x=${x//,/ }
         runs_ok "$x" "$others" || continue
         sec_set runs "$(trim "$x")" ;;
      8|9) if (( CHOICE_I == 8 )); then key=policy l=$P_POLICY_FILE; else key=secrets l=$P_SECRETS_CONF; fi
         x=$(ask "File in $(_show "$CONF") for its $key, used INSTEAD of the shared $l ('-' = the shared one)" \
                 "$(sec_all "$key" || echo "$key-$name.conf")")
         if [[ $x == - ]]; then sec_set "$key" ""; continue; fi
         if ! p=$(conf_ref "$x"); then
           [[ $p == *"no such file"* ]] || { echo "  $p"; continue; }
           ask_yn "  $x does not exist: create it from the shared $l?" y || continue
           p=$CONF/$x
           act_mkdir "$(dirname "$p")" 700
           if [[ -f $CONF/$l ]]; then act_write "$p" 600 < "$CONF/$l"
           else secrets_conf_template "$([[ $(readlink -m -- "$(installed_lib)") == "$SECRETS_ROOT_LIB" ]] && echo user-root || echo user)" | act_write "$p" 600; fi
           echo "  created $(_show "$p"): edit it, it applies from the next start"
         fi
         sec_set "$key" "$x" ;;
      10) choose "Network: " "private (internet, not your localhost)" "host (your network, with every localhost service)" "none (no network)"
         case $CHOICE_I in 0) sec_set net private ;; 1) sec_set net host ;; *) sec_set net none ;; esac ;;
      11) x=$(ask "Ports of YOUR localhost it may use, e.g. 5432 ('-' = none)" "$(sec_all host-ports || echo -)")
         [[ $x == - ]] && x=""; read -ra items <<<"${x//,/ }"; sec_set host-ports "${items[*]}"
         x=$(ask "Its ports you can open on localhost, e.g. 3000 ('-' = none)" "$(sec_all open-ports || echo -)")
         [[ $x == - ]] && x=""; read -ra items <<<"${x//,/ }"; sec_set open-ports "${items[*]}" ;;
      12|13) if (( CHOICE_I == 12 )); then key=mic; else key=speaker; fi
         choose "$key: " "no" "ask (a dialog when it starts to use it)" "yes (always allowed)"
         case $CHOICE_I in 0) sec_set "$key" no ;; 1) sec_set "$key" ask ;; *) sec_set "$key" yes ;; esac ;;
      14) choose "Show it its own settings, read-only, at $P_INSIDE_CONFIG (\$AI_SANDBOX_CONFIG)? " \
           "no" "yes (a summary: env-set values, policy and secrets rules are not shown)"
         if (( CHOICE_I == 0 )); then sec_set show-config no; else sec_set show-config yes; fi ;;
      15) if [[ "${SEC[*]}" == "${before[*]}" && ${#SEC[@]} == "${#before[@]}" ]]; then
           echo "nothing changed"; return 0
         fi
         tmp=$(mktemp)
         printf '%s\n' "${SEC[@]}" > "$tmp"
         # same check as at every start
         if ! conf_load "$TOOLS" "$name" "$tmp"; then rm -f "$tmp"; echo "  refused (see above): change it and save again"; continue; fi
         echo
         diff -u --label "before" --label "after" <(printf '%s\n' "${before[@]}") "$tmp" | tail -n +3 || true
         echo
         if ! ask_yn "Save this to $(_show "$tfile")?" y; then rm -f "$tmp"; continue; fi
         save_tool "$name" "$tmp" || { rm -f "$tmp"; die "could not write $tfile"; }
         rm -f "$tmp"
         echo "saved [$name] (undo: $P_UNDO last). It applies from the next start of '$name'."
         return 0 ;;
      *) echo "nothing saved"; return 0 ;;
    esac
  done
}

# update secrets: as root /etc/ai-sandbox/secrets.conf (deny | allow);
# as you ~/.config/ai-sandbox/secrets.conf (root install: deny only)
update_secrets() {
  local file words mode kind lib x p tmp l i
  if (( EUID == 0 )); then
    file=$SECRETS_CONF words="deny allow" mode=644 kind=etc
    act_mkdir "$(dirname "$file")" 755
  else
    need_installed
    ensure_conf "$CONF" "$(installed_lib)"
    file=$SECRETS_USER_CONF mode=600 words="deny allow" kind=user
    if [[ $(readlink -m -- "$(installed_lib)") == "$SECRETS_ROOT_LIB" ]]; then words=deny kind=user-root; fi
  fi
  ensure_secrets_conf "$file" "$kind" "$mode"
  lib=$(installed_lib)
  local -a LINES=() before=() builtin=() rules=() ri=() items=()
  mapfile -t LINES < "$file"
  before=("${LINES[@]}")
  SECRETS=()
  secrets_parse "$lib/$P_SECRETS_LIST" deny || die "fix $lib/$P_SECRETS_LIST first"
  for p in "${SECRETS[@]}"; do builtin+=("$(_show "$p")"); done

  while :; do
    rules=() ri=()
    for i in "${!LINES[@]}"; do
      l=$(trim "${LINES[i]%%#*}")
      [[ -z $l ]] || { rules+=("$l"); ri+=("$i"); }
    done
    echo
    echo "$(_show "$file")  (${#builtin[@]} built-in entries in $(_show "$lib/$P_SECRETS_LIST"))"
    if (( ${#rules[@]} )); then printf '    %s\n' "${rules[@]}"; else echo "    (no rules of your own yet)"; fi
    echo
    items=("hide a path from every tool (deny)")
    if [[ $words == *allow* ]]; then items+=("un-hide a built-in entry (allow)"); else items+=("(allow: only root can, in $SECRETS_CONF)"); fi
    items+=("remove a rule" "show the built-in list" "save" "quit without saving")
    choose "Change what? " "${items[@]}"
    case $CHOICE_I in
      0) x=$(ask "Path to hide (~/... or /..., '-' = cancel)" "-")
         [[ $x != - ]] || continue
         p=$(expand_home "$x")
         if [[ $p != /* || $p == / ]]; then echo "  use a full path (or ~/...)"; continue; fi
         x="deny $(_show "$(readlink -m -- "$p")")"
         if [[ " ${rules[*]} " == *" $x "* ]]; then echo "  already there"; continue; fi
         LINES+=("$x") ;;
      1) [[ $words == *allow* ]] || { echo "  your file may only ADD secrets: ask root to put 'allow PATH' in $SECRETS_CONF"; continue; }
         echo "Built-in entries (exact path only):"
         choose "Un-hide which? " "${builtin[@]}" "cancel"
         (( CHOICE_I < ${#builtin[@]} )) || continue
         x="allow ${builtin[CHOICE_I]}"
         echo "  warning: every tool may then be given ${builtin[CHOICE_I]} (it is a known secret location)"
         ask_yn "  Un-hide it?" n || continue
         LINES+=("$x") ;;
      2) (( ${#rules[@]} )) || { echo "  no rules to remove"; continue; }
         choose_many "Remove which? (one or more, e.g. 1 or 1 3) " "${rules[@]}" "cancel"
         local -a del=() keep=()
         for x in "${CHOICES[@]}"; do if (( x < ${#ri[@]} )); then del+=("${ri[x]}"); fi; done
         for x in "${!LINES[@]}"; do [[ " ${del[*]} " == *" $x "* ]] || keep+=("${LINES[x]}"); done
         LINES=("${keep[@]}") ;;
      3) printf '    %s\n' "${builtin[@]}" ;;
      4) if [[ "${LINES[*]}" == "${before[*]}" && ${#LINES[@]} == "${#before[@]}" ]]; then
           echo "nothing changed"; return 0
         fi
         tmp=$(mktemp)
         printf '%s\n' "${LINES[@]}" > "$tmp"
         # a line it doesn't understand would stop EVERY tool: check first
         if ! ( SECRETS=(); secrets_parse "$tmp" "$words" ); then rm -f "$tmp"; echo "  refused (see above)"; continue; fi
         echo
         diff -u --label "before" --label "after" "$file" "$tmp" | tail -n +3 || true
         echo
         if ! ask_yn "Save this to $(_show "$file")?" y; then rm -f "$tmp"; continue; fi
         act_write "$file" "$mode" < "$tmp" || { rm -f "$tmp"; die "could not write $file"; }
         rm -f "$tmp"
         if ( secrets_load "$lib" ) >/dev/null; then
           echo "saved (undo: $P_UNDO last). It applies from the next start of each tool."
         else
           warn "saved, but the secrets rules don't load now, so NO tool starts. Undo: $P_UNDO last"
         fi
         return 0 ;;
      *) echo "nothing saved"; return 0 ;;
    esac
  done
}

cmd_update() {
  local name=${1:-}
  if [[ $name == secrets ]]; then update_secrets; return; fi
  (( EUID != 0 )) || die "as root only:  $P_ADMIN update secrets   ($SECRETS_CONF). Tools are per user: run update as the user."
  need_installed
  ensure_conf "$CONF" "$(installed_lib)"
  if [[ -z $name ]]; then
    local -a names=()
    mapfile -t names < <(conf_tools "$TOOLS" | grep -vxF "$P_TEST_PROFILE" || true)
    echo "What do you want to change?"
    choose "Pick one: " "${names[@]}" "secrets rules (paths no tool may ever see)" "cancel"
    if   (( CHOICE_I <  ${#names[@]} )); then name=${names[CHOICE_I]}
    elif (( CHOICE_I == ${#names[@]} )); then update_secrets; return
    else echo "cancelled"; return 0; fi
  fi
  update_tool "$name"
}

# -----------------------------------------------------------------------------
act_begin "$P_ADMIN $*"
trap shared_hints_flush EXIT      # "PATH is shared with [a,b]" hints: the last lines
case "${1:-}" in
  install)   cmd_install ;;   # internal: what install.sh runs (source folder only)
  uninstall) shift; cmd_uninstall "${1:-}" ;;
  add)       shift; cmd_add "${1:-}" ;;
  remove)    shift; cmd_remove "${1:-}" ;;
  update)    shift; cmd_update "${1:-}" ;;
  list)      cmd_list ;;
  check)     cmd_check ;;
  verify)    shift; cmd_verify "${1:-}" ;;   # internal: the shell hook, at every shell start
  _complete) conf_tools "$TOOLS" | grep -vxF "$P_TEST_PROFILE" || true ;;   # internal: zsh completion
  *) awk 'NR > 2 && /^# =+$/ { exit } NR > 2' "$0" | sed 's/^# \{0,1\}//'; exit 1 ;;
esac
