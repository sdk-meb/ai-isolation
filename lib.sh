# lib.sh — shared helpers for ai-sandbox and ai-sandbox-admin.
# This file is SOURCED by both scripts, never run on its own.

# (named after paths.conf `name` once it is loaded, below)
die()  { echo "${P_NAME:-sandbox}: $*" >&2; exit 1; }
warn() { echo "${P_NAME:-sandbox}: warning: $*" >&2; }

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

# =============================================================================
# paths.conf — every name, folder and file name the scripts use (no names in
# the code). It sits next to this file; each "key = value" becomes P_<KEY>
# (e.g. system-lib -> P_SYSTEM_LIB). FAIL CLOSED: anything wrong stops here.
# =============================================================================
# paths_expand VALUE -> REPLY: "~" at the start of each word = $HOME,
# {key} = an earlier key, {uid} = your user id (status 1: REPLY = the error)
paths_expand() {
  local out="" w ref var sep=""
  local -a words
  read -ra words <<<"$1"
  for w in "${words[@]}"; do home_of "$w"; out+="$sep$REPLY"; sep=" "; done
  while [[ $out =~ \{([a-z][a-z0-9-]*)\} ]]; do
    ref=${BASH_REMATCH[1]}
    if [[ $ref == uid ]]; then var=$UID
    else
      var=P_${ref//-/_}; var=${var^^}
      [[ -n ${!var+x} ]] || { REPLY="unknown {$ref} (define it above)"; return 1; }
      var=${!var}
    fi
    out=${out//"{$ref}"/"$var"}
  done
  REPLY=$out
}

# paths_load FILE -> sets P_<KEY> for every line; $XDG_* override xdg-*
paths_load() {
  local file=$1 line key val var n=0
  [[ -f $file ]] || { echo "$file: not found" >&2; return 1; }
  while IFS= read -r line || [[ -n $line ]]; do
    n=$((n + 1))
    strip "${line%%#*}"; line=$REPLY
    [[ -n $line ]] || continue
    strip "${line%%=*}"; key=$REPLY
    if [[ $line != *=* || ! $key =~ ^[a-z][a-z0-9-]*$ ]]; then
      echo "$file line $n: not understood: '$line' (use: key = value)" >&2; return 1
    fi
    case $key in
      xdg-config)  val=${XDG_CONFIG_HOME:-} ;;
      xdg-state)   val=${XDG_STATE_HOME:-} ;;
      xdg-data)    val=${XDG_DATA_HOME:-} ;;
      xdg-cache)   val=${XDG_CACHE_HOME:-} ;;
      xdg-runtime) val=${XDG_RUNTIME_DIR:-} ;;
      *)           val="" ;;
    esac
    if [[ -z $val ]]; then
      strip "${line#*=}"
      paths_expand "$REPLY" || { echo "$file line $n: $REPLY" >&2; return 1; }
      val=$REPLY
    fi
    var=P_${key//-/_}; var=${var^^}
    printf -v "$var" '%s' "$val"
  done < "$file"
  # every key the scripts use must be there (an empty system-lib or
  # secrets-list must never quietly mean "nothing")
  for key in name admin undo supervisor real-prefix wrapper-tag hook-mark tmp-suffix \
             undo-tmp-suffix test-profile test-settings dialog-title src-launcher src-admin src-undo \
             src-supervisor install-files tools-file policy-file secrets-list secrets-conf \
             tools-dir check-script hook-script completion-script log-file state-backups state-created xdg-config \
             xdg-state xdg-data xdg-cache xdg-runtime system-bin system-lib system-etc \
             system-state system-rc user-bin user-lib user-rc user-conf user-state \
             runtime-dir aisup-log desktop-user bwrap dialog pasta nsenter ip dbus-proxy inside-bus shareable \
             net-unset net-dns net-resolv net-resolv-up \
             audio-guard src-audio-guard audio-title audio-log notify audio-unset audio-socket \
             audio-ask-time audio-deny-time inside-audio inside-alsa inside-config \
             sudo cc cc-flags cc-libs seccomp-header inside-marker inside-io inside-path \
             inside-shell host-ro host-links host-ro-try home-ro-try pass-env gui-dev-try \
             gui-ro refuse-project error-title error-log search-dirs desktop-dirs home-scan aliases check-dns-host; do
    var=P_${key//-/_}; var=${var^^}
    [[ -n ${!var:-} ]] || { echo "$file: missing key '$key'" >&2; return 1; }
  done
}

PATHS_CONF="$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/paths.conf"
paths_load "$PATHS_CONF" || { echo "refusing to start: fix $PATHS_CONF" >&2; exit 1; }

# "/home/<user>/x" -> "~/x"  so one config line works for every user
tildify() {
  if   [[ $1 =~ ^/home/[^/]+/(.*)$ ]]; then printf '~/%s' "${BASH_REMATCH[1]}"
  elif [[ $1 =~ ^/root/(.*)$ ]];       then printf '~/%s' "${BASH_REMATCH[1]}"
  else printf '%s' "$1"
  fi
}

# =============================================================================
# A tool's own config files, named in tools.conf. They live in YOUR config
# folder (P_USER_CONF): private, never visible inside a sandbox, protected
# from rw like tools.conf itself.
#   policy  = FILE   this tool's exec rules, INSTEAD of policy.conf
#   secrets = FILE   this tool's secrets rules, INSTEAD of your secrets.conf
#                    (the built-in list and the admin's stay)
# =============================================================================
# conf_ref NAME  ->  the full path of config file NAME, or an error message
#   (status 1). NAME = a file name in the config folder (sub-folders ok);
#   no "/", "~", ".." or a symlink pointing out of the folder.
conf_ref() {
  local n=$1 base p
  base=$(readlink -m -- "$P_USER_CONF")
  if [[ -z $n || $n == /* || $n == "~"* || /$n/ == */../* || /$n/ == */./* ]]; then
    echo "'$n': use a file name in $(_show "$base") (no /, ~ or ..)"; return 1
  fi
  p=$(readlink -m -- "$base/$n")
  [[ $p == "$base"/* ]] || { echo "'$n' points out of $(_show "$base")"; return 1; }
  [[ -f $p ]] || { echo "'$n': no such file in $(_show "$base")"; return 1; }
  printf '%s' "$p"
}

# conf_read FILE  ->  CONF_TEXT = the text of FILE (empty if missing). With
# CONF_CACHE=1 (the launcher, which never writes the config) it is read once.
declare -gA _CONF_TEXT=()
conf_read() {
  if [[ ${CONF_CACHE:-0} == 1 && -n ${_CONF_TEXT[$1]+x} ]]; then CONF_TEXT=${_CONF_TEXT[$1]}; return 0; fi
  CONF_TEXT=""
  [[ ! -f $1 ]] || CONF_TEXT=$(<"$1")
  if [[ ${CONF_CACHE:-0} == 1 ]]; then _CONF_TEXT[$1]=$CONF_TEXT; fi
}

# conf_global FILE KEY  ->  REPLY = the global value of KEY (its last line
# above the first [section]), or ""
conf_global() {
  local line sec=no
  REPLY=""
  conf_read "$1"
  local v=""
  while IFS= read -r line; do
    strip "${line%%#*}"; line=$REPLY
    if [[ $line == "["* ]]; then sec=yes; continue; fi
    [[ $sec == no ]] || continue
    if [[ $line == *=* ]]; then strip "${line%%=*}"; [[ $REPLY == "$2" ]] || continue; strip "${line#*=}"; v=$REPLY
    elif [[ $line == "$2" ]]; then v=""; fi
  done <<<"$CONF_TEXT"
  REPLY=$v
}

# One file per tool: <config>/<tools-dir>/NAME.conf, plain `key = value`
# lines (no [header]: the file name is the tool's name). tools.conf holds the
# global lines; a [NAME] section in tools.conf is the OLD form, still read
# (with a warning) until `ai-sandbox-admin list` moves it.
# conf_tools_dir FILE -> the tools folder next to FILE (tools.conf)
conf_tools_dir() { printf '%s/%s' "$(dirname -- "$1")" "$P_TOOLS_DIR"; }
# conf_tool_file FILE NAME -> the file of tool NAME
conf_tool_file() { printf '%s/%s.conf' "$(conf_tools_dir "$1")" "$2"; }

# conf_tools FILE  ->  every tool, one per line: the files in the tools
# folder (sorted), then the [section]s of FILE (old form). A file whose name
# is not a valid tool name is skipped (list_tools says so).
conf_tools() {
  local line f n
  local -A seen=()
  for f in "$(conf_tools_dir "$1")"/*.conf; do
    [[ -f $f ]] || continue
    n=$(basename -- "$f" .conf)
    [[ $n =~ ^[A-Za-z0-9_-]+$ ]] || continue
    seen[$n]=1; printf '%s\n' "$n"
  done
  conf_read "$1"
  while IFS= read -r line; do
    strip "$line"
    if [[ $REPLY =~ ^\[([A-Za-z0-9_-]*)\]$ && -z ${seen[${BASH_REMATCH[1]}]:-} ]]; then
      seen[${BASH_REMATCH[1]}]=1; printf '%s\n' "${BASH_REMATCH[1]}"
    fi
  done <<<"$CONF_TEXT"
}

# conf_has_tool FILE NAME -> NAME is one of conf_tools (no pipe into grep -q:
# with pipefail, conf_tools dies of SIGPIPE when grep stops early)
conf_has_tool() { [[ $'\n'$(conf_tools "$1")$'\n' == *$'\n'"$2"$'\n'* ]]; }

# conf_old_tools FILE -> the tools still written as a [section] of FILE
conf_old_tools() {
  local line
  conf_read "$1"
  while IFS= read -r line; do
    strip "${line%%#*}"
    if [[ $REPLY =~ ^\[([A-Za-z0-9_-]+)\]$ ]]; then printf '%s\n' "${BASH_REMATCH[1]}"; fi
  done <<<"$CONF_TEXT"
}

# conf_err MSG  ->  a config error: on stderr (once per run) and appended to
# the error log in your state folder (if it exists), with time and program.
declare -gA _CONF_ERR_SEEN=()
conf_err() {
  [[ -z ${_CONF_ERR_SEEN[$1]:-} ]] || return 0
  _CONF_ERR_SEEN[$1]=1
  echo "${P_NAME}: config error: $1" >&2
  err_log "$1"
}
# err_log MSG  ->  append to <user-state>/<error-log>, unless it is the same
# as the last entry (the shell hook would repeat it at every shell start)
err_log() {
  local f=$P_USER_STATE/$P_ERROR_LOG last=""
  [[ -d $P_USER_STATE ]] || return 0
  [[ ! -f $f ]] || last=$(tail -n 1 -- "$f" 2>/dev/null) || true
  [[ ${last##*$'\t'} != "$1" ]] || return 0
  printf '%(%F %T)T\t%s\t%s\n' -1 "${0##*/}" "$1" >> "$f" 2>/dev/null || true
}

# Keys a tool may set, and which of them may also be GLOBAL (a default for
# every tool, written above the first [section]; a tool's own line wins).
CONF_KEYS=" exec wrapped exec-newest run type project aisup mic speaker net host-ports open-ports args env-set env-pass exec-allow ro rw rw-file share sync runs policy secrets show-config "
CONF_GLOBAL=" type project aisup mic speaker net host-ports open-ports args env-set env-pass exec-allow ro rw rw-file share sync policy secrets show-config "
CONF_ONCE=" exec-newest run type project aisup mic speaker net policy secrets show-config "     # at most one line each
CONF_NEEDED=" type project aisup "   # must end up with a value (tool or global)
# ... and every tool needs exactly one of: exec (an installed program, wrapped)
# or run (a command that is not installed: started only by `ai-sandbox NAME`)

# conf_set KEY VALUE  ->  checks VALUE against the rule of KEY and adds it to
# the T_* variables; status 1 with REPLY = what is wrong. Uses CONF_SECS
# (every [section] name) for `runs`.
conf_set() {
  local k=$1 raw=$2 v w
  local -a words
  [[ -n $raw ]] || { REPLY="has no value"; return 1; }
  home_of "$raw"; v=$REPLY
  case $k in
    exec|wrapped|exec-newest|ro|rw|rw-file|project)
      if [[ $k == project && $v == cwd ]]; then :
      elif [[ $v != /* ]]; then REPLY="'$raw' is not a full path (use /... or ~/...)"; return 1
      elif [[ $v == *[$'\t\n']* ]]; then REPLY="a path with a tab"; return 1; fi ;;
  esac
  case $k in
    exec)        T_EXECS+=("$v"); [[ -n $T_EXEC ]] || T_EXEC=$v ;;
    wrapped)     T_WRAPS+=("$v"); [[ -n $T_WRAPPED ]] || T_WRAPPED=$v ;;
    exec-newest) T_EXECNEWEST=$v ;;
    run)         # COMMAND [ARGS...]: words split on spaces (no quotes); the
                 # command = a full path (/..., ~/...) or a name on your PATH
                 [[ $raw != *[\'\"\\]* ]] || { REPLY="no quotes or backslashes: the words are split on spaces"; return 1; }
                 read -ra words <<<"$raw"
                 home_of "${words[0]}"; w=$REPLY
                 if [[ $w == /* ]]; then [[ $w != *[$'\t\n']* ]] || { REPLY="a path with a tab"; return 1; }
                 elif [[ ! $w =~ ^[A-Za-z0-9._+-]+$ ]]; then
                   REPLY="'${words[0]}' is not a full path (/..., ~/...) or a program name"; return 1
                 fi
                 T_RUN=("$w" "${words[@]:1}") ;;
    project)     T_PROJECT=$v ;;
    ro)          T_RO+=("$v") ;;
    rw)          T_RW+=("$v") ;;
    rw-file)     T_RWFILE+=("$v") ;;
    type)  [[ $v == cli || $v == gui ]] || { REPLY="must be cli or gui"; return 1; }; T_TYPE=$v ;;
    aisup) [[ $v == yes || $v == no ]]  || { REPLY="must be yes or no"; return 1; };  T_AISUP=$v ;;
    show-config) [[ $v == yes || $v == no ]] || { REPLY="must be yes or no"; return 1; }; T_SHOWCONF=$v ;;
    net)   [[ $v == private || $v == host || $v == none ]] || { REPLY="must be private, host or none"; return 1; }; T_NET=$v ;;
    mic|speaker)
           [[ $v == no || $v == ask || $v == yes ]] || { REPLY="must be no, ask or yes"; return 1; }
           if [[ $k == mic ]]; then T_MIC=$v; else T_SPEAKER=$v; fi ;;
    host-ports|open-ports)
                 read -ra words <<<"${v//,/ }"
                 for w in "${words[@]}"; do
                   [[ $w =~ ^[1-9][0-9]{0,4}$ ]] && (( w <= 65535 )) || { REPLY="'$w' is not a port (1-65535)"; return 1; }
                 done
                 if [[ $k == host-ports ]]; then T_HOSTPORTS+=("${words[@]}"); else T_OPENPORTS+=("${words[@]}"); fi ;;
    args)        read -ra words <<<"$v"; T_ARGS+=("${words[@]}") ;;
    env-set)     [[ $v =~ ^[A-Za-z_][A-Za-z0-9_]*= ]] || { REPLY="use NAME=VALUE"; return 1; }
                 T_ENVSET+=("$v") ;;
    env-pass)    read -ra words <<<"$v"
                 for w in "${words[@]}"; do
                   [[ $w =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || { REPLY="'$w' is not a variable name"; return 1; }
                 done
                 T_ENVPASS+=("${words[@]}") ;;
    exec-allow)  [[ $v == /* || $v == '*'* ]] || { REPLY="a glob of full paths (/... or *...)"; return 1; }
                 T_EXECALLOW+=("$v") ;;
    share|sync)  read -ra words <<<"${v//,/ }"
                 for w in "${words[@]}"; do
                   share_parts "$w" || return 1
                   if [[ $k == share && ${#SHARE_RO[@]} == 0 && ${#SHARE_ENV[@]} == 0 ]]; then
                     REPLY="'$w' has nothing to share, it can only be synced (sync = $w)"; return 1
                   fi
                 done
                 if [[ $k == share ]]; then T_SHARE+=("${words[@]}"); else T_SYNC+=("${words[@]}"); fi ;;
    runs)        read -ra words <<<"${v//,/ }"
                 for w in "${words[@]}"; do
                   [[ " $CONF_SECS " == *" $w "* ]] || { REPLY="no tool [$w]"; return 1; }
                 done
                 T_RUNS+=("${words[@]}") ;;
    policy|secrets)
                 w=$(conf_ref "$raw") || { REPLY=$w; return 1; }
                 if [[ $k == policy ]]; then T_POLICY=$w; else T_SECRETS=$w; fi ;;
    *) REPLY="unknown key (see the top of $P_TOOLS_FILE)"; return 1 ;;
  esac
}

# Desktop settings a tool may share or sync (tools.conf: share = / sync =).
# The items are data, in paths.conf: `shareable` names them, `share-<item>`
# lists their parts (ro:PATH, env:NAME, bus:RULE).
# share_parts ITEM  ->  SHARE_RO / SHARE_ENV / SHARE_BUS = its parts; status 1
# with REPLY = what is wrong (unknown item, a part not understood)
share_parts() {
  local w=$1 var p
  local -a parts
  SHARE_RO=() SHARE_ENV=() SHARE_BUS=()
  if [[ ! $w =~ ^[a-z][a-z0-9-]*$ || " $P_SHAREABLE " != *" $w "* ]]; then
    REPLY="'$w' is not shareable (paths.conf shareable: $P_SHAREABLE)"; return 1
  fi
  var=P_SHARE_${w//-/_}; var=${var^^}
  [[ -n ${!var:-} ]] || { REPLY="paths.conf has no 'share-$w'"; return 1; }
  read -ra parts <<<"${!var}"
  for p in "${parts[@]}"; do
    case $p in
      ro:?*)  home_of "${p#ro:}"
              [[ $REPLY == /* ]] || { REPLY="paths.conf share-$w: '$p' is not a full path"; return 1; }
              SHARE_RO+=("$REPLY") ;;
      env:?*) [[ ${p#env:} =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || { REPLY="paths.conf share-$w: '$p' is not a variable name"; return 1; }
              SHARE_ENV+=("${p#env:}") ;;
      bus:?*) SHARE_BUS+=("${p#bus:}") ;;
      *)      REPLY="paths.conf share-$w: '$p' not understood (ro:PATH, env:NAME or bus:RULE)"; return 1 ;;
    esac
  done
}

# conf_load FILE NAME  ->  fills the T_* variables from section [NAME], with
# the global lines (above the first [section] of each file) for every key the
# tool doesn't set itself. No defaults in the code: CONF_NEEDED keys must get
# a value from one or the other. `key` or `key =` (no value) clears the key:
# in a tool, it drops the global value; lines after it add again.
# Every line is checked; errors go through conf_err.
#   returns 0 = found, 1 = no such section, 2 = error
#   conf_load FILE NAME [TOOLFILE]: TOOLFILE = read the tool's lines from
#   there instead (add/update check a candidate file before saving it); an
#   old [NAME] section of FILE is then ignored. Sets T_FILE = the tool's file
#   (empty for the old form).
declare -gA _CONF_OLD_SEEN=()
conf_load() {
  local file=$1 want=$2 tfile=${3:-} raw line key val section="" found=1 cur=${1##*/} where="" n=0 k loc
  local skip_old=0
  local -A glob=() mine=() cleared=()    # key -> "LOC<US>VALUE" lines; where it was cleared
  local CONF_SECS=" " US=$'\x1f'

  # defaults
  # exec/wrapped may repeat (several programs of one tool), paired in order:
  # T_EXECS[i] is the real program behind the wrapper at T_WRAPS[i].
  # T_EXEC/T_WRAPPED = the first pair (the main program).
  T_SHOWCONF="" T_FILE="" T_RUN=() T_EXEC="" T_TYPE="" T_PROJECT="" T_AISUP="" T_MIC="" T_SPEAKER="" T_NET="" T_WRAPPED="" T_EXECNEWEST="" T_POLICY="" T_SECRETS=""
  T_HOSTPORTS=() T_OPENPORTS=() T_EXECS=() T_WRAPS=() T_RUNS=() T_ARGS=() T_RO=() T_RW=() T_RWFILE=() T_ENVSET=() T_ENVPASS=() T_EXECALLOW=() T_SHARE=() T_SYNC=()

  if [[ -n $tfile ]]; then skip_old=1; else tfile=$(conf_tool_file "$file" "$want"); fi
  [[ -f $tfile ]] || tfile=""
  local t; for t in $(conf_tools "$file"); do CONF_SECS+="$t "; done

  conf_read "$file"
  while IFS= read -r raw; do
    n=$((n + 1))
    strip "${raw%%#*}"; line=$REPLY                # drop comments + spaces
    [[ -n $line ]] || continue

    if [[ $line == "["* ]]; then                   # [section]
      [[ $line =~ ^\[([A-Za-z0-9_-]+)\]$ ]] \
        || { conf_err "$cur:$n: bad section name '$line' (letters, digits, _ and - only)"; return 2; }
      section=${BASH_REMATCH[1]}
      if (( skip_old )) && [[ $section == "$want" ]]; then section="-"; continue; fi
      if [[ $section == "$want" ]]; then
        if (( found == 0 )); then conf_err "$cur:$n: [$want] is defined twice (first in $where)"; return 2; fi
        found=0 where=$cur:$n
      fi
      continue
    fi
    [[ -z $section || $section == "$want" ]] || continue

    if [[ $line == *=* ]]; then
      strip "${line%%=*}"; key=$REPLY
      strip "${line#*=}"; val=$REPLY
    else key=$line val=""; fi                      # `key` alone = `key =`
    [[ $CONF_KEYS == *" $key "* ]] || { conf_err "$cur:$n: unknown key '$key' (see the top of $P_TOOLS_FILE)"; return 2; }
    if [[ -z $section ]]; then                     # global
      [[ $CONF_GLOBAL == *" $key "* ]] || { conf_err "$cur:$n: '$key' can't be global: it belongs in a tool's [section]"; return 2; }
      if [[ -z $val ]]; then glob[$key]=""; else glob[$key]+="$cur:$n$US$val"$'\n'; fi
    else
      if [[ -z $val ]]; then mine[$key]="" cleared[$key]=$cur:$n; else mine[$key]+="$cur:$n$US$val"$'\n'; fi
    fi
  done <<<"$CONF_TEXT"

  # the tool's own file: its lines, as if they were its [section]
  if [[ -n $tfile ]]; then
    if (( found == 0 )); then
      conf_err "$where: [$want] is also $(_show "$tfile") — keep one (ai-sandbox-admin list moves the old [section])"; return 2
    fi
    cur=${tfile##*/} n=0 found=0 where=${tfile##*/}
    T_FILE=$tfile
    conf_read "$tfile"
    while IFS= read -r raw; do
      n=$((n + 1))
      strip "${raw%%#*}"; line=$REPLY
      [[ -n $line ]] || continue
      [[ $line != "["* ]] || { conf_err "$cur:$n: no [sections] in a tool's file: it is [$want] by its name"; return 2; }
      if [[ $line == *=* ]]; then
        strip "${line%%=*}"; key=$REPLY
        strip "${line#*=}"; val=$REPLY
      else key=$line val=""; fi
      [[ $CONF_KEYS == *" $key "* ]] || { conf_err "$cur:$n: unknown key '$key' (see the top of $P_TOOLS_FILE)"; return 2; }
      if [[ -z $val ]]; then mine[$key]="" cleared[$key]=$cur:$n; else mine[$key]+="$cur:$n$US$val"$'\n'; fi
    done <<<"$CONF_TEXT"
  elif (( found == 0 )) && [[ ${CONF_HINTS:-1} != 0 && -z ${_CONF_OLD_SEEN[$want]:-} ]]; then
    _CONF_OLD_SEEN[$want]=1
    warn "[$want] is still a [section] of $P_TOOLS_FILE (old form): '$P_ADMIN list' moves it to $P_TOOLS_DIR/$want.conf"
  fi
  (( found == 0 )) || return 1

  for k in "${!glob[@]}"; do [[ -n ${mine[$k]+x} ]] || mine[$k]=${glob[$k]}; done
  for k in $CONF_NEEDED; do
    [[ -z ${mine[$k]:-} ]] || continue
    if [[ -n ${cleared[$k]:-} ]]; then
      conf_err "${cleared[$k]} [$want]: '$k' is cleared, but it needs a value"
    else
      if [[ $CONF_GLOBAL == *" $k "* ]]; then
        conf_err "$where [$want]: '$k' has no value: set it for the tool or as a global line in $P_TOOLS_FILE"
      else conf_err "$where [$want]: '$k' has no value: set it in [$want]"; fi
    fi
    return 2
  done
  for k in "${!mine[@]}"; do
    if [[ $CONF_ONCE == *" $k "* && ${mine[$k]} == *$'\n'?* ]]; then
      conf_err "${mine[$k]%%"$US"*} [$want]: '$k' is set twice"; return 2
    fi
    while IFS=$US read -r loc val; do
      [[ -n $loc ]] || continue
      conf_set "$k" "$val" || { conf_err "$loc [$want]: $k = $val: $REPLY"; return 2; }
    done <<<"${mine[$k]}"
  done
  # exec (installed, wrapped) or run (not installed): one of them
  if (( ${#T_RUN[@]} )); then
    for k in exec wrapped exec-newest; do
      [[ -z ${mine[$k]:-} ]] || { conf_err "${mine[$k]%%"$US"*} [$want]: '$k' and 'run' don't go together: run = a command that is not installed, exec = an installed program"; return 2; }
    done
  elif [[ -z $T_EXEC ]]; then
    conf_err "$where [$want]: no 'exec' (an installed program) or 'run' (a command that is not installed)"; return 2
  fi
  # (exec/wrapped keep the order they were written in: pairs)
  if (( (${#T_EXECS[@]} > 1 || ${#T_WRAPS[@]} > 1) && ${#T_EXECS[@]} != ${#T_WRAPS[@]} )); then
    conf_err "$where [$want]: ${#T_EXECS[@]} 'exec' but ${#T_WRAPS[@]} 'wrapped' lines — each wrapped program needs its own exec"
    return 2
  fi
  conf_shared_hints "$file" "$want"
  return 0
}

# =============================================================================
# Secrets that are never exposed inside the sandbox, whatever tools.conf says.
# Used by the launcher (refuses) and by `ai-sandbox-admin add` (hints).
#   <lib>/secrets.list            the built-in list (data, not code), installed
#                                 root-owned 644 next to lib.sh
#   /etc/ai-sandbox/secrets.conf  admin additions/exceptions (root-owned;
#                                 created empty by a root install)
#   ~/.config/ai-sandbox/secrets.conf  your own additions (created at first use):
#                                 root install: 'deny' only (it is yours, so
#                                 it may only ADD secrets); user install:
#                                 'deny' and 'allow'
# All are only trusted if safe: see secrets_file_safe. FAIL CLOSED: if the
# list is missing, unsafe, empty or has a line we don't understand, nothing
# starts (a missing list must never mean "no secrets").
# =============================================================================
SECRETS_ROOT_LIB=$P_SYSTEM_LIB
SECRETS_CONF=$P_SYSTEM_ETC/$P_SECRETS_CONF
SECRETS_USER_CONF=$P_USER_CONF/$P_SECRETS_CONF

# secrets_file_safe FILE STRICT  ->  prints why FILE can't be trusted (exit 1),
# or nothing (exit 0). Safe = a regular file (after resolving symlinks), owned
# by root (STRICT=yes) or by root/you (STRICT=no), not group/world-writable,
# and so is every folder above it (a sticky root-owned folder like /tmp is ok).
secrets_file_safe() {
  local f d owner mode ok_owner
  f=$(readlink -f -- "$1" 2>/dev/null) || { echo "$1: cannot resolve"; return 1; }
  [[ -f $f ]] || { echo "$1: missing or not a regular file"; return 1; }
  d=$f
  while :; do
    read -r owner mode < <(stat -c '%u %a' -- "$d") || { echo "$d: cannot stat"; return 1; }
    ok_owner=no
    if (( owner == 0 )); then ok_owner=yes
    elif [[ $2 == no ]] && (( owner == EUID )); then ok_owner=yes; fi
    [[ $ok_owner == yes ]] || { echo "$d is owned by uid $owner, not root"; return 1; }
    if (( (8#$mode & 8#022) != 0 )); then
      if [[ -d $d ]] && (( (8#$mode & 8#1000) != 0 && owner == 0 )); then :   # sticky root dir
      else echo "$d is writable by group/others (mode $mode)"; return 1; fi
    fi
    [[ $d == / ]] && break
    d=$(dirname -- "$d")
  done
  return 0
}

# secrets_parse FILE WORDS  ->  applies "deny PATH" / "allow PATH" lines of
# FILE to SECRETS. WORDS = the words FILE may use ("deny" or "deny allow").
# Any other line is an error (exit 1, message on stderr).
secrets_parse() {
  local file=$1 words=" $2 " n=0 line verb path s
  local -a keep
  while IFS= read -r line || [[ -n $line ]]; do
    n=$((n + 1))
    strip "${line%%#*}"; line=$REPLY
    [[ -n $line ]] || continue
    verb=${line%%[[:space:]]*}
    strip "${line#"$verb"}"; path=$REPLY
    if [[ $words != *" $verb "* || -z $path ]]; then
      echo "$P_NAME: $file line $n: not understood: '$line' (use:${words% })" >&2; return 1
    fi
    home_of "$path"; path=$REPLY
    [[ $path == /* ]] || { echo "$P_NAME: $file line $n: '$path' is not a full path (use ~/... or /...)" >&2; return 1; }
    case $verb in
      deny)  SECRETS+=("$path") ;;
      allow) keep=(); for s in "${SECRETS[@]}"; do [[ $s == "$path" ]] || keep+=("$s"); done
             SECRETS=("${keep[@]}") ;;
    esac
  done < "$file"
}

# secrets_load LIBDIR [USERFILE]  ->  fills SECRETS (global array), or dies.
# USERFILE = a tool's own `secrets = FILE`, used INSTEAD of your secrets.conf
# (same rules: root install = 'deny' only). The built-in list and the admin's
# file always apply.
# STRICT (only root may own the files) for a root install; a user install or
# the source folder may also be owned by you (and so is NOT protected).
secrets_load() {
  local lib=$1 user=${2:-$SECRETS_USER_CONF} strict=no why
  [[ $(readlink -m -- "$lib") == "$SECRETS_ROOT_LIB" ]] && strict=yes
  SECRETS=()
  local list=$lib/$P_SECRETS_LIST
  why=$(secrets_file_safe "$list" "$strict") \
    || die "refusing to start: the secrets list can't be trusted: $why (reinstall: bash install.sh)"
  secrets_parse "$list" deny || die "refusing to start: fix $list"
  (( ${#SECRETS[@]} )) || die "refusing to start: $list has no 'deny' lines"
  # yours first, the admin's last: /etc has the final word
  if [[ -e $user || -L $user ]]; then
    why=$(secrets_file_safe "$user" no) \
      || die "refusing to start: $user can't be trusted: $why (chmod 600 it)"
    if [[ $strict == yes ]]; then
      secrets_parse "$user" deny \
        || die "refusing to start: fix $user (root install: it may only add 'deny' lines; exceptions go in $SECRETS_CONF)"
    else
      secrets_parse "$user" "deny allow" || die "refusing to start: fix $user"
    fi
  fi
  if [[ -e $SECRETS_CONF || -L $SECRETS_CONF ]]; then
    why=$(secrets_file_safe "$SECRETS_CONF" yes) \
      || die "refusing to start: $SECRETS_CONF can't be trusted: $why (it must be root-owned, not group/world-writable)"
    secrets_parse "$SECRETS_CONF" "deny allow" || die "refusing to start: fix $SECRETS_CONF"
  fi
  return 0
}

# secrets_conf_template etc|user-root|user  ->  the commented starting text of
# a secrets.conf (no rules: an untouched template changes nothing)
secrets_conf_template() {
  local words="deny PATH | allow PATH"
  [[ $1 == user-root ]] && words="deny PATH"
  printf '%s\n' \
    "# secrets.conf — your own additions to the built-in secrets list" \
    "# (<lib>/secrets.list, replaced on every reinstall; this file never is)." \
    "# Paths here are NEVER visible inside the sandbox, whatever tools.conf says." \
    "#" \
    "# One rule per line:  $words      (~ = the home of whoever runs the tool)" \
    "#   deny ~/.config/mytool     hide this too"
  case $1 in
    etc)  printf '%s\n' "#   allow ~/.pki              un-hide a built-in entry (exact path only)" \
            "#" "# Must stay root-owned and not group/world-writable, or NO tool starts." ;;
    user) printf '%s\n' "#   allow ~/.pki              un-hide a built-in entry (exact path only)" \
            "#" "# User install: this file is yours, so anything running as you can edit it." ;;
    user-root) printf '%s\n' "#" "# Root install: this file is yours, so it may only ADD secrets ('deny')." \
            "# To un-hide a built-in entry, ask root to put 'allow PATH' in $SECRETS_CONF." ;;
  esac
  printf '%s\n' "# If this file has a line it doesn't understand, NO tool starts." ""
}

# ensure_secrets_conf FILE KIND MODE  ->  creates FILE from the template if it
# doesn't exist yet (never overwrites: it is yours)
ensure_secrets_conf() {
  [[ -e $1 || -L $1 ]] && return 0
  secrets_conf_template "$2" | act_write "$1" "$3" || return 1
  echo "created:    $1" >&2
}

touches_secret() {     # touches_secret PATH -> prints the secret it would expose
  local w s
  w=$(readlink -m -- "$1")
  for s in "${SECRETS[@]}"; do
    if [[ $w == "$s" || $w == "$s"/* || $s == "$w"/* ]]; then echo "$s"; return 0; fi
  done
  return 1
}

# conf_data_paths FILE  ->  "section<TAB>path" for every rw, rw-file and ro
# line: the data dirs each tool owns
conf_data_paths() {
  local line section="" f n
  for f in "$(conf_tools_dir "$1")"/*.conf; do
    [[ -f $f ]] || continue
    n=$(basename -- "$f" .conf)
    [[ $n =~ ^[A-Za-z0-9_-]+$ ]] || continue
    conf_read "$f"
    while IFS= read -r line; do
      strip "${line%%#*}"; line=$REPLY
      [[ $line == *=* ]] || continue
      strip "${line%%=*}"
      case $REPLY in
        rw|rw-file|ro) strip "${line#*=}"; home_of "$REPLY"; printf '%s\t%s\n' "$n" "$REPLY" ;;
      esac
    done <<<"$CONF_TEXT"
  done
  conf_read "$1"
  while IFS= read -r line; do
    strip "${line%%#*}"; line=$REPLY
    if [[ $line =~ ^\[([A-Za-z0-9_-]+)\]$ ]]; then section=${BASH_REMATCH[1]}; continue; fi
    [[ -n $section && $line == *=* ]] || continue
    strip "${line%%=*}"
    case $REPLY in
      rw|rw-file|ro) strip "${line#*=}"; home_of "$REPLY"; printf '%s\t%s\n' "$section" "$REPLY" ;;
    esac
  done <<<"$CONF_TEXT"
}

# conf_shared_hints FILE NAME  ->  several tools may use the same files (e.g.
# vscode and copilot both rw = ~/.copilot). That is allowed; this only notes
# each rw, rw-file, ro or fixed project of [NAME] that is, contains or sits
# inside a path another tool lists. The notes are collected in SHARED_HINTS
# (path -> tools) and printed once, as the last lines: shared_hints_flush.
# Silent when CONF_HINTS=0 (the launcher: it would say it at every start).
# Symlinks are resolved first. Uses the T_* variables conf_load just filled.
declare -gA SHARED_HINTS=()
conf_shared_hints() {
  [[ ${CONF_HINTS:-1} != 0 ]] || return 0
  local file=$1 want=$2 w rw owner path rp key t
  local -a mine=("${T_RW[@]}" "${T_RWFILE[@]}" "${T_RO[@]}")
  if [[ -n $T_PROJECT && $T_PROJECT != cwd ]]; then mine+=("$T_PROJECT"); fi
  while IFS=$'\t' read -r owner path; do
    [[ $owner == "$want" ]] && continue
    rp=$(readlink -m -- "$path")
    for w in "${mine[@]}"; do
      rw=$(readlink -m -- "$w")
      if [[ $rw == "$rp" || $rw == "$rp"/* || $rp == "$rw"/* ]]; then
        key=$rw; (( ${#rp} <= ${#rw} )) || key=$rp     # the part both see: the inner path
        for t in "$want" "$owner"; do
          [[ " ${SHARED_HINTS[$key]:-} " == *" $t "* ]] || SHARED_HINTS[$key]+=" $t"
        done
      fi
    done
  done < <(conf_data_paths "$file")
  return 0
}

# shared_hints_flush  ->  "hint: PATH is shared with [a,b,...]" per shared
# path (sorted), on stderr, then forget them
shared_hints_flush() {
  local p t
  local -a tools
  for p in "${!SHARED_HINTS[@]}"; do
    read -ra tools <<<"${SHARED_HINTS[$p]}"
    printf 'hint: %s is shared with [%s]\n' "$(_show "$p")" "$(IFS=,; echo "${tools[*]}")"
  done | sort >&2
  SHARED_HINTS=()
}

# is_wrapper FILE  ->  true if FILE is a wrapper script written by ai-sandbox-admin
# (reads only the first 256 bytes, so it is cheap even on big binaries)
is_wrapper() {
  [[ -f $1 && ! -L $1 ]] || return 1
  local head
  head=$(head -c 256 "$1" 2>/dev/null | tr -d '\0')
  [[ $head == *"# $P_WRAPPER_TAG"* ]]
}

# ensure_conf CONF_DIR DEFAULTS_DIR  ->  create the user's config from the
# defaults the first time (private: only the user can read/write it)
ensure_conf() {
  local conf=$1 defs=$2 f
  act_mkdir "$conf" 700
  act_mkdir "$conf/$P_TOOLS_DIR" 700
  for f in "$P_TOOLS_FILE" "$P_POLICY_FILE"; do
    if [[ ! -f $conf/$f ]]; then
      [[ -f $defs/$f ]] || die "default $f not found in $defs"
      act_install "$defs/$f" "$conf/$f" 600
      echo "created:    $conf/$f" >&2
    fi
  done
  local kind=user
  [[ $(readlink -m -- "$defs") == "$SECRETS_ROOT_LIB" ]] && kind=user-root
  ensure_secrets_conf "$conf/$P_SECRETS_CONF" "$kind" 600
}

# tool_status  ->  status of the tool conf_load just loaded (real paths):
#   boxed       every program is our wrapper, real program in place
#   not-synced  in tools.conf, but a program is not wrapped yet: runs UNSANDBOXED
#   replaced    an update wrote a new program over the wrapper: runs UNSANDBOXED
#               until the next shell start (hook) or `ai-sandbox-admin list`
#   orphan      wrapper still there, real program gone (package removed?)
#   missing     neither the program nor the real one exists
#   command     run = ...: not installed, nothing to wrap; only
#               `ai-sandbox NAME` starts it (always sandboxed)
tool_status() {
  local i w pre st=boxed rank=0 r s
  (( ! ${#T_RUN[@]} )) || { echo command; return; }
  (( ${#T_WRAPS[@]} )) || { echo not-synced; return; }
  for i in "${!T_WRAPS[@]}"; do
    w=${T_WRAPS[i]} pre=${T_EXECS[i]}
    if is_wrapper "$w"; then
      if [[ -e $pre || -L $pre ]]; then continue; fi
      r=5 s=orphan
    elif [[ -e $w || -L $w ]]; then
      if [[ -e $pre || -L $pre ]]; then r=4 s=replaced; else r=3 s=not-synced; fi
    elif [[ -e $pre || -L $pre ]]; then r=3 s=not-synced      # wrapper deleted
    else r=2 s=missing; fi
    if (( r > rank )); then rank=$r st=$s; fi
  done
  echo "$st"
}

# removed_tools  ->  "NAME<TAB>RUN" for every `ai-sandbox-admin remove NAME`
# in the action log that is not undone (newest first)
removed_tools() {
  local log; log=$(act_state_dir)/$P_LOG_FILE
  [[ -f $log ]] || return 0
  awk -F'\t' -v adm="$P_ADMIN" '
    $1 == "RUN"  { if (index($5, adm " remove ") == 1 && $5 ~ / remove [A-Za-z0-9_-]+ *$/) { split($5, a, " "); name[$2] = a[3]; order[++n] = $2 }; next }
    $1 == "UNDO" { undone[$2]++; next }
                 { changes[$1]++ }
    END { for (i = n; i >= 1; i--) { r = order[i]
            if (changes[r] > undone[r] && !(name[r] in seen)) { seen[name[r]] = 1; print name[r] "\t" r } } }
  ' "$log"
}

# _show PATH -> PATH with your home shown as ~ (display only)
_show() { if [[ $1 == "$HOME"/* ]]; then printf '~/%s' "${1#"$HOME"/}"; else tildify "$1"; fi; }

# list_tools FILE  ->  every tool with its status and what it may see;
#   sets LIST_TODO = number of tools that `sync` can fix (not-synced/replaced)
list_tools() {
  local n st w more r name run f pad="                                    "
  local -A seen=() used=()
  LIST_TODO=0
  for f in "$(conf_tools_dir "$1")"/*.conf; do
    [[ -f $f && ! $(basename -- "$f" .conf) =~ ^[A-Za-z0-9_-]+$ ]] || continue
    warn "skipped $(_show "$f"): a tool's file is NAME.conf (letters, digits, _ and - only)"
  done
  printf '  %-12s %-4s %-11s %s\n' TOOL TYPE STATUS PROGRAM
  for n in $(conf_tools "$1"); do
    seen[$n]=1
    conf_load "$1" "$n" || { f=$(conf_tool_file "$1" "$n"); [[ -f $f ]] || f=$1
                           printf '  %-12s %-4s %-11s %s\n' "$n" - broken "fix it in $(_show "$f")"; used[broken]=1; continue; }
    st=$(tool_status); used[$st]=1
    [[ $st != not-synced && $st != replaced ]] || LIST_TODO=$((LIST_TODO + 1))
    w=${T_WRAPPED:-${T_EXEC:-?}}
    more=""; (( ${#T_WRAPS[@]} < 2 )) || more="  (+$(( ${#T_WRAPS[@]} - 1 )) more)"
    if (( ${#T_RUN[@]} )); then w="${T_RUN[*]}"; more="  (start: $P_NAME $n)"; fi
    printf '  %-12s %-4s %-11s %s%s\n' "$n" "$T_TYPE" "$st" "$(_show "$w")" "$more"
    # what it may see (paths shown with ~)
    local -a see=("project $(_show "$T_PROJECT")")
    for r in "${T_RW[@]}";     do see+=("rw $(_show "$r")"); done
    for r in "${T_RWFILE[@]}"; do see+=("rw-file $(_show "$r")"); done
    for r in "${T_RO[@]}";     do see+=("ro $(_show "$r")"); done
    (( ${#T_RUNS[@]} )) && see+=("runs ${T_RUNS[*]}")
    [[ $T_AISUP != yes ]] || see+=("aisup")
    see+=("mic ${T_MIC:-$P_AUDIO_UNSET (not set)}" "speaker ${T_SPEAKER:-$P_AUDIO_UNSET (not set)}")
    see+=("net ${T_NET:-$P_NET_UNSET (not set)}")
    if [[ $T_NET == private ]]; then
      (( ${#T_HOSTPORTS[@]} )) && see+=("host-ports ${T_HOSTPORTS[*]}")
      (( ${#T_OPENPORTS[@]} )) && see+=("open-ports ${T_OPENPORTS[*]}")
    fi
    [[ -z $T_POLICY ]]  || see+=("policy $(basename "$T_POLICY")")
    [[ -z $T_SECRETS ]] || see+=("secrets $(basename "$T_SECRETS")")
    local line="" x
    for x in "${see[@]}"; do
      if (( ${#line} + ${#x} > 60 )) && [[ -n $line ]]; then printf '  %.30s%s\n' "$pad" "$line"; line=""; fi
      line+="${line:+ · }$x"
    done
    [[ -z $line ]] || printf '  %.30s%s\n' "$pad" "$line"
  done
  while IFS=$'\t' read -r name run; do
    [[ -n $name && -z ${seen[$name]:-} ]] || continue
    printf '  %-12s %-4s %-11s %s\n' "$name" - removed "back with:  $P_UNDO $run"; used[removed]=1
  done < <(removed_tools)

  # legend: only the statuses shown
  echo
  [[ -z ${used[boxed]:-} ]]      || echo "  boxed       sandboxed: every caller gets the sandbox"
  [[ -z ${used[not-synced]:-} ]] || echo "  not-synced  in tools.conf but not wrapped yet: runs UNSANDBOXED"
  [[ -z ${used[replaced]:-} ]]   || echo "  replaced    an update put a new program over the wrapper: runs UNSANDBOXED"
  [[ -z ${used[orphan]:-} ]]     || echo "  orphan      real program gone (package removed?): $P_ADMIN remove <tool>"
  [[ -z ${used[missing]:-} ]]    || echo "  missing     the program is not installed"
  [[ -z ${used[command]:-} ]]    || echo "  command     not installed (run =): nothing wrapped, start it with  $P_NAME <tool>"
  [[ -z ${used[removed]:-} ]]    || echo "  removed     taken out with '$P_ADMIN remove' (its data is kept)"
  [[ -z ${used[broken]:-} ]]     || echo "  broken      error in $P_TOOLS_FILE or a file it names (policy, secrets)"
  return 0
}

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
  [[ -f $2/lib.sh && -f $2/paths.conf ]] || return 0
  cmp -s "$1" "$ACT_DIR/$P_UNDO" || install -m 755 "$1" "$ACT_DIR/$P_UNDO"
  for f in lib.sh paths.conf; do cmp -s "$2/$f" "$ACT_DIR/$f" || install -m 644 "$2/$f" "$ACT_DIR/$f"; done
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
