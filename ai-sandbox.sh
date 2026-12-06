#!/usr/bin/env bash
# =============================================================================
# ai-sandbox — run an AI tool inside bubblewrap, as your tools.conf says
#
#   ai-sandbox <tool> [args...]   You rarely type this: the wrapper at the
#                                 tool's original path runs `ai-sandbox run
#                                 [--via ORIG] <tool>`, so every caller is sandboxed.
#                                 A tool with `run = COMMAND` (not installed,
#                                 no wrapper) is started only this way.
#   Manage tools with: ai-sandbox-admin
#
# Config: ~/.config/ai-sandbox/ (never visible inside).
# Knobs: AI_PROJECT=/dir  AISUP=1  AI_NEW_SESSION=0  AI_DEBUG=1  (see README)
# =============================================================================
set -euo pipefail

SELF="$(readlink -f "${BASH_SOURCE[0]}")"
HERE="$(dirname "$SELF")"
LIB_DIR=""      # written by install: the installed lib folder (empty = source folder)
LIB=${LIB_DIR:-$HERE}
# shellcheck source=lib.sh
source "$LIB/lib.sh"      # also loads paths.conf: every name and folder (P_*)
# A refused start: on stderr, in the error log, and as a dialog when there is
# no terminal to see it (a tool started from the menu would just not open).
die() {
  echo "$P_NAME: $*" >&2
  err_log "$*"
  if [[ ! -t 2 && -n ${WAYLAND_DISPLAY:-}${DISPLAY:-} ]] && command -v "$P_DIALOG" >/dev/null; then
    "$P_DIALOG" --error --title "$P_ERROR_TITLE" --text "$*" 2>/dev/null || true
  fi
  exit 1
}
CONF_CACHE=1   # the launcher never writes the config: read it once
CONF_HINTS=0   # "shared with [x]" hints: add/list show them, not every start

CONF=$P_USER_CONF
TOOLS=$CONF/$P_TOOLS_FILE
POLICY=$CONF/$P_POLICY_FILE
read -ra INSIDE_PATH <<<"$P_INSIDE_PATH"

# =============================================================================
# 0. Already inside a sandbox? Then don't build another one.
# =============================================================================
# A sandboxed tool may call another sandboxed tool (e.g. claude runs `cursor`,
# whose wrapper in /usr/bin is visible inside). The caller is already behind
# the walls, so run the real program right here, in the CURRENT sandbox: it
# gets the caller's walls (never more than that), not its own tools.conf entry
# (which is invisible in here anyway). No second bwrap, no nested namespaces.
#
# "Inside" = the marker dir that only this launcher creates (/run is root-owned
# on the host, so nobody can fake it there) AND pid 1 is bwrap. An env var
# alone would not do: anything could set it on the host to skip the sandbox.
inside_sandbox() {
  [[ -d $P_INSIDE_MARKER && $(cat /proc/1/comm 2>/dev/null) == "$(basename "$P_BWRAP")" ]]
}
# real_of_wrapper FILE NAME  ->  the "Real program:" line of FILE, if FILE is
# a wrapper that runs NAME
real_of_wrapper() {
  local w=$1 name=$2 line
  is_wrapper "$w" || return 1
  line=$(grep -m1 '^exec ' "$w") || return 1
  [[ $line =~ \ run\ (--via\ \'[^\']*\'\ )?$name\ \"\$@\"$ ]] || return 1
  sed -n 's/^# Real program: //p' "$w" | head -n1
}
run_nested() {   # run_nested [--via ORIG] <tool> [args...]
  local via="" name w real="" d
  if [[ ${1:-} == --via ]]; then via=${2:-}; shift 2 || die "usage: $P_NAME [--via ORIG] <tool> [args...]"; fi
  name=${1:-}
  [[ $name =~ ^[A-Za-z0-9_-]+$ ]] || die "usage: $P_NAME <tool> [args...]"
  shift
  local outer=${AI_SANDBOX:-another tool}
  [[ $name != "$P_TEST_PROFILE" ]] || die "already inside the sandbox of [$outer]"
  # the wrapper that called us: --via names it; else look for it on PATH
  local -a cands=()
  if [[ -n $via ]]; then cands=("$via"); else
    local -a dirs=("${INSIDE_PATH[@]}")
    if [[ -n ${PATH:-} ]]; then IFS=: read -r -a dirs <<<"$PATH"; fi
    for d in "${dirs[@]}" "${INSIDE_PATH[@]}"; do cands+=("$d/$name"); done
  fi
  for w in "${cands[@]}"; do
    if real=$(real_of_wrapper "$w" "$name") && [[ -n $real ]]; then break; fi
    real=""
  done
  [[ -n $real ]] || die "[$name] is not available inside the sandbox of [$outer] (its wrapper isn't visible here)"
  [[ -f $real && -x $real ]] && ! is_wrapper "$real" \
    || die "[$name] is not available inside the sandbox of [$outer] (real program $real isn't visible here)"
  if [[ ${AI_DEBUG:-0} == 1 ]]; then echo "$P_NAME: inside [$outer], running $real directly" >&2; fi
  exec "$real" "$@"
}
# `ai-sandbox run <tool>` (what wrappers call) == `ai-sandbox <tool>`
if [[ ${1:-} == run ]]; then shift; fi
[[ -n ${1:-} && ${1:-} != -h && ${1:-} != --help ]] \
  || die "usage: $P_NAME <tool> [args...]   (manage tools: $P_ADMIN)"
if inside_sandbox; then run_nested "$@"; fi

# Log what this run creates on the host (folders/files it binds), so
# ai-sandbox-undo can remove them again. Nothing is logged if nothing is new.
act_begin "$P_NAME $*"

# First use: copy the default config into the user's home.
ensure_conf "$CONF" "$LIB"

# The config must be yours and writable by nobody else: tools.conf and
# policy.conf (a tool's own policy/secrets file: checked below).
conf_owned() {        # conf_owned FILE -> dies unless FILE is yours, mode <= 755
  local owner mode
  read -r owner mode < <(stat -L -c '%u %a' "$1") || die "missing $1"
  (( owner == UID && (8#$mode & 8#022) == 0 )) \
    || die "$1 must belong to you and not be group/world-writable (chmod 600 $1)"
}
for f in "$TOOLS" "$POLICY"; do conf_owned "$f"; done


# =============================================================================
# 1. Load the tool's description
# =============================================================================
VIA=""
if [[ ${1:-} == --via ]]; then VIA=${2:-}; shift 2 || die "usage: $P_NAME [--via ORIG] <tool> [args...]"; fi
NAME="${1:-}"
[[ $NAME =~ ^[A-Za-z0-9_-]+$ ]] || die "usage: $P_NAME <tool> [args...]"
shift

if [[ $NAME == "$P_TEST_PROFILE" ]]; then
  # built-in test profile: a shell with only the common rules (paths.conf)
  conf_load /dev/null "$NAME" || true
  for kv in $P_TEST_SETTINGS; do
    conf_set "${kv%%=*}" "${kv#*=}" || die "paths.conf test-settings: $kv: $REPLY"
  done
  if [[ -n ${AI_TEST_NET:-} ]]; then conf_set net "$AI_TEST_NET" || die "AI_TEST_NET: $REPLY"; fi   # check.sh
  if [[ -n ${AI_TEST_MIC:-} ]]; then conf_set mic "$AI_TEST_MIC" || die "AI_TEST_MIC: $REPLY"; fi
  if [[ -n ${AI_TEST_SPEAKER:-} ]]; then conf_set speaker "$AI_TEST_SPEAKER" || die "AI_TEST_SPEAKER: $REPLY"; fi
  T_EXEC=$P_INSIDE_SHELL
else
  rc=0; conf_load "$TOOLS" "$NAME" || rc=$?
  (( rc != 1 )) || die "'$NAME' is not in $(_show "$TOOLS") (add it: $P_ADMIN add $NAME)"
  (( rc == 0 )) || die "[$NAME] has config errors (above; also in $(_show "$P_USER_STATE/$P_ERROR_LOG"))"
  # its own file (tools.d/NAME.conf) and that folder: yours, private
  if [[ -n $T_FILE ]]; then conf_owned "$(dirname "$T_FILE")"; conf_owned "$T_FILE"; fi
fi

# a tool with several wrapped programs: run the one whose wrapper was called
if [[ -n $VIA ]]; then
  i=-1
  for j in "${!T_WRAPS[@]}"; do if [[ ${T_WRAPS[j]} == "$VIA" ]]; then i=$j; fi; done
  (( i >= 0 )) || die "[$NAME] '$VIA' is not one of its wrapped programs (see $P_TOOLS_FILE)"
  # exec-newest is about the main program only
  if (( i > 0 )); then T_EXEC=${T_EXECS[i]} T_WRAPPED=${T_WRAPS[i]} T_EXECNEWEST=""; fi
fi

if (( ! ${#T_RUN[@]} )); then
  [[ $T_EXEC == /* ]] || die "[$NAME] exec must be an absolute path or start with ~/"
fi

# its own exec rules (policy = FILE): used INSTEAD of policy.conf
if [[ -n $T_POLICY ]]; then conf_owned "$T_POLICY"; POLICY=$T_POLICY; fi

# runs = B C ...: this tool starts those sandboxed tools (vscode -> copilot,
# a CLI -> a GUI app). They run inside THIS sandbox (see section 3), so it
# also gets their files, env and exec rules, and the GUI parts (Wayland, GPU)
# if one of them is a gui tool. All of it goes through the same checks below.
RUNS_GUI=0
for b in "${T_RUNS[@]}"; do
  [[ $b != "$NAME" ]] || continue
  if ! got=$(conf_load "$TOOLS" "$b" && {
        printf 'type\t%s\n' "$T_TYPE"
        for x in "${T_RW[@]}";        do printf 'rw\t%s\n' "$x"; done
        for x in "${T_RWFILE[@]}";    do printf 'rw-file\t%s\n' "$x"; done
        for x in "${T_RO[@]}";        do printf 'ro\t%s\n' "$x"; done
        for x in "${T_ENVSET[@]}";    do printf 'env-set\t%s\n' "$x"; done
        for x in "${T_ENVPASS[@]}";   do printf 'env-pass\t%s\n' "$x"; done
        for x in "${T_HOSTPORTS[@]}"; do printf 'host-ports\t%s\n' "$x"; done
        for x in "${T_OPENPORTS[@]}"; do printf 'open-ports\t%s\n' "$x"; done
        for x in "${T_EXECALLOW[@]}"; do printf 'exec-allow\t%s\n' "$x"; done
        for x in "${T_SHARE[@]}";     do printf 'share\t%s\n' "$x"; done
        for x in "${T_SYNC[@]}";      do printf 'sync\t%s\n' "$x"; done; }); then
    die "[$NAME] runs = $b, but [$b] has config errors (above)"
  fi
  while IFS=$'\t' read -r k v; do
    case $k in
      type)       if [[ $v == gui ]]; then RUNS_GUI=1; fi ;;
      rw)         T_RW+=("$v") ;;
      rw-file)    T_RWFILE+=("$v") ;;
      ro)         T_RO+=("$v") ;;
      env-set)    T_ENVSET+=("$v") ;;
      env-pass)   T_ENVPASS+=("$v") ;;
      exec-allow) T_EXECALLOW+=("$v") ;;
      host-ports) T_HOSTPORTS+=("$v") ;;
      open-ports) T_OPENPORTS+=("$v") ;;
      share)      T_SHARE+=("$v") ;;
      sync)       T_SYNC+=("$v") ;;
    esac
  done <<<"$got"
done

# share / sync = desktop settings (items in paths.conf). Their files and env
# vars join ro / env-pass, so they go through the same secret checks below;
# the live part of a synced item (bus rules) is set up with the GUI parts.
SYNC_BUS=()
for w in "${T_SHARE[@]}" "${T_SYNC[@]}"; do
  share_parts "$w" || die "[$NAME] share/sync $w: $REPLY"
  T_RO+=("${SHARE_RO[@]}"); T_ENVPASS+=("${SHARE_ENV[@]}")
done
for w in "${T_SYNC[@]}"; do
  share_parts "$w" || die "[$NAME] sync $w: $REPLY"
  for x in "${SHARE_BUS[@]}"; do
    [[ " ${SYNC_BUS[*]} " == *" $x "* ]] || SYNC_BUS+=("$x")
  done
done
# exec-newest: run the newest version in a versions/ folder. Claude Code's
# updater (and others like it) leaves a non-symlink launcher alone and only
# drops new versions there, so the renamed <prefix><tool> link would go stale.
# run = COMMAND ...: a tool that is NOT installed (a source checkout, `npx x`,
# a test). Nothing is wrapped; only `ai-sandbox NAME` starts it. COMMAND is a
# full path or a name on YOUR PATH (looked up here, outside): that file, and
# for a script in your home its folder (an npm package: the whole package),
# are shown read-only inside; its folder also goes first on PATH there.
RUN_DIR=""
if (( ${#T_RUN[@]} )); then
  T_EXEC=${T_RUN[0]}
  if [[ $T_EXEC != /* ]]; then
    T_EXEC=$(type -P -- "$T_EXEC") || die "[$NAME] run = ${T_RUN[*]}: '${T_RUN[0]}' is not on your PATH"
  fi
  if is_wrapper "$T_EXEC"; then
    die "[$NAME] run = ${T_RUN[*]}: $T_EXEC is a sandbox wrapper; to run that tool, use its own name (or runs = <tool>)"
  fi
  r=$(readlink -f -- "$T_EXEC" 2>/dev/null) || r=""
  if [[ $r == "$HOME"/* && $(head -c 2 "$r" 2>/dev/null) == '#!' ]]; then
    RUN_DIR=$(dirname "$r")
    if [[ $r =~ ^(.*/node_modules/(@[^/]+/)?[^/]+)/ ]]; then RUN_DIR=${BASH_REMATCH[1]}; fi
  fi
  d=$(dirname "$T_EXEC")
  [[ " ${INSIDE_PATH[*]} " == *" $d "* ]] || INSIDE_PATH=("$d" "${INSIDE_PATH[@]}")
fi
REAL=""
if [[ -n $T_EXECNEWEST ]] && n=$(newest_of "$T_EXECNEWEST"); then
  REAL=$(readlink -f -- "$n")
fi
if [[ -z $REAL ]]; then REAL=$(readlink -f -- "$T_EXEC" 2>/dev/null) || REAL=""; fi
if [[ -z $REAL || ! -f $REAL || ! -x $REAL ]]; then
  if [[ -n $T_WRAPPED ]] && is_diverted "$T_WRAPPED"; then
    die "[$NAME] program not found: $T_EXEC — its Debian package was probably removed; clean up with: $P_ADMIN remove $NAME"
  fi
  die "[$NAME] program not found: $T_EXEC"
fi
if is_wrapper "$REAL"; then
  die "[$NAME] exec points at a sandbox wrapper (loop) — run: $P_ADMIN list"
fi

BWRAP="$(command -v "$P_BWRAP")" || die "bubblewrap ($P_BWRAP) is not installed"

# Electron "node mode": an Electron app's own CLI script (e.g. /usr/bin/cursor,
# which runs ELECTRON_RUN_AS_NODE=1 /usr/share/cursor/cursor cli.js "$@") calls
# the wrapped binary as plain Node. Keep that variable, skip the Electron-only
# `args`, and let the window that cli.js opens outlive cli.js (see section 4).
NODE_MODE=0
if [[ $T_TYPE == gui && -n ${ELECTRON_RUN_AS_NODE:-} ]]; then NODE_MODE=1; fi
ME="${USER:-$(id -un)}"
RT=$P_XDG_RUNTIME

# --- the project directory ---------------------------------------------------
if [[ -n ${AI_PROJECT:-} ]]; then PROJECT=$AI_PROJECT
elif [[ $T_PROJECT == cwd ]];  then PROJECT=$PWD
else PROJECT=$T_PROJECT
fi
p=$PROJECT
PROJECT=$(readlink -f -- "$p") && [[ -d $PROJECT ]] \
  || die "[$NAME] project folder $(_show "$p") does not exist (create it, or: $P_ADMIN update $NAME)"
read -ra refuse <<<"$P_REFUSE_PROJECT"
for d in "${refuse[@]}"; do
  [[ $PROJECT != "$d" ]] || die "refusing to expose '$PROJECT'; cd into a project directory first"
done
START="$PROJECT"
case "$PWD/" in "$PROJECT"/*) START="$PWD" ;; esac   # stay in a subdir if we are in one
# run = a script in your home: its folder, read-only (not your whole home;
# nothing to add if the project already holds it)
if [[ -n $RUN_DIR && $RUN_DIR != "$(readlink -f -- "$HOME")" ]]; then
  case "$RUN_DIR/" in "$PROJECT"/*) ;; *) T_RO+=("$RUN_DIR") ;; esac
fi

# --- never let a writable path expose the sandbox's own files ---------------
# (otherwise the tool could rewrite its rules, wrappers or your shell rc)
read -ra user_rc <<<"$P_USER_RC"
PROTECT=("$CONF" "$(act_state_dir)" "$P_USER_LIB"
         "$P_USER_BIN/$P_NAME" "$P_USER_BIN/$P_ADMIN" "$P_USER_BIN/$P_UNDO" "${user_rc[@]}")
if [[ -n $T_WRAPPED ]]; then PROTECT+=("$T_WRAPPED"); fi   # the wrapper at the original path
# every OTHER tool's wrapper too (rw = ~/.local/bin would let this tool
# overwrite them); a plain scan of tools.conf and every tool's file, so a
# tool with a config error is still protected
for f in "$TOOLS" "$(conf_tools_dir "$TOOLS")"/*.conf; do
  [[ -f $f ]] || continue
  conf_read "$f"
  while IFS= read -r w; do
    strip "${w%%#*}"; w=$REPLY
    [[ $w == wrapped*=* ]] || continue
    strip "${w#*=}"; home_of "$REPLY"; PROTECT+=("$REPLY")
  done <<<"$CONF_TEXT"
done
exposes() {            # exposes PATH -> prints the protected path it contains
  local w=$1 p
  for p in "${PROTECT[@]}"; do
    if [[ $p == "$w" || $p == "$w"/* ]]; then echo "$p"; return 0; fi
  done
  return 1
}
for w in "$PROJECT" "${T_RW[@]}" "${T_RWFILE[@]}"; do
  if p=$(exposes "$w"); then die "[$NAME] '$w' would be writable inside and contains $p — refusing"; fi
done

# --- never expose well-known secrets, whatever tools.conf says ---------------
# The list is <lib>/<secrets-list> (root-owned in a root install, never visible inside).
secrets_load "$LIB" "$T_SECRETS"   # built-in list + the admin's + yours (or the tool's own), or die
for w in "$PROJECT" "${T_RW[@]}" "${T_RWFILE[@]}" "${T_RO[@]}"; do
  if s=$(touches_secret "$w"); then die "[$NAME] '$w' would expose $s inside the sandbox — refusing"; fi
done

# --- helpers -----------------------------------------------------------------
ARGS=()
add()       { ARGS+=("$@"); }
bind_dir()  { act_mkdir "$1"; add --bind "$1" "$1"; }         # create on host if missing
bind_file() { [[ -e $1 ]] || act_write "$1" 600 </dev/null; add --bind "$1" "$1"; }
pass_env()  { local v; for v in "$@"; do if [[ -n ${!v:-} ]]; then add --setenv "$v" "${!v}"; fi; done; }

# =============================================================================
# 2. Common rules (every tool)
# =============================================================================
# New namespaces for everything. The network too, unless net = host; with
# net = private, --share-net shares the private network that net_private
# (below) puts the launcher's child in, not the host's. bwrap sets
# no_new_privs: nothing inside can gain privileges (sudo/setuid stop working)
# or load a looser seccomp filter.
if [[ -z $T_NET ]]; then
  T_NET=$P_NET_UNSET
  warn "[$NAME] has no 'net': using $T_NET — it can reach every service on your localhost. Add 'net = private' above the first [section] of $(_show "$TOOLS")"
fi
add --unshare-all
if [[ $T_NET != none ]]; then add --share-net; fi
# launcher dies -> sandbox dies. Not in Electron node mode: there the launcher
# returns when the CLI part ends, and the sandbox lives on while its window does.
if [[ $NODE_MODE == 0 ]]; then add --die-with-parent; fi
add --cap-drop ALL

# Own session: blocks TIOCSTI (a program typing commands into your real
# terminal). Cost: CLI tools don't see terminal resizes. With aisup on,
# seccomp blocks TIOCSTI instead and AI_NEW_SESSION=0 is safe.
if [[ ${AI_NEW_SESSION:-1} == 1 ]]; then add --new-session; fi

# Read-only operating system (paths.conf: host-ro, host-links, host-ro-try;
# Debian 12 = merged /usr, so /bin etc. are links into it).
read -ra list <<<"$P_HOST_RO";     for d in "${list[@]}"; do add --ro-bind "$d" "$d"; done
read -ra list <<<"$P_HOST_LINKS";  for d in "${list[@]}"; do add --symlink "${d%%:*}" "${d#*:}"; done
read -ra list <<<"$P_HOST_RO_TRY"; for d in "${list[@]}"; do add --ro-bind-try "$d" "$d"; done

add --proc /proc --dev /dev --tmpfs /dev/shm --tmpfs /tmp
# marker: "this is a sandbox" (see section 0); a nested wrapper call then
# runs the real program here instead of building a sandbox in the sandbox
add --dir "$P_INSIDE_MARKER"

# Empty home: only what is bound below exists. Never visible: ~/.ssh,
# ~/.gnupg, ~/.aws, browser profiles, shell history, other tools' tokens,
# and the sandbox config itself.
add --tmpfs "$HOME"
read -ra list <<<"$P_HOME_RO_TRY"; for d in "${list[@]}"; do add --ro-bind-try "$d" "$d"; done

add --bind "$PROJECT" "$PROJECT"
add --chdir "$START"

# Clean environment (no SSH_AUTH_SOCK, D-Bus address, random tokens...).
add --clearenv
add --setenv HOME "$HOME" --setenv USER "$ME" --setenv LOGNAME "$ME"
add --setenv PATH "$(IFS=:; printf '%s' "${INSIDE_PATH[*]}")"
add --setenv SHELL "$P_INSIDE_SHELL"
add --setenv AI_SANDBOX "$NAME"                 # informational only, never trusted
read -ra list <<<"$P_PASS_ENV"; pass_env "${list[@]}"

# =============================================================================
# 3. Per-tool rules (from the user's tools.conf)
# =============================================================================
for d in "${T_RO[@]}";     do add --ro-bind-try "$d" "$d"; done
for d in "${T_RW[@]}";     do bind_dir "$d"; done
for f in "${T_RWFILE[@]}"; do bind_file "$f"; done

# The OTHER sandboxed tools in your tools.conf: their real programs, read-only,
# under their original names. A tool that runs another one (claude -> copilot)
# then just runs the original program, inside THIS sandbox: no second box,
# and it gets this tool's walls, never more. Its own files come along only if
# this tool lists it in `runs =`; else it may have to log in (or use GH_TOKEN...).
# A script in your home (e.g. an npm package's index.js) also gets its folder,
# read-only, unless that folder is your home, a secret, the project or one of
# this tool's writable paths. Their data: only with `runs = <tool>` (section 1).
other_programs() {   # -> "real|exec|wrapped|dir (\x1f-separated: a tab
                     # would merge empty fields in `read`)" per program
  local n j e r d
  for n in $(conf_tools "$TOOLS"); do
    [[ $n != "$NAME" ]] || continue
    ( conf_load "$TOOLS" "$n" 2>/dev/null || exit 0
      for j in "${!T_EXECS[@]}"; do
        e=${T_EXECS[j]} r=""
        if (( j == 0 )) && [[ -n $T_EXECNEWEST ]] && r=$(newest_of "$T_EXECNEWEST"); then r=$(readlink -f -- "$r"); fi
        [[ -n $r ]] || r=$(readlink -f -- "$e" 2>/dev/null) || continue
        [[ -f $r && -x $r ]] && ! is_wrapper "$r" || continue
        d=""
        if [[ $r == "$HOME"/* && $(head -c 2 "$r" 2>/dev/null) == '#!' ]]; then d=$(dirname "$r"); fi
        printf '%s\x1f%s\x1f%s\x1f%s\n' "$r" "$e" "${T_WRAPS[j]:-}" "$d"
      done )
  done
}
overlaps() {   # overlaps A B -> A is, contains or sits inside B
  local a b; a=$(readlink -m -- "$1"); b=$(readlink -m -- "$2")
  [[ $a == "$b" || $a == "$b"/* || $b == "$a"/* ]]
}
dir_ok() {     # dir_ok DIR -> safe to show read-only
  local d=$1 p
  [[ $(readlink -m -- "$d") != "$(readlink -m -- "$HOME")" ]] || return 1
  if touches_secret "$d" >/dev/null; then return 1; fi
  if overlaps "$d" "$PROJECT"; then return 1; fi
  # a read-only mount over one of this tool's writable paths would break it
  for p in "${T_RW[@]}" "${T_RWFILE[@]}"; do if overlaps "$d" "$p"; then return 1; fi; done
  return 0
}
OTHER=() ALSO=()
while IFS= read -r l; do OTHER+=("$l"); done < <(other_programs)
# folders first, then the programs: a later folder mount would hide a program
# bound into it earlier (e.g. ~/.local/bin would bring back a wrapper)
SHOWN=()
for l in "${OTHER[@]}"; do
  IFS=$'\x1f' read -r r e w d <<<"$l"
  [[ -n $d ]] || continue
  if dir_ok "$d"; then add --ro-bind "$d" "$d"; SHOWN+=("$d")
  else warn "[$NAME] other tool's program $r: its folder $d can't be shown inside — it may not run there"; fi
done
in_shown() { local s; for s in "${SHOWN[@]}"; do if [[ $1 == "$s"/* ]]; then return 0; fi; done; return 1; }
# from_host PATH -> PATH comes from the host inside (outside the empty home,
# or under the project / an ro / rw / shown folder), i.e. it already exists
# there exactly as it does outside
from_host() {
  local s
  [[ $1 == "$HOME"/* ]] || return 0
  for s in "$PROJECT" "${T_RO[@]}" "${T_RW[@]}" "${SHOWN[@]}"; do
    if [[ $1 == "$s"/* ]]; then return 0; fi
  done
  return 1
}
# put_prog MODE REAL PATH: make PATH run REAL inside.
# - PATH comes from the host and is a SYMLINK (e.g. /usr/bin/.ai-real-x ->
#   /usr/share/...): leave it, it already leads to REAL. bwrap can't mount
#   onto it anyway: it resolves absolute links before the new root exists
#   ("Can't create file at ..."). If it leads elsewhere (an older version),
#   REAL is mounted over that target instead.
# - PATH comes from the host as a file (a wrapper): REAL is mounted over it.
# - PATH is in the empty home: MODE=link makes a SYMLINK to REAL, as on the
#   host (npm-style scripts find their modules through it); MODE=bind mounts.
put_prog() {
  local mode=$1 real=$2 p=$3 t
  if from_host "$p"; then
    if [[ -L $p ]]; then
      t=$(readlink -f -- "$p" 2>/dev/null) || t=""
      if [[ -n $t && $t != "$real" && -f $t ]]; then add --ro-bind "$real" "$t"; fi
    else
      add --ro-bind "$real" "$p"
    fi
  elif [[ $mode == link ]]; then add --symlink "$real" "$p"
  else add --ro-bind "$real" "$p"; fi
}
for l in "${OTHER[@]}"; do
  IFS=$'\x1f' read -r r e w d <<<"$l"
  if [[ -z $d ]] || ! in_shown "$r"; then add --ro-bind "$r" "$r"; fi
  if [[ $e != "$r" ]]; then put_prog link "$r" "$e"; fi
  if [[ -n $w ]]; then put_prog link "$r" "$w"; fi
  ALSO+=("$r" "$e" ${w:+"$w"})
done

# the program itself (read-only), also under the name it was configured with
add --ro-bind "$REAL" "$REAL"
# (run =: a symlink, as on the host: npm-style scripts find their modules through it)
if [[ $T_EXEC != "$REAL" ]]; then put_prog "$( (( ${#T_RUN[@]} )) && echo link || echo bind)" "$REAL" "$T_EXEC"; fi
# renamed tool: inside, the ORIGINAL path is the real program again (the
# wrapper only exists outside), so the tool can still call itself by name
if [[ -n $T_WRAPPED ]]; then put_prog bind "$REAL" "$T_WRAPPED"; fi
# the tool's OTHER wrapped programs: same, so they can call each other
# (e.g. a CLI script that runs the app binary next to it)
for j in "${!T_WRAPS[@]}"; do
  [[ ${T_WRAPS[j]} != "$T_WRAPPED" ]] || continue
  r=$(readlink -f -- "${T_EXECS[j]}" 2>/dev/null) || continue
  if [[ ! -f $r || ! -x $r ]] || is_wrapper "$r"; then
    warn "[$NAME] ${T_WRAPS[j]}: real program ${T_EXECS[j]} missing or a wrapper — not available inside"
    continue
  fi
  add --ro-bind "$r" "$r"; put_prog bind "$r" "${T_WRAPS[j]}"
  if [[ ${T_EXECS[j]} != "$r" ]]; then put_prog bind "$r" "${T_EXECS[j]}"; fi
  ALSO+=("$r" "${T_EXECS[j]}")
done

for kv in "${T_ENVSET[@]}"; do add --setenv "${kv%%=*}" "${kv#*=}"; done
pass_env "${T_ENVPASS[@]}"

# Every run's own folder, locked (flock) while that run lives. Delete the
# unlocked leftovers of ended runs.
run_dirs() {
  local d
  act_mkdir "$P_RUNTIME_DIR" 700; chmod 700 "$P_RUNTIME_DIR"
  while IFS= read -r -d '' d; do
    flock -n "$d" true 2>/dev/null && rm -rf -- "$d"
  done < <(find "$P_RUNTIME_DIR" -mindepth 1 -maxdepth 1 -type d -name '.run-*' -mmin +1 -print0 2>/dev/null)
  return 0
}

# mic / speaker: the tool never sees your sound server. It gets a socket of
# the guard (aiaudio), which runs outside, asks you, and forwards only what
# is allowed. The guard reads fd 6; bwrap inherits the other end, so the guard
# ends with the sandbox's last process. It holds the lock of its folder.
# Any failure = no sound, never an open door.
audio_guard() {
  local d r line="" g=$LIB/$P_AUDIO_GUARD
  if [[ ! -x $g ]]; then
    warn "[$NAME] $P_AUDIO_GUARD is not installed (apt install gcc, then bash install.sh again): no microphone, no sound"
    return 0
  fi
  run_dirs
  d=$(mktemp -d "$P_RUNTIME_DIR/.run-$NAME-audio.XXXXXX") || die "[$NAME] cannot create $P_RUNTIME_DIR"
  mkdir -m 700 "$d/io"; mkfifo -m 600 "$d/ready"
  printf 'pcm.!default { type pulse }\nctl.!default { type pulse }\n' > "$d/asound"
  act_mkdir "$(dirname "$P_AUDIO_LOG")"
  exec 5<"$d"; flock 5
  exec {r}<>"$d/ready"
  exec 6> >(exec {r}<&-
    export AIAUDIO_NAME="$NAME" AIAUDIO_MIC="$T_MIC" AIAUDIO_SPEAKER="$T_SPEAKER" \
           AIAUDIO_DIALOG="$P_DIALOG" AIAUDIO_NOTIFY="$P_NOTIFY" AIAUDIO_TITLE="$P_AUDIO_TITLE" \
           AIAUDIO_LOG="$P_AUDIO_LOG" AIAUDIO_TIMEOUT="$P_AUDIO_ASK_TIME" AIAUDIO_WAIT="$P_AUDIO_DENY_TIME"
    exec setsid "$g" "$d/io/pulse" "$P_AUDIO_SOCKET" "$d/ready" >/dev/null 2>"$d/err")
  IFS= read -r -t 5 -u "$r" line || true
  exec {r}<&- 5<&-
  if [[ $line != ready ]]; then
    line=$(<"$d/err"); exec 6>&-
    warn "[$NAME] no microphone, no sound: ${line:-$P_AUDIO_GUARD gave no answer}"
    return 0
  fi
  add --ro-bind "$d/io" "$P_INSIDE_AUDIO" --setenv PULSE_SERVER "unix:$P_INSIDE_AUDIO/pulse"
  # ALSA programs: send their default device there too
  if ! overlaps_any "$P_INSIDE_ALSA"; then add --ro-bind "$d/asound" "$P_INSIDE_ALSA"; fi
}
overlaps_any() {   # PATH is already one of this tool's files
  local p
  for p in "${T_RO[@]}" "${T_RW[@]}" "${T_RWFILE[@]}"; do if overlaps "$1" "$p"; then return 0; fi; done
  return 1
}
T_MIC=${T_MIC:-$P_AUDIO_UNSET} T_SPEAKER=${T_SPEAKER:-$P_AUDIO_UNSET}
if [[ $T_MIC != no || $T_SPEAKER != no ]]; then audio_guard; fi

# net = private: internet, but not this machine. pasta starts a tiny "holder"
# in a new network namespace; bwrap is then started inside that namespace
# (nsenter), so pasta is not between the terminal and the tool. The namespace
# has its own localhost and abstract sockets; only host-ports and open-ports
# cross it, and the host's other addresses (docker bridges, fe80::...) are
# unreachable. The tool has no capabilities: it can't change any of this.
# The holder reads fd 8; bwrap inherits it, so holder and pasta end with the
# sandbox's last process. Any failure = the tool doesn't start.
net_private() {
  local p a n f x line="" pid="" err nsid k host=() dns=() have=() ok=1 t=none o=none self up=""
  for p in "$P_PASTA" "$P_NSENTER" "$P_IP"; do
    command -v "$p" >/dev/null || die "[$NAME] net = private needs '$p' (apt install passt util-linux iproute2)"
  done
  # every address of the host, except its localhost
  while read -r _ _ _ a _; do
    a=${a%%/*}
    case $a in 127.*|::1) ;; *) host+=("$a") ;; esac
  done < <("$P_IP" -o addr show)
  (( ${#host[@]} )) || die "[$NAME] net = private: this machine has no network address"

  # DNS: a server on the host itself (127.0.0.53, ...) can't be reached inside
  usable() { [[ $1 != 127.* && $1 != ::1 && " ${host[*]} " != *" ${1%%%*} "* ]]; }
  if [[ $P_NET_DNS != auto ]]; then read -ra dns <<<"$P_NET_DNS"; ok=0
  else
    while read -r k a _; do
      [[ $k == nameserver ]] || continue
      if usable "$a"; then dns+=("$a"); else ok=0; fi
    done < <(cat "$P_NET_RESOLV" 2>/dev/null)
    if (( ! ok && ! ${#dns[@]} )) && [[ -r $P_NET_RESOLV_UP ]]; then
      while read -r k a _; do
        if [[ $k == nameserver ]] && usable "$a"; then dns+=("$a"); fi
      done < "$P_NET_RESOLV_UP"
    fi
    (( ${#dns[@]} )) || die "[$NAME] net = private: no DNS server it could reach — set net-dns in paths.conf"
  fi
  if (( ! ok )); then
    exec 7< <(printf 'nameserver %s\n' "${dns[@]}"; grep -E '^(search|options) ' "$P_NET_RESOLV" 2>/dev/null || true)
    add --ro-bind-data 7 "$(readlink -m -- "$P_NET_RESOLV")"
  fi

  # ports
  if (( ${#T_HOSTPORTS[@]} )); then t=$(printf '%s\n' "${T_HOSTPORTS[@]}" | sort -nu | paste -sd,); fi
  for x in "${T_OPENPORTS[@]}"; do
    [[ " ${have[*]} " != *" $x "* ]] || continue
    # busy? look, don't connect: that would use up a listener's one connection
    if grep -qE "^ *[0-9]+: (0100007F|00000000):$(printf %04X "$x") [0-9A-F:]+ 0A " /proc/net/tcp; then
      warn "[$NAME] open-ports: $x is already in use on localhost — not opened for this run"; continue
    fi
    have+=("$x")
  done
  if (( ${#have[@]} )); then o=127.0.0.1/$(IFS=,; printf '%s' "${have[*]}"); fi

  err=$(mktemp) || die "[$NAME] cannot create a temp file"
  # env: pasta won't start if SIGPIPE is ignored (as under a Python parent)
  # shellcheck disable=SC2016
  coproc NET { exec 6>&-; exec setsid env --default-signal=PIPE "$P_PASTA" -q -f --config-net -t "$o" -u none -T "$t" -U none --no-map-gw -- \
    /bin/bash -c 'ip=$1; shift
      mine=$("$ip" -o addr show) || exit 1
      for a; do
        [[ $mine != *" $a/"* ]] || continue
        if [[ $a == *:* ]]; then f=-6 m=128; else f=-4 m=32; fi
        "$ip" $f route replace unreachable "$a/$m" || exit 1
      done
      echo "ready $(readlink /proc/self/ns/net)" || exit 1
      exec cat >/dev/null' holder "$P_IP" "${host[@]}" 2>"$err"; }
  n=$NET_PID f=${NET[0]} x=${NET[1]}
  exec 8>"/proc/self/fd/$x"        # reopened, not 8>&: bash marks that copy close-on-exec
  while IFS= read -r -t 20 -u "$f" line; do [[ $line != ready\ * ]] || break; done || true
  eval "exec $f<&- $x>&-"
  nsid=${line#ready }
  # the holder = pasta's child that lives in that namespace
  if [[ $line == ready\ net:* ]]; then
    for k in $(cat /proc/"$n"/task/*/children 2>/dev/null); do
      if [[ $(readlink "/proc/$k/ns/net") == "$nsid" ]]; then pid=$k; fi
    done
  fi
  self=$(readlink /proc/self/ns/net)
  if [[ -z $pid || $nsid == "$self" ]]; then
    up=$(<"$err"); rm -f "$err"
    die "[$NAME] could not start its private network: ${up:-$P_PASTA gave no answer}"
  fi
  rm -f "$err"
  # in pasta's user namespace you are uid 0: show your own ids inside
  add --uid "$UID" --gid "$(id -g)"
  ENTER=("$(command -v "$P_NSENTER")" -U -n --preserve-credentials -t "$pid" --)
}
ENTER=()
if [[ $T_NET == private ]]; then net_private; fi

# sync = ITEM: Electron and GTK4 apps read settings like dark/light from the
# desktop portal on your session bus, and hear there when they change. A
# synced item gets a filtered copy of that bus (xdg-dbus-proxy, as Flatpak
# does) where only its bus: rules get through (paths.conf: share-<item>).
# The proxy watches the other end of fd $r; bwrap inherits it, so the proxy
# ends with the sandbox's last process. Any failure = no live sync (the
# shared files stay), never an open bus.
sync_bus() {
  local p r line="" what="${T_SYNC[*]}"
  (( ${#SYNC_BUS[@]} )) || return 0
  if [[ -z ${DBUS_SESSION_BUS_ADDRESS:-} ]]; then
    warn "[$NAME] no session bus here: sync = $what only shares, it won't follow changes"; return 0
  fi
  if ! p=$(command -v "$P_DBUS_PROXY"); then
    warn "[$NAME] $P_DBUS_PROXY is not installed (apt install xdg-dbus-proxy): sync = $what only shares, it won't follow changes"
    return 0
  fi
  exec {r}< <(exec 6>&- 8>&-
    exec setsid "$p" --fd=1 "$DBUS_SESSION_BUS_ADDRESS" "$BOX/run/$P_INSIDE_BUS" --filter "${SYNC_BUS[@]}" 2>"$BOX/dbus.err")
  IFS= read -r -n 1 -t 5 -u "$r" line || true
  if [[ $line != x ]]; then
    exec {r}<&-; line=$(<"$BOX/dbus.err")
    warn "[$NAME] sync = $what only shares, it won't follow changes: ${line:-$P_DBUS_PROXY gave no answer}"
    return 0
  fi
  add --setenv DBUS_SESSION_BUS_ADDRESS "unix:path=$RT/$P_INSIDE_BUS"
}

if [[ $T_TYPE != gui && $RUNS_GUI == 1 && -z ${WAYLAND_DISPLAY:-} ]]; then
  warn "[$NAME] runs a gui tool, but there is no Wayland session: its windows won't open"
  RUNS_GUI=0
fi
if [[ $T_TYPE == gui || $RUNS_GUI == 1 ]]; then
  [[ -n ${WAYLAND_DISPLAY:-} ]] || die "[$NAME] is a gui tool and needs a Wayland session"
  # Every run gets its own sandbox: a fresh runtime dir + /tmp, so the same
  # tool can run many times side by side. fd 9 holds a lock on the folder;
  # bwrap and everything inside inherit it, so it is free only when the last
  # process of this run has ended. Then the next launch deletes the folder.
  run_dirs
  BOX=$(mktemp -d "$P_RUNTIME_DIR/.run-$NAME.XXXXXX") || die "[$NAME] cannot create $P_RUNTIME_DIR"
  exec 9<"$BOX"; flock 9
  mkdir -m 700 "$BOX/run" "$BOX/tmp"
  # a CLI that only RUNS a gui tool keeps bwrap's own fresh /tmp
  if [[ $T_TYPE == gui ]]; then add --bind "$BOX/tmp" /tmp; fi
  add --bind "$BOX/run" "$RT"
  # Wayland only. No X11 on purpose: any X client can read the keystrokes
  # and screen of every other X window.
  add --bind "$RT/$WAYLAND_DISPLAY" "$RT/$WAYLAND_DISPLAY"
  read -ra list <<<"$P_GUI_DEV_TRY"; for d in "${list[@]}"; do add --dev-bind-try "$d" "$d"; done   # GPU
  read -ra list <<<"$P_GUI_RO";      for d in "${list[@]}"; do add --ro-bind "$d" "$d"; done       # hardware detection
  add --setenv XDG_RUNTIME_DIR "$RT" --setenv WAYLAND_DISPLAY "$WAYLAND_DISPLAY"
  add --setenv XDG_SESSION_TYPE wayland
  sync_bus
fi

# show-config = yes: the tool may read its own settings, as they apply to
# this run (globals, runs =, share/sync merged), in a file generated here and
# mounted read-only. Never the config files themselves: no env-set values (they
# can hold keys), no policy or secrets rules, nothing of the other tools.
show_config() {
  local x aisup=$T_AISUP
  if [[ ${AISUP:-0} == 1 ]]; then aisup=yes; fi
  printf '# %s: what this sandbox allows [%s] (generated at start, read-only)\n' "$P_NAME" "$NAME"
  printf 'name = %s\n' "$NAME"
  if (( ${#T_RUN[@]} )); then printf 'run = %s\n' "${T_RUN[*]}"; else printf 'exec = %s\n' "$REAL"; fi
  printf 'type = %s\nproject = %s\nnet = %s\n' "$T_TYPE" "$PROJECT" "$T_NET"
  if [[ $T_NET == private ]]; then
    for x in "${T_HOSTPORTS[@]}"; do printf 'host-ports = %s\n' "$x"; done
    for x in "${T_OPENPORTS[@]}"; do printf 'open-ports = %s\n' "$x"; done
  fi
  printf 'mic = %s\nspeaker = %s\naisup = %s\n' "$T_MIC" "$T_SPEAKER" "$aisup"
  for x in "${T_RW[@]}";     do printf 'rw = %s\n' "$x"; done
  for x in "${T_RWFILE[@]}"; do printf 'rw-file = %s\n' "$x"; done
  for x in "${T_RO[@]}";     do if [[ -e $x ]]; then printf 'ro = %s\n' "$x"; fi; done   # skipped if missing
  (( ! ${#T_RUNS[@]} ))  || printf 'runs = %s\n' "${T_RUNS[*]}"
  (( ! ${#T_SHARE[@]} )) || printf 'share = %s\n' "${T_SHARE[*]}"
  (( ! ${#T_SYNC[@]} ))  || printf 'sync = %s\n' "${T_SYNC[*]}"
  (( ! ${#T_ENVPASS[@]} )) || printf 'env-pass = %s\n' "${T_ENVPASS[*]}"
  for x in "${T_ENVSET[@]}"; do printf 'env-set = %s=(hidden)\n' "${x%%=*}"; done
  for x in "${T_EXECALLOW[@]}"; do printf 'exec-allow = %s\n' "$x"; done
}
if [[ $T_SHOWCONF == yes ]]; then
  exec {CFD}< <(show_config)
  add --ro-bind-data "$CFD" "$P_INSIDE_CONFIG" --setenv AI_SANDBOX_CONFIG "$P_INSIDE_CONFIG"
fi

if [[ $NODE_MODE == 1 ]]; then
  # cli.js prints/answers, then starts the window detached and exits. In a
  # PID namespace that exit would kill the window, so a tiny sh (pid 2) runs
  # it, reports its exit code, and then waits silently until it is the last
  # process left (pid 1 is bwrap's init; the loop test forks nothing).
  # Its stdout/stderr/exit code go through fifos that ONLY this sh opens (by
  # path): bwrap itself never holds your terminal or pipe, so `cursor .`,
  # `$(cursor --version)` and `cursor . | cat` all return when cli.js ends.
  ST=$(mktemp -d "$P_RUNTIME_DIR/.io.XXXXXX")
  mkfifo -m 600 "$ST/out" "$ST/err" "$ST/rc"
  add --bind "$ST" "$P_INSIDE_IO"
  add --setenv ELECTRON_RUN_AS_NODE "$ELECTRON_RUN_AS_NODE"
  # $0 of the sh = the fifo folder inside (paths.conf: inside-io)
  CMD=(/bin/sh -c 'exec 3>"$0/rc" >"$0/out" 2>"$0/err"
       "$@"; r=$?; exec </dev/null >/dev/null 2>&1; echo $r >&3; exec 3>&-
       while set -- /proc/[0-9]*; [ $# -gt 2 ]; do sleep 2; done' "$P_INSIDE_IO" "$REAL" "$@")
elif (( ${#T_RUN[@]} )); then
  CMD=("$T_EXEC" "${T_RUN[@]:1}" "${T_ARGS[@]}" "$@")   # by the name it was found under
else
  CMD=("$REAL" "${T_ARGS[@]}" "$@")
fi

# =============================================================================
# 4. Launch (optionally under the seccomp exec supervisor)
# =============================================================================
FULL=("${ENTER[@]}" "$BWRAP" "${ARGS[@]}" "${CMD[@]}")

USE_AISUP=0
if [[ ${AISUP:-0} == 1 || $T_AISUP == yes ]]; then
  USE_AISUP=1
  [[ -x $LIB/$P_SUPERVISOR ]] || die "$P_SUPERVISOR is not installed (apt install libseccomp-dev gcc, then bash install.sh again)"
  act_mkdir "$(dirname "$P_AISUP_LOG")"         # aisup writes its log here
fi
# Rules for this run = "the tool may start itself" + your policy.conf.
policy_for_this_run() {
  if (( ${#ENTER[@]} )); then printf 'allow %s %s *\n' "${ENTER[*]}" "$BWRAP"; fi
  printf 'allow %s *\n' "$BWRAP"
  printf 'allow %s*\n' "$REAL" "$T_EXEC" "${ALSO[@]}"
  if [[ $NODE_MODE == 1 ]]; then printf 'allow /bin/sh -c *\nallow /usr/bin/sleep *\n'; fi
  local p; for p in "${T_EXECALLOW[@]}"; do printf 'allow %s\n' "$p"; done
  cat "$POLICY"
}
launch() {   # launch [prefix...] — exec the sandbox, optionally under aisup
  if [[ $USE_AISUP == 1 ]]; then
    if [[ ${AI_DEBUG:-0} == 1 ]]; then printf '%q ' "$@" "$LIB/$P_SUPERVISOR" '<(policy)' "${FULL[@]}" >&2; echo >&2; fi
    export AISUP_NAME="$NAME"                   # shown in the approval dialog
    export AISUP_LOG="$P_AISUP_LOG" AISUP_DIALOG="$P_DIALOG" AISUP_TITLE="$P_DIALOG_TITLE"
    # The <(...) must be on the exec line itself: bash closes a process
    # substitution's pipe as soon as the command that created it ends.
    exec "$@" "$LIB/$P_SUPERVISOR" <(policy_for_this_run) "${FULL[@]}"
  fi
  if [[ ${AI_DEBUG:-0} == 1 ]]; then printf '%q ' "$@" "${FULL[@]}" >&2; echo >&2; fi
  exec "$@" "${FULL[@]}"
}

# In a terminal: wait for the sandbox, then put the terminal settings back.
# A TUI that crashed (or was killed) inside would otherwise leave it raw: no
# echo, Enter does nothing, and the next prompt (even sudo's) eats the keys.
if [[ $NODE_MODE == 0 ]]; then
  TTY_STATE=""
  if [[ -t 0 ]]; then TTY_STATE=$(stty -g 2>/dev/null) || TTY_STATE=""; fi
  [[ -n $TTY_STATE ]] || launch
  trap 'tty_in_fg && tty_set "$TTY_STATE"' EXIT   # skipped when run with &
  trap 'exit 130' INT; trap 'exit 143' TERM; trap 'exit 129' HUP
  rc=0; ( launch ) || rc=$?
  exit "$rc"
fi

# Electron node mode: the sandbox runs in its own session (closing the
# terminal doesn't kill the window). Relay cli.js's output and return its
# exit code; bwrap's own messages go to a file, shown if it fails to start.
exec 4<>"$ST/rc"
cat "$ST/out" & C1=$!
cat "$ST/err" >&2 & C2=$!
( exec 4>&-; launch setsid ) 0<&0 >/dev/null 2>"$ST/bwrap.log" &
BPID=$!
rc=""
until read -r -t 1 rc <&4; do
  if ! kill -0 "$BPID" 2>/dev/null; then            # sandbox failed to start
    kill "$C1" "$C2" 2>/dev/null; cat "$ST/bwrap.log" >&2; rm -rf "$ST"
    wait "$BPID" && exit 1 || exit $?
  fi
done
wait "$C1" "$C2" || true                             # rest of cli.js's output
if [[ ${AI_DEBUG:-0} == 1 ]]; then cat "$ST/bwrap.log" >&2; fi
rm -rf "$ST"
exit "${rc:-1}"
