#!/usr/bin/env bash
# =============================================================================
# ai-sandbox-admin — manage YOUR sandboxed AI tools
#
# Installed by:  bash install.sh   (in the source folder; as root preferred
#                -> /usr/local, root-owned; as a normal user -> ~/.local)
#
#   uninstall        remove the programs (as root: system; as user: yours)
#   update secrets   change the secrets rules from a menu (as root:
#                    /etc/ai-sandbox/secrets.conf; as you: your secrets.conf)
#
#   --- as your normal user; config: ~/.config/ai-sandbox/ ---
#   add [name]       interactive: search, pick, answer a few questions
#   update [name]    change a tool you added (project, folders, args, env,
#                    aisup, runs) from a menu: no need to edit tools.conf
#   remove <name>    take a tool out of the sandbox (its data is kept)
#   remove --all     put every real program back (config kept)
#   list             every tool, what it may see, and its status (boxed,
#                    not-synced, replaced, orphan, missing, removed); then
#                    offers to wrap what isn't — run it after editing tools.conf
#   check            test the sandbox walls from the current directory
#
# Tools replaced by an update are re-wrapped at every shell start (shell hook).
# Every change is logged (root: /var/lib/ai-sandbox/actions.log, user:
# ~/.local/state/ai-sandbox/actions.log) with a backup of anything it
# overwrites or deletes. Reverse it with:  ai-sandbox-undo   (then: last | <RUN> | all)
#
# How a tool is sandboxed: the real program <dir>/<tool> is moved to
# <dir>/<prefix><tool> and a tiny wrapper takes its place:
#     exec /usr/local/bin/ai-sandbox run <tool> "$@"
# So every caller (terminal, menu launcher, IDE, script, absolute path)
# gets the sandbox. No extra bin folder, no PATH tricks.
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
# left over from the old PATH-wrapper design; only cleaned up now
OLD_WRAP=$P_LEGACY_DATA/bin
OLD_DBACK=$P_LEGACY_DATA/desktop-backup
APPS=$P_DESKTOP_USER
MARK="# $P_HOOK_MARK"                 # rc-file marker (kept for uninstall)

# which install is active (root install wins: it is the preferred one)
runner()        { if [[ -x $SYS_BIN/$P_NAME ]]; then echo "$SYS_BIN/$P_NAME"
                  elif [[ -x $USR_BIN/$P_NAME ]]; then echo "$USR_BIN/$P_NAME"
                  else return 1; fi; }
installed_lib() { if [[ -x $SYS_BIN/$P_NAME ]]; then echo "$SYS_LIB"
                  elif [[ -x $USR_BIN/$P_NAME ]]; then echo "$USR_LIB"
                  else echo "$SRC"; fi; }

# deprecated OLD NEW -> warn; the old form still works until it is removed
deprecated() { echo "$P_ADMIN: '$1' is deprecated and will be removed in a future version; use: $2" >&2; }

need_user() {
  [[ $EUID -ne 0 ]] || die "run this as your normal user: the config is per user ($(tildify "$CONF"))"
}

# -----------------------------------------------------------------------------
# small interactive helpers (always read the keyboard, even inside loops)
# -----------------------------------------------------------------------------
ask() {        # ask "question" "default"  -> prints the answer
  local a
  printf '%s [%s]: ' "$1" "$2" >/dev/tty; tty_read a
  printf '%s' "${a:-$2}"
}
ask_yn() {     # ask_yn "question" y|n  -> exit status (no terminal = NO)
  local a hint="y/N"
  [[ $2 == y ]] && hint="Y/n"
  # check for a terminal first; don't silence read's stderr, it carries the prompt
  if ! { : </dev/tty; } 2>/dev/null; then echo "$1 -> no (no terminal)" >&2; return 1; fi
  printf '%s [%s] ' "$1" "$hint" >/dev/tty; tty_read a || { echo "$1 -> no (no input)" >&2; return 1; }
  a=${a:-$2}
  [[ $a == [yY]* ]]
}
choose() {     # choose "prompt" item...  -> CHOICE_I (0-based)
  local prompt=$1 i=1 item n
  shift
  for item in "$@"; do printf '  %2d) %s\n' "$i" "$item"; i=$((i + 1)); done
  while :; do
    printf '%s' "$prompt" >/dev/tty; tty_read n
    if [[ $n =~ ^[0-9]+$ ]] && (( n >= 1 && n <= $# )); then CHOICE_I=$((n - 1)); return 0; fi
    echo "  enter a number from 1 to $#"
  done
}

choose_many() {  # choose_many "prompt" item...  -> CHOICES (0-based), e.g. "1 4" or "1,4"
  local prompt=$1 i=1 item n x ok
  shift
  for item in "$@"; do printf '  %2d) %s\n' "$i" "$item"; i=$((i + 1)); done
  while :; do
    printf '%s' "$prompt" >/dev/tty; tty_read n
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
    if grep -qxF "$P_LEGACY_DESKTOP_TAG" "$f"; then continue; fi    # one of ours
    if grep -qiE "^(Name|Exec)=.*$1" "$f"; then echo "$f"; fi
  done; done
}

# DEPRECATED: only reachable through `ai-sandbox-admin search`
cmd_search() {
  local q=${1:-}
  [[ $q =~ ^[A-Za-z0-9._-]+$ ]] || die "usage: $P_ADMIN search <name>"
  echo "Programs:";       search_bins "$q"    | sed 's/^/  /'
  echo "Menu launchers:"; search_desktop "$q" | sed 's/^/  /'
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
# Undo: $P_ADMIN remove $1   (or: $P_ADMIN reset)
exec $3 run $via$1 "\$@"
EOF
}

# sudo_first  ->  get sudo NOW (before anything is changed), with a retry
# after a wrong password; false = no sudo, change nothing
sudo_first() {
  while :; do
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
  "$P_SUDO" -v || return 1                              # password now, or give up cleanly
  PRIV=("$P_SUDO")
}

# wrap_original NAME ORIG PRE RUNNER MODE [extra]
#   MODE ask   = ask before the first rename (sync)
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
    [[ $(cat "$orig") != "$want" ]] || { [[ $mode == quiet || ${OK_QUIET:-0} == 1 ]] || echo "ok:         $orig"; return 0; }
  elif [[ -e $orig || -L $orig ]]; then
    if [[ -e $pre || -L $pre ]]; then
      echo "re-wrap:    $orig was replaced (update?)"
    elif [[ $mode == quiet ]]; then
      return 0                                           # never wrapped yet: sync/add decide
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

# remove what the old PATH-wrapper design generated (bin dir + menu launchers)
legacy_cleanup() {
  local f b
  if [[ -d $OLD_WRAP ]]; then act_rm "$OLD_WRAP"; echo "removed:    $OLD_WRAP (old PATH wrappers)"; fi
  for f in "$APPS"/*.desktop; do
    [[ -f $f ]] && grep -qxF "$P_LEGACY_DESKTOP_TAG" "$f" || continue
    act_rm "$f"; echo "removed:    $f (old sandboxed launcher)"
    b="$OLD_DBACK/$(basename "$f")"
    if [[ -f $b ]]; then act_mv "$b" "$f"; echo "restored:   $f"; fi
  done
  if [[ -d $OLD_DBACK && -z $(ls -A "$OLD_DBACK") ]]; then act_rm "$OLD_DBACK"; fi
  update-desktop-database "$APPS" 2>/dev/null || true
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

cmd_sync() {
  need_user
  local run name i
  run=$(runner) || die "not installed yet: run  bash install.sh  in the source folder (as root preferred)"
  ensure_conf "$CONF" "$(installed_lib)"
  legacy_cleanup

  for name in $(conf_tools "$TOOLS"); do
    [[ $name != "$P_TEST_PROFILE" ]] || { warn "'$name' is reserved, skipped"; continue; }
    conf_load "$TOOLS" "$name" || die "fix [$name] in $TOOLS"
    if [[ -z $T_WRAPPED ]]; then
      warn "[$name] has no 'wrapped =' line, so nothing starts it sandboxed."
      warn "        set  exec = <dir>/$P_REAL_PREFIX<x>  +  wrapped = <dir>/<x>  (or: remove + add)"
      continue
    fi
    if (( ${#T_DESKTOP[@]} )); then
      warn "[$name] 'desktop =' is ignored now: launchers run $T_WRAPPED, which is the wrapper"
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
  echo "Config:  $(_show "$TOOLS")   (also $P_POLICY_FILE, $P_SECRETS_CONF there)"
  local inc; inc=$(conf_files "$TOOLS" | tail -n +2 | while IFS= read -r f; do printf ' %s' "$(basename "$f")"; done) || true
  [[ -z $inc ]] || echo "Includes:$inc"
  echo
  list_tools "$TOOLS"
  # offer to fix what can be fixed (as your user, once installed)
  (( LIST_TODO )) || return 0
  if (( EUID == 0 )) || ! runner >/dev/null; then return 0; fi
  echo
  if ask_yn "Wrap the $LIST_TODO not-synced/replaced tool(s) now?" y; then
    echo; SYNC_MODE=yes OK_QUIET=1 cmd_sync
  else
    echo "Nothing changed. They still run UNSANDBOXED."
  fi
}

cmd_check() {
  local run
  run=$(runner) || die "not installed yet: run  bash install.sh  in the source folder"
  AI_SANDBOX_BIN=$run exec bash "$(installed_lib)/$P_CHECK_SCRIPT"
}

cmd_reset() {
  need_user
  for_wrapped unwrap_original
  legacy_cleanup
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
# unhook RCFILE MARK -> the file without our block (MARK, the line after it,
# and the blank line add_hook put before it)
unhook() {
  awk -v m="$2" '{ L[NR] = $0 } END {
      for (i = 1; i <= NR; i++)
        if (L[i] == m) { if (i > 1 && L[i-1] == "") D[i-1] = 1; D[i] = 1; D[i+1] = 1; i++ }
      for (i = 1; i <= NR; i++) if (!(i in D)) print L[i]
    }' "$1"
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
  # stops anywhere, `<state>/ai-sandbox-undo all` reverses what it did. It
  # stays there after an uninstall too (and does the final `purge`).
  _act_init
  act_keep_undo "$SRC/$P_SRC_UNDO" "$SRC"
  echo "undo:       $(act_state_dir)/$P_UNDO all    (reverses this install, even if it stops half-way)"

  act_mkdir "$BIN" 755
  act_mkdir "$LIBDIR" 755
  install_script "$SRC/$P_SRC_LAUNCHER" "$BIN/$P_NAME"  LIB_DIR "$LIBDIR"
  install_script "$SRC/$P_SRC_ADMIN"    "$BIN/$P_ADMIN" LIB_DIR "$LIBDIR"
  install_script "$SRC/$P_SRC_UNDO"     "$BIN/$P_UNDO"  LIB_DIR "$LIBDIR"
  local -a files
  read -ra files <<<"$P_INSTALL_FILES"
  for f in "${files[@]}"; do
    if [[ $f == "$P_HOOK_SCRIPT" ]]; then   # the hook calls the installed admin by its full path
      act_write "$LIBDIR/$f" 644 < <(sed "s|^ADMIN=\"\"|ADMIN='$BIN/$P_ADMIN'|" "$SRC/$f")
    else
      act_install "$SRC/$f" "$LIBDIR/$f" 644      # tools/policy.conf = defaults for new users
    fi
  done
  echo "programs:   $BIN/$P_NAME, $BIN/$P_ADMIN, $BIN/$P_UNDO, $LIBDIR/"
  if (( EUID == 0 )); then      # the admin's own secrets rules (each user's: see sync)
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

  for rc in "${RCS[@]}"; do add_hook "$rc" "$LIBDIR/$P_HOOK_SCRIPT"; done

  echo
  if (( EUID == 0 )); then
    echo "Done. Each user now runs once, as themselves:   $P_ADMIN list"
    echo "(that creates $(tildify "$CONF")/ and wraps their tools)."
  else
    cmd_sync
    echo "Done."
  fi
}

cmd_uninstall() {
  local rc
  pick_mode
  if (( EUID == 0 )); then
    echo "Removing the system install. Users should first run:  $P_ADMIN remove --all"
    echo "(otherwise their wrapped tools point to a missing $P_NAME and won't start)."
    ask_yn "Continue?" n || return 0
  else
    [[ -x $USR_BIN/$P_NAME ]] || [[ ! -x $SYS_BIN/$P_NAME ]] \
      || die "this is a system install: root removes it. To stop using it yourself: $P_ADMIN remove --all"
    for_wrapped unwrap_original
    legacy_cleanup
    act_rm "$P_LEGACY_DATA"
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

  if (( EUID != 0 )); then
    if ask_yn "Also delete your config in $CONF?" n; then act_rm "$CONF"; else echo "kept:       $CONF"; fi
  fi
  act_rm "$BIN/$P_ADMIN"
  echo "Uninstalled. The tools' own data (their folders in your home) is untouched."
  echo "Changed your mind?  $(act_state_dir)/$P_UNDO last"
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

cmd_add() {
  need_user
  runner >/dev/null || die "not installed yet: run  bash install.sh  in the source folder (as root preferred)"
  ensure_conf "$CONF" "$(installed_lib)"
  local q=${1:-}
  if [[ -z $q ]]; then printf 'AI tool to search for (e.g. claude, cursor, aider): ' >/dev/tty; tty_read q; fi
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
  labels+=("type a path by hand" "cancel")
  echo
  choose_many "Which program(s) belong to the AI tool? (one or more, e.g. 1 or 1 3; main one first) " "${labels[@]}"

  for i in "${CHOICES[@]}"; do
    if   (( i <  ${#bins[@]} )); then picks+=("${bins[i]}")
    elif (( i == ${#bins[@]} )); then
      printf 'Full path(s), separated by spaces: ' >/dev/tty; tty_read x
      read -ra x <<<"$x"; picks+=("${x[@]}")
    else echo "cancelled"; return 0
    fi
  done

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
  local def name type guess=cli proj_def=cwd project
  def=$(basename "$exe" | tr 'A-Z' 'a-z' | sed 's/\.appimage$//; s/[^a-z0-9_-]/-/g')
  name=$(ask "Profile name (its [section] in $P_TOOLS_FILE)" "$def")
  [[ $name =~ ^[A-Za-z0-9_-]+$ && $name != "$P_TEST_PROFILE" && $name != secrets ]] \
    || die "bad name '$name' ($P_TEST_PROFILE and secrets are reserved)"
  if conf_tools "$TOOLS" | grep -qx -- "$name"; then die "'$name' already exists (remove it first)"; fi

  if (( ${#apps[@]} )) || [[ $electron == yes ]]; then guess=gui; fi
  type=$(ask "Type: cli (terminal) or gui (window)" "$guess")
  [[ $type == cli || $type == gui ]] || die "type must be cli or gui"

  if [[ $type == gui ]]; then proj_def="~/Workspace"; fi
  project=$(ask "Folder it may write (cwd = where it is started)" "$proj_def")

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
  if ask_yn "Ask before it runs unknown programs (aisup)?" n; then aisup=yes; fi
  # other sandboxed tools it starts (vscode -> copilot, a CLI -> a GUI app):
  # they run inside its sandbox, which then also gets their files
  local runs="-" others b ok
  others=$(conf_tools "$TOOLS" | grep -vx -e "$name" -e "$P_TEST_PROFILE" | tr '\n' ' ') || true
  if [[ -n ${others// /} ]]; then
    echo "Your other sandboxed tools: $others"
    while :; do
      runs=$(ask "Tools it may run, with their files ('-' = none)" "-")
      [[ $runs == - ]] && break
      runs=${runs//,/ } ok=yes
      for b in $runs; do
        if [[ " $others " != *" $b "* ]]; then echo "  no [$b] in $TOOLS"; ok=no; fi
      done
      [[ $ok == no ]] || break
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
    printf '\n[%s]\n' "$name"
    printf '# added by %s on %s\n' "$P_ADMIN" "$(date +%F)"
    for i in "${!exes[@]}"; do
      if (( i == 1 )); then printf '# more programs of this tool (exec/wrapped pairs, in order)\n'; fi
      printf 'exec = %s\n'    "$(tildify "${pres[i]}")"   # the real program, renamed
      printf 'wrapped = %s\n' "$(tildify "${exes[i]}")"   # the original path, now the wrapper
    done
    [[ -z $newest ]] || printf 'exec-newest = %s\n' "$newest"   # always run the newest version
    printf 'type = %s\n' "$type"
    printf 'project = %s\n' "$project"
    for x in "${rw[@]}";     do printf 'rw = %s\n' "$x"; done
    for x in "${rwfile[@]}"; do printf 'rw-file = %s\n' "$x"; done
    for x in "${ro[@]}";     do printf 'ro = %s\n' "$x"; done
    [[ $args == - ]] || printf 'args = %s\n' "$args"
    [[ $envs == - ]] || printf 'env-pass = %s\n' "$envs"
    for x in "${allow[@]}";  do printf 'exec-allow = %s\n' "$x"; done
    [[ $runs == - ]] || printf 'runs = %s\n' "$runs"
    printf 'aisup = %s\n' "$aisup"
  )
  echo
  echo "This will be added to $TOOLS:"
  echo "$section"
  echo
  # same checks as at every start; shared files only give a hint
  local tmp; tmp=$(mktemp)
  { cat "$TOOLS"; printf '%s\n' "$section"; } > "$tmp"
  if ! conf_load "$tmp" "$name"; then rm -f "$tmp"; die "[$name] refused (see above) — nothing saved"; fi
  rm -f "$tmp"
  ask_yn "Save?" y || { echo "nothing saved"; return 0; }
  # a folder you can't write needs sudo for the move: ask for it BEFORE
  # saving, so a wrong password leaves nothing half done
  local need_sudo=no
  for x in "${exes[@]}"; do if [[ ! -w $(dirname "$x") ]]; then need_sudo=yes; fi; done
  if [[ $need_sudo == yes ]]; then
    echo "$P_SUDO is needed to move the program(s):"
    sudo_first || { echo "no $P_SUDO — nothing saved, nothing moved"; return 1; }
  fi
  act_write "$TOOLS" keep < <(cat "$TOOLS"; printf '%s\n' "$section")
  for i in "${!exes[@]}"; do
    if (( i == 0 )); then wrap_original "$name" "${exes[i]}" "${pres[i]}" "$(runner)" yes
    else wrap_original "$name" "${exes[i]}" "${pres[i]}" "$(runner)" yes extra; fi
  done
  # say what really happened (a move can still fail, e.g. sudo timed out)
  local -a bad=()
  for x in "${exes[@]}"; do is_wrapper "$x" || bad+=("$x"); done
  if (( ${#bad[@]} )); then
    warn "[$name] saved in $TOOLS, but NOT wrapped yet: ${bad[*]} still run(s) UNSANDBOXED"
    warn "        finish it with:  $P_ADMIN list     (or undo: $P_ADMIN remove $name)"
    return 1
  fi
  echo "Done. ${exes[*]} now start(s) sandboxed, from anywhere."
}

cmd_remove() {
  need_user
  local name=${1:-}
  if [[ $name == --all ]]; then cmd_reset; return; fi
  if [[ -z $name ]]; then list_tools "$TOOLS"; printf 'Tool to remove: ' >/dev/tty; tty_read name; fi
  conf_tools "$TOOLS" | grep -qx -- "$name" || die "'$name' is not configured"
  # rename mode: put the real program back first
  conf_load "$TOOLS" "$name" || true
  local i tf
  tf=$(conf_file_of "$TOOLS" "$name"); [[ -n $tf ]] || tf=$TOOLS   # tools.conf or an include
  for i in "${!T_WRAPS[@]}"; do unwrap_original "$name" "${T_WRAPS[i]}" "${T_EXECS[i]}"; done
  # keep every line except those from "[name]" up to the next "[section]"
  act_write "$tf" keep < <(awk -v sec="[$name]" '
    { t = $0; gsub(/^[ \t]+|[ \t]+$/, "", t) }
    t ~ /^\[.*\]$/ { skip = (t == sec) }
    !skip
  ' "$tf")
  echo "removed [$name] from $(_show "$tf") (undo: $P_UNDO last)"
  [[ -z $T_POLICY$T_SECRETS ]] || echo "Its own files are kept: ${T_POLICY:+$(_show "$T_POLICY") }${T_SECRETS:+$(_show "$T_SECRETS")}"
  echo "Its data is untouched; '$name' now runs unsandboxed again."
}

# -----------------------------------------------------------------------------
# update: change a tool you already added, or the secrets rules, from a menu
# (no hand-editing; same checks as add; logged, so ai-sandbox-undo reverses it)
# -----------------------------------------------------------------------------
# SEC = the lines of the [section] being edited (header excluded, comments kept)
sec_key() { local l; l=$(trim "${1%%#*}"); if [[ $l == *=* ]]; then trim "${l%%=*}"; fi; }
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

update_tool() {
  local name=$1 s e l x p ans key tmp TF
  conf_tools "$TOOLS" | grep -qx -- "$name" || die "'$name' is not configured (add it with: $P_ADMIN add)"
  TF=$(conf_file_of "$TOOLS" "$name"); [[ -n $TF ]] || TF=$TOOLS   # tools.conf or an include
  read -r s e < <(sec_bounds "$TF" "$name")
  local -a SEC=() before=() idx=() items=()
  mapfile -t SEC < <(sed -n "$((s + 1)),${e}p" "$TF")
  before=("${SEC[@]}")
  secrets_load "$(installed_lib)"

  while :; do
    echo
    echo "[$name] now:"
    sec_show
    echo
    choose "Change what? " \
      "project: folder it may write      (now: $(sec_all project || echo cwd))" \
      "type: cli or gui                  (now: $(sec_all type || echo cli))" \
      "add a folder or file it may see   (rw / ro / rw-file)" \
      "remove a setting                  (a path, env-set, exec-allow, ...)" \
      "program arguments                 (now: $(sec_all args || echo -))" \
      "env variables passed in           (now: $(sec_all env-pass || echo -))" \
      "aisup: ask before unknown programs (now: $(sec_all aisup || echo no))" \
      "other sandboxed tools it may run  (now: $(sec_all runs || echo -))" \
      "its own policy file               (now: $(sec_all policy || echo "$P_POLICY_FILE, the shared one"))" \
      "its own secrets file              (now: $(sec_all secrets || echo "$P_SECRETS_CONF, the shared one"))" \
      "save" \
      "quit without saving"
    case $CHOICE_I in
      0) x=$(ask "Folder it may write (cwd = where it is started)" "$(sec_all project || echo cwd)")
         if [[ $x != cwd ]]; then
           p=$(readlink -m -- "$(expand_home "$x")")
           if [[ $p != /* ]]; then echo "  use cwd, a full path or ~/..."; continue; fi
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
             ''|exec|wrapped|exec-newest) ;;   # the programs: change those with remove + add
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
      6) if ask_yn "Ask before it runs unknown programs (aisup)?" "$([[ $(sec_all aisup) == yes ]] && echo y || echo n)"
         then sec_set aisup yes; else sec_set aisup no; fi ;;
      7) local others ok=yes b
         others=$(conf_tools "$TOOLS" | grep -vx -e "$name" -e "$P_TEST_PROFILE" | tr '\n' ' ') || true
         if [[ -z ${others// /} ]]; then echo "  you have no other sandboxed tools"; continue; fi
         echo "Your other sandboxed tools: $others"
         x=$(ask "Tools it may run, with their files ('-' = none)" "$(sec_all runs || echo -)")
         [[ $x == - ]] && x=""; x=${x//,/ }
         for b in $x; do
           if [[ " $others " != *" $b "* ]]; then echo "  no [$b] in $(_show "$TOOLS")"; ok=no; fi
         done
         [[ $ok == yes ]] || continue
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
      10) if [[ "${SEC[*]}" == "${before[*]}" && ${#SEC[@]} == "${#before[@]}" ]]; then
           echo "nothing changed"; return 0
         fi
         tmp=$(mktemp)
         { head -n "$s" "$TF"; printf '%s\n' "${SEC[@]}"; tail -n +"$((e + 1))" "$TF"; } > "$tmp"
         # same check as at every start
         if ! conf_load "$tmp" "$name"; then rm -f "$tmp"; echo "  refused (see above): change it and save again"; continue; fi
         echo
         diff -u --label "before" --label "after" "$TF" "$tmp" | tail -n +3 || true
         echo
         if ! ask_yn "Save this to $(_show "$TF")?" y; then rm -f "$tmp"; continue; fi
         act_write "$TF" keep < "$tmp" || { rm -f "$tmp"; die "could not write $TF"; }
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
    runner >/dev/null || die "not installed yet: run  bash install.sh  in the source folder (as root preferred)"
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
  runner >/dev/null || die "not installed yet: run  bash install.sh  in the source folder (as root preferred)"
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
  uninstall) cmd_uninstall ;;
  add)       shift; cmd_add "${1:-}" ;;
  remove)    shift; cmd_remove "${1:-}" ;;
  update)    shift; cmd_update "${1:-}" ;;
  list)      cmd_list ;;
  check)     cmd_check ;;
  # internal, not for users: the shell hook calls `verify -q` at every shell start
  verify)    shift; cmd_verify "${1:-}" ;;
  # --- DEPRECATED: still work, will be removed in a future version ---
  # (`reset` is named in the comment of wrappers made so far; keep it until
  #  those are gone or the wrapper text is changed)
  sync)      deprecated sync "$P_ADMIN list"; cmd_sync ;;
  reset)     deprecated reset "$P_ADMIN remove --all"; cmd_reset ;;
  search)    deprecated search "$P_ADMIN add (it searches first)"; shift; cmd_search "${1:-}" ;;
  # ------------------------------------------------------------------
  *) awk 'NR > 2 && /^# =+$/ { exit } NR > 2' "$0" | sed 's/^# \{0,1\}//'; exit 1 ;;
esac
