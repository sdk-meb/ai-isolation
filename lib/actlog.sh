# actlog.sh — the action log and undo support: every change is logged before it is made.
# Part of lib.sh: sourced by lib.sh, never run on its own.

# =============================================================================
# Action log — every change on disk goes through an act_* function, so that
# `ai-sandbox-undo` can reverse it later. Anything overwritten or deleted is
# copied to backups/ first.
#   root:  /var/lib/ai-sandbox/{actions.log,backups/}
#   user:  ~/.local/state/ai-sandbox/{actions.log,backups/}   (never visible inside)
#
# WRITE-AHEAD: each change is logged BEFORE it is made. If a script stops
# anywhere (Ctrl-C, crash, power loss, a failing command), every change it
# made is in the log; a logged change that never happened is recognised by
# undo and skipped quietly ("not done").
#
# actions.log, tab-separated, one RUN header per command that changed something:
#   RUN    <run-id> <time> <user> <command>
#   <run-id> <seq> <-|sudo> tmp     FILE                  (temp file; deleted if left)
#   <run-id> <seq> <-|sudo> mkdir   DIR
#   <run-id> <seq> <-|sudo> new     FILE  -       HASH    (created; HASH = content)
#   <run-id> <seq> <-|sudo> replace FILE  BACKUP  HASH    (overwritten; old copy)
#   <run-id> <seq> <-|sudo> remove  PATH  BACKUP          (deleted; old copy)
#   <run-id> <seq> <-|sudo> mv      SRC   DST             (renamed)
#   <run-id> <seq> <-|sudo> divert  ORIG  DIVERTED        (dpkg-divert --add --rename)
#   <run-id> <seq> <-|sudo> undivert ORIG DIVERTED        (dpkg-divert --remove --rename)
#   <run-id> <seq> <-|sudo> hook    RCFILE MARK  nl|nonl  (2 lines appended to a shell rc;
#                                                          undo removes exactly those)
#   <run-id> <seq> <-|sudo> note    TEXT                  (information only)
#   UNDO   <run-id> <seq> <time>                          (written by ai-sandbox-undo)
#
# Test only: AI_SANDBOX_TEST_CRASH_AFTER=N kills the script (SIGKILL) right
# after the N-th log entry, i.e. before that change is made (vm-test 98).
# =============================================================================
PRIV=()                 # (sudo) while a caller works in a root-owned folder
ACT_DESC="" ACT_RUN="" ACT_SEQ=0 ACT_DIR="" _ACT_TOTAL=0

act_state_dir() {
  if (( EUID == 0 )); then echo "$P_SYSTEM_STATE"
  else echo "$P_USER_STATE"; fi
}

# act_begin "command line"  ->  start logging (the RUN header is written lazily,
# on the first real change, so commands that change nothing leave no trace)
act_begin() { ACT_DESC=$*; ACT_RUN=""; ACT_SEQ=0; ACT_DIR=$(act_state_dir); }

# the state folder itself; the parents it had to create are remembered in
# created-dirs, so `ai-sandbox-admin uninstall --purge` can remove them at the end
_act_state_mk() {
  local d=$ACT_DIR p
  local -a made=()
  [[ -d $d/$P_STATE_BACKUPS ]] && return 0
  p=$d
  while [[ ! -e $p ]]; do made=("$p" "${made[@]}"); p=$(dirname "$p"); done
  mkdir -p "$d/$P_STATE_BACKUPS"; chmod 700 "$d" "$d/$P_STATE_BACKUPS"
  for p in "${made[@]}"; do [[ $p == "$d" ]] || printf '%s\n' "$p" >> "$d/$P_STATE_CREATED"; done
}

_act_init() {
  [[ -n $ACT_DESC && -z $ACT_RUN ]] || return 0
  _act_state_mk
  # keep a copy of the undo tool next to the log: it must work even after
  # an uninstall (or after undoing the install) removed the installed one
  if   [[ -f $P_SYSTEM_BIN/$P_UNDO ]]; then act_keep_undo "$P_SYSTEM_BIN/$P_UNDO" "$P_SYSTEM_LIB"
  elif [[ -f $P_USER_BIN/$P_UNDO ]];   then act_keep_undo "$P_USER_BIN/$P_UNDO" "$P_USER_LIB"; fi
  ACT_RUN="$(date +%Y%m%d-%H%M%S)-$$"
  printf 'RUN\t%s\t%s\t%s\t%s\n' "$ACT_RUN" "$(date '+%F %T')" "$(id -un)" \
    "$(tr '\t\n' '  ' <<<"$ACT_DESC")" >> "$ACT_DIR/$P_LOG_FILE"
}

# act_keep_undo UNDO LIBDIR -> copy the undo tool, with the lib.sh and
# paths.conf it reads, into the state folder (it looks next to itself first)
act_keep_undo() {
  local f
  [[ -f $1 ]] || return 0                  # e.g. a dangling link: keep the copy we have
  for f in $P_LIB_FILES paths.conf; do [[ -f $2/$f ]] || return 0; done   # all or nothing: never a mixed copy
  cmp -s "$1" "$ACT_DIR/$P_UNDO" || install -m 755 "$1" "$ACT_DIR/$P_UNDO"
  for f in $P_LIB_FILES paths.conf; do cmp -s "$2/$f" "$ACT_DIR/$f" || install -m 644 "$2/$f" "$ACT_DIR/$f"; done
}

_act_ok() {             # paths with a tab or newline would break the log
  local x
  for x in "$@"; do [[ $x != *[$'\t\n']* ]] || die "refusing path with tab/newline: $x"; done
}

_act_log() {            # _act_log OP ARG...   (call it BEFORE making the change)
  [[ -n $ACT_DESC ]] || return 0
  _act_init
  ACT_SEQ=$((ACT_SEQ + 1))
  local priv=- IFS=$'\t'
  (( ${#PRIV[@]} == 0 )) || priv=sudo     # log keyword, not the program
  printf '%s\n' "$ACT_RUN$IFS$ACT_SEQ$IFS$priv$IFS$*" >> "$ACT_DIR/$P_LOG_FILE"
  _ACT_TOTAL=$((_ACT_TOTAL + 1))
  if [[ ${AI_SANDBOX_TEST_CRASH_AFTER:-0} == "$_ACT_TOTAL" ]]; then kill -KILL $$; fi
}

_act_backup() {         # _act_backup PATH -> prints the backup path (call _act_init first)
  [[ -n $ACT_DESC ]] || { printf -- -; return 0; }
  local b="$ACT_DIR/$P_STATE_BACKUPS/$ACT_RUN-$((ACT_SEQ + 1))-$(basename "$1")"
  "${PRIV[@]}" rm -rf "$b"                       # a half-made copy from a stopped run
  "${PRIV[@]}" cp -a "$1" "$b" || return 1
  printf '%s' "$b"
}

act_hash() {            # act_hash PATH -> short description of its content
  if   [[ -L $1 ]]; then printf 'link:%s' "$(readlink "$1")"
  elif [[ -d $1 ]]; then printf dir
  elif [[ -e $1 ]]; then { sha256sum < "$1" | cut -c1-64; } 2>/dev/null || printf '?'
  else printf none
  fi
}

act_mkdir() {           # act_mkdir DIR [MODE]  (like mkdir -p; logs each new level)
  local d=$1 mode=${2:-} p
  local -a made=()
  _act_ok "$d"
  p=$d
  while [[ ! -e $p && ! -L $p ]]; do made=("$p" "${made[@]}"); p=$(dirname "$p"); done
  for p in "${made[@]}"; do
    _act_log mkdir "$p"
    "${PRIV[@]}" mkdir "$p" || return 1
  done
  [[ -z $mode ]] || "${PRIV[@]}" chmod "$mode" "$d"
}

# _act_tmp FILE [MODE|keep] < content -> sets ACT_TMP: the temp file next to FILE
# (same folder = atomic rename; logged first, so a stop leaves nothing unknown).
# Not called in $(...): its log entry must count in this shell.
ACT_TMP=""
_act_tmp() {
  local f=$1 mode=${2:-644}
  ACT_TMP=$1$P_TMP_SUFFIX
  [[ $mode != keep ]] || mode=$(stat -c %a "$f" 2>/dev/null || echo 644)
  if [[ ! -e $ACT_TMP && ! -L $ACT_TMP ]]; then _act_log tmp "$ACT_TMP"; fi
  "${PRIV[@]}" tee "$ACT_TMP" >/dev/null || return 1
  "${PRIV[@]}" chmod "$mode" "$ACT_TMP" || return 1
}

act_write() {           # act_write FILE [MODE|keep]  < content   (atomic; no-op if same)
  local f=$1 mode=${2:-644} tmp b
  _act_ok "$f"
  [[ $mode != keep ]] || mode=$(stat -c %a "$f" 2>/dev/null || echo 644)
  if [[ -e $f && ! -L $f ]]; then
    # unchanged content: nothing to log, nothing to write
    tmp=$(mktemp); cat > "$tmp"
    if cmp -s "$tmp" "$f"; then rm -f "$tmp"; "${PRIV[@]}" chmod "$mode" "$f"; return 0; fi
    local fd new
    exec {fd}<"$tmp"; rm -f "$tmp"          # unlinked now: a stop leaves nothing in /tmp
    _act_init
    b=$(_act_backup "$f") || { exec {fd}<&-; return 1; }
    _act_tmp "$f" "$mode" <&"$fd" || { exec {fd}<&-; return 1; }
    exec {fd}<&-
    _act_log replace "$f" "$b" "$(act_hash "$ACT_TMP")"
    "${PRIV[@]}" mv -fT "$ACT_TMP" "$f" || return 1
  elif [[ -L $f ]]; then
    _act_init
    b=$(_act_backup "$f") || return 1
    _act_tmp "$f" "$mode" || return 1
    _act_log replace "$f" "$b" "$(act_hash "$ACT_TMP")"
    "${PRIV[@]}" mv -fT "$ACT_TMP" "$f" || return 1
  else
    _act_tmp "$f" "$mode" || return 1
    _act_log new "$f" - "$(act_hash "$ACT_TMP")"
    "${PRIV[@]}" mv -fT "$ACT_TMP" "$f" || return 1
  fi
}

act_install() { act_write "$2" "${3:-644}" < "$1"; }   # act_install SRC DST [MODE]

act_rm() {              # act_rm PATH  (file, link or whole folder; backed up first)
  local p=$1 b
  [[ -e $p || -L $p ]] || return 0
  _act_ok "$p"; _act_init
  b=$(_act_backup "$p") || return 1
  _act_log remove "$p" "$b"
  "${PRIV[@]}" rm -rf "$p" || return 1
}

act_link() {            # act_link TARGET LINK  -> LINK is a symlink to TARGET (logged; an old LINK is backed up)
  local target=$1 link=$2
  [[ -L $link && $(readlink -- "$link") == "$target" ]] && return 0
  _act_ok "$link" "$target"
  _act_init
  act_rm "$link" || return 1               # an old file or link is backed up first (logged as remove)
  _act_log link "$link" "$target"
  "${PRIV[@]}" ln -sfn -- "$target" "$link"
}

act_mv() {              # act_mv SRC DST  (DST, if present, is removed via act_rm first)
  _act_ok "$1" "$2"
  if [[ -e $2 || -L $2 ]]; then act_rm "$2" || return 1; fi
  _act_log mv "$1" "$2"
  "${PRIV[@]}" mv -T "$1" "$2" || return 1
}

# act_hook RCFILE MARK LINE — append "MARK\nLINE" to a shell rc file. Logged as
# its own kind of change: undo removes exactly these lines, so your own later
# edits of the file are kept.
act_hook() {
  local f=$1 nl=nl tmp
  _act_ok "$f"
  if [[ -s $f && $(tail -c1 "$f" | od -An -tx1) != *0a* ]]; then nl=nonl; fi
  _act_tmp "$f" keep < <(cat "$f"; printf '\n%s\n%s\n' "$2" "$3") || return 1
  _act_log hook "$f" "$2" "$nl"
  "${PRIV[@]}" mv -fT "$ACT_TMP" "$f" || return 1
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

# act_divert ORIG DIVERTED  — a file owned by a Debian package: let dpkg itself
# move it aside (dpkg-divert --rename), so package upgrades install the new
# version at DIVERTED and never overwrite the wrapper at ORIG.
act_divert() {
  _act_ok "$1" "$2"
  _act_log divert "$1" "$2"
  "${PRIV[@]}" dpkg-divert --quiet --local --rename --divert "$2" --add "$1" || return 1
}
act_undivert() {        # act_undivert ORIG DIVERTED  (ORIG must not exist)
  _act_ok "$1" "$2"
  _act_log undivert "$1" "$2"
  "${PRIV[@]}" dpkg-divert --quiet --local --rename --divert "$2" --remove "$1" || return 1
}
is_diverted() {         # is_diverted ORIG -> true if a local diversion exists
  command -v dpkg-divert >/dev/null && [[ -n $(dpkg-divert --listpackage "$1" 2>/dev/null) ]]
}
pkg_owns() {            # pkg_owns PATH -> true if a Debian package ships PATH
  command -v dpkg-query >/dev/null && dpkg-query -S "$1" 2>/dev/null | grep -q "^[^:]*: $1\$"
}
