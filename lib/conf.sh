# conf.sh — tool configuration: tools.conf (globals), tools.d/<tool>.conf (one per tool),
# the runs = merge, and the list of tools. Part of lib.sh: sourced by lib.sh, never run on its own.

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
    echo "'$n': use a file name in $(tildify "$base") (no /, ~ or ..)"; return 1
  fi
  p=$(readlink -m -- "$base/$n")
  [[ $p == "$base"/* ]] || { echo "'$n' points out of $(tildify "$base")"; return 1; }
  [[ -f $p ]] || { echo "'$n': no such file in $(tildify "$base")"; return 1; }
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

# conf_global FILE KEY  ->  REPLY = the global value of KEY (its last line), or ""
conf_global() {
  local line v=""
  REPLY=""
  conf_read "$1"
  while IFS= read -r line; do
    strip "${line%%#*}"; line=$REPLY
    if [[ $line == *=* ]]; then strip "${line%%=*}"; [[ $REPLY == "$2" ]] || continue; strip "${line#*=}"; v=$REPLY
    elif [[ $line == "$2" ]]; then v=""; fi
  done <<<"$CONF_TEXT"
  REPLY=$v
}

# =============================================================================
# tools.conf holds the global lines; each tool has its own file in tools.d/
# (NAME.conf, plain `key = value` lines, no [header]: the file name is the name).
# =============================================================================
# conf_tools_dir FILE -> the tools folder next to FILE (tools.conf)
conf_tools_dir() { printf '%s/%s' "$(dirname -- "$1")" "$P_TOOLS_DIR"; }
# conf_tool_file FILE NAME -> the file of tool NAME
conf_tool_file() { printf '%s/%s.conf' "$(conf_tools_dir "$1")" "$2"; }

# conf_tools FILE -> the tool names: the valid NAME.conf files of the tools folder
conf_tools() {
  local f n
  for f in "$(conf_tools_dir "$1")"/*.conf; do
    [[ -f $f ]] || continue
    n=$(basename -- "$f" .conf)
    if [[ $n =~ ^[A-Za-z0-9_-]+$ ]]; then printf '%s\n' "$n"; fi
  done
  return 0
}

# conf_has_tool FILE NAME -> NAME is one of conf_tools (no pipe into grep -q:
# with pipefail, conf_tools dies of SIGPIPE when grep stops early)
conf_has_tool() { [[ $'\n'$(conf_tools "$1")$'\n' == *$'\n'"$2"$'\n'* ]]; }

# conf_tool_kv FILE -> "NAME<TAB>KEY<TAB>VALUE" for every line of every tool's
# file, unchecked: used where a broken tool must still be seen (protections)
conf_tool_kv() {
  local n line k v
  while IFS= read -r n; do
    conf_read "$(conf_tool_file "$1" "$n")"
    while IFS= read -r line; do
      strip "${line%%#*}"; line=$REPLY
      [[ $line == *=* ]] || continue
      strip "${line%%=*}"; k=$REPLY
      strip "${line#*=}"; v=$REPLY
      printf '%s\t%s\t%s\n' "$n" "$k" "$v"
    done <<<"$CONF_TEXT"
  done < <(conf_tools "$1")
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
# every tool, a line of tools.conf; a tool's own line wins).
CONF_KEYS=" exec wrapped exec-newest run type project aisup mic speaker net host-ports open-ports args env-set env-pass exec-allow ro rw rw-file share sync runs policy secrets show-config "
CONF_GLOBAL=" type project aisup mic speaker net host-ports open-ports args env-set env-pass exec-allow ro rw rw-file share sync policy secrets show-config "
CONF_ONCE=" exec-newest run type project aisup mic speaker net policy secrets show-config "     # at most one line each
CONF_NEEDED=" type project aisup "   # must end up with a value (tool or global)
# ... and every tool needs exactly one of: exec (an installed program, wrapped)
# or run (a command that is not installed: started only by `ai-sandbox NAME`)

# conf_set KEY VALUE  ->  checks VALUE against the rule of KEY and adds it to
# the T_* variables; status 1 with REPLY = what is wrong. Uses CONF_TOOLS
# (every tool name) for `runs`.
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
                   [[ " $CONF_TOOLS " == *" $w "* ]] || { REPLY="no tool [$w]"; return 1; }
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

# _split LINE -> _K = its key, _V = its value (`key` alone has no value)
_split() {
  if [[ $1 == *=* ]]; then strip "${1%%=*}"; _K=$REPLY; strip "${1#*=}"; _V=$REPLY
  else _K=$1 _V=""; fi
}

# conf_load FILE NAME [TOOLFILE]  ->  fills the T_* variables for tool NAME.
# The settings come from up to three files, read in this order (for a
# single-value key the later file wins):
#   1. FILE          tools.conf: the global lines
#   2. the runner's  tools.d/<runner>.conf, only when CONF_RUNNER names the tool
#                    that starts NAME with `runs =`; only its global-capable keys
#   3. the tool's    tools.d/NAME.conf, or TOOLFILE (add and update check a
#                    candidate before saving it)
# In each file the lines are read in order:
#   - a list key (rw, ro, args, env-set, ...) adds its values; the values of all
#     files are kept and repeats are dropped (conf_uniq). `key` alone clears the
#     values read so far.
#   - a single-value key (type, project, net, mic, speaker, ...) takes the value
#     of the last file that sets it. `key` alone unsets it. Two lines of it in
#     ONE file are an error ("set twice").
# exec, wrapped, exec-newest, run and runs are not global: they belong to the
# tool itself, so a runner's file never passes them on. CONF_NEEDED keys must
# end up with a value. Every line is checked.
#   returns 0 = loaded, 1 = no such tool, 2 = error (conf_err says where)
conf_load() {
  local file=$1 want=$2 tfile=${3:-} runner=${CONF_RUNNER:-} raw line key val k loc n cur where lf
  local li ly last US=$'\x1f'
  local -A single=() singleloc=() cleared=() lists=() once=()   # lists: key -> "LOC<US>VALUE" lines
  local -a layers=()
  local CONF_TOOLS=" $(conf_tools "$file" | tr '\n' ' ')"   # the tools `runs` may name

  # defaults. exec/wrapped may repeat (several programs of one tool), paired in
  # order: T_EXECS[i] is the real program behind the wrapper at T_WRAPS[i].
  T_SHOWCONF="" T_FILE="" T_RUN=() T_EXEC="" T_TYPE="" T_PROJECT="" T_AISUP="" T_MIC="" T_SPEAKER="" T_NET="" T_WRAPPED="" T_EXECNEWEST="" T_POLICY="" T_SECRETS=""
  T_HOSTPORTS=() T_OPENPORTS=() T_EXECS=() T_WRAPS=() T_RUNS=() T_ARGS=() T_RO=() T_RW=() T_RWFILE=() T_ENVSET=() T_ENVPASS=() T_EXECALLOW=() T_SHARE=() T_SYNC=()

  [[ -n $tfile ]] || tfile=$(conf_tool_file "$file" "$want")
  [[ -f $tfile ]] || return 1
  T_FILE=$tfile
  where=${tfile##*/}

  # the files, lowest priority first
  layers=("$file")
  if [[ -n $runner && $runner != "$want" ]]; then
    lf=$(conf_tool_file "$file" "$runner")
    [[ ! -f $lf ]] || layers+=("$lf")
  fi
  layers+=("$tfile")
  last=$(( ${#layers[@]} - 1 ))

  for li in "${!layers[@]}"; do
    ly=${layers[li]} cur=${layers[li]##*/} n=0
    once=()                                       # single-value keys seen in this file
    conf_read "$ly"
    while IFS= read -r raw; do
      n=$((n + 1)); strip "${raw%%#*}"; line=$REPLY
      [[ -n $line ]] || continue
      loc="$cur:$n"
      if [[ $line == "["* ]]; then
        if (( li == 0 )); then conf_err "$loc: [sections] are not read any more: move the lines of [...] into $P_TOOLS_DIR/<name>.conf (no header)"
        else conf_err "$loc: no [sections] in a tool's file: it is [$want] by its name"; fi
        return 2
      fi
      _split "$line"; key=$_K val=$_V
      [[ $CONF_KEYS == *" $key "* ]] || { conf_err "$loc: unknown key '$key' (see the top of $P_TOOLS_FILE)"; return 2; }
      if (( li == 0 )) && [[ $CONF_GLOBAL != *" $key "* ]]; then
        conf_err "$loc: '$key' can't be global: it belongs in a tool's file"; return 2
      fi
      # a runner's file passes on only what other tools may inherit
      if (( li > 0 && li < last )) && [[ $CONF_GLOBAL != *" $key "* ]]; then continue; fi
      if [[ $CONF_ONCE == *" $key "* ]]; then
        if [[ -z $val ]]; then unset 'single[$key]' 'singleloc[$key]'; cleared[$key]=$loc
        else
          [[ -z ${once[$key]+x} ]] || { conf_err "$loc [$want]: '$key' is set twice"; return 2; }
          once[$key]=1; single[$key]=$val; singleloc[$key]=$loc; unset 'cleared[$key]'
        fi
      elif [[ -z $val ]]; then lists[$key]=""
      else lists[$key]+="$loc$US$val"$'\n'
      fi
    done <<<"$CONF_TEXT"
  done

  # every key the merged settings must have
  for k in $CONF_NEEDED; do
    [[ -z ${single[$k]+x} ]] || continue
    if [[ -n ${cleared[$k]:-} ]]; then conf_err "${cleared[$k]} [$want]: '$k' is cleared, but it needs a value"
    elif [[ $CONF_GLOBAL == *" $k "* ]]; then conf_err "$where [$want]: '$k' has no value: set it for the tool or as a global line in $P_TOOLS_FILE"
    else conf_err "$where [$want]: '$k' has no value"; fi
    return 2
  done
  # exec (installed, wrapped) or run (not installed): one of them
  if [[ -n ${single[run]+x} ]]; then
    for k in exec wrapped exec-newest; do
      { [[ -z ${lists[$k]:-} ]] && [[ -z ${single[$k]+x} ]]; } \
        || { conf_err "$where [$want]: '$k' and 'run' don't go together: run = a command that is not installed, exec = an installed program"; return 2; }
    done
  fi

  # apply: single-value keys first, then the lists in order (repeats dropped below)
  for k in $CONF_ONCE; do
    [[ -n ${single[$k]+x} ]] || continue
    conf_set "$k" "${single[$k]}" || { conf_err "${singleloc[$k]} [$want]: $k = ${single[$k]}: $REPLY"; return 2; }
  done
  for k in $CONF_KEYS; do
    [[ $CONF_ONCE != *" $k "* ]] || continue
    while IFS=$US read -r loc val; do
      [[ -n $loc ]] || continue
      conf_set "$k" "$val" || { conf_err "$loc [$want]: $k = $val: $REPLY"; return 2; }
    done <<<"${lists[$k]:-}"
  done
  if (( ! ${#T_RUN[@]} )) && [[ -z $T_EXEC ]]; then
    conf_err "$where [$want]: no 'exec' (an installed program) or 'run' (a command that is not installed)"; return 2
  fi
  if (( (${#T_EXECS[@]} > 1 || ${#T_WRAPS[@]} > 1) && ${#T_EXECS[@]} != ${#T_WRAPS[@]} )); then
    conf_err "$where [$want]: ${#T_EXECS[@]} 'exec' but ${#T_WRAPS[@]} 'wrapped' lines — each wrapped program needs its own exec"
    return 2
  fi
  conf_uniq
  conf_shared_hints "$file" "$want"
  return 0
}

# The list settings: runs_merge adds to them, conf_uniq drops repeats.
declare -gA LIST_VARS=([rw]=T_RW [rw-file]=T_RWFILE [ro]=T_RO [env-set]=T_ENVSET [env-pass]=T_ENVPASS
  [host-ports]=T_HOSTPORTS [open-ports]=T_OPENPORTS [exec-allow]=T_EXECALLOW [share]=T_SHARE [sync]=T_SYNC)

# _uniq_list VAR KEY -> VAR without repeated values, the first one kept
# (env-set: the first line of each NAME is kept)
_uniq_list() {
  local -n _l=$1
  local -A seen=()
  local -a out=()
  local x id
  for x in "${_l[@]}"; do
    id=$x; [[ $2 == env-set ]] && id=${x%%=*}
    [[ -n ${seen[$id]+x} ]] && continue
    seen[$id]=1; out+=("$x")
  done
  _l=("${out[@]}")
}
conf_uniq() { local k; for k in "${!LIST_VARS[@]}"; do _uniq_list "${LIST_VARS[$k]}" "$k"; done; }

# _lists_kv -> "KEY<TAB>VALUE" for every list setting of the loaded tool
_emit_list() { local -n _src=$2; local x; for x in "${_src[@]}"; do printf '%s\t%s\n' "$1" "$x"; done; }
_lists_kv() { local k; for k in "${!LIST_VARS[@]}"; do _emit_list "$k" "${LIST_VARS[$k]}"; done; }
_add_to() { local -n _t=$1; _t+=("$2"); }

# runs_merge NAME FILE  ->  `runs =` of NAME: each tool it names adds its files,
# env and ports to NAME's lists, because they run inside NAME's sandbox. The
# other tool is loaded in a subshell (NAME's T_* stay); NAME's own lines come
# first and win (conf_uniq). Sets RUNS_GUI=1 when one of them is a gui tool.
runs_merge() {
  local name=$1 file=$2 b k v got
  RUNS_GUI=0
  for b in "${T_RUNS[@]}"; do
    [[ $b != "$name" ]] || continue
    got=$(CONF_RUNNER=$name conf_load "$file" "$b" && { printf 'type\t%s\n' "$T_TYPE"; _lists_kv; }) \
      || die "[$name] runs = $b, but [$b] has config errors (above)"
    while IFS=$'\t' read -r k v; do
      if [[ $k == type ]]; then [[ $v != gui ]] || RUNS_GUI=1
      else _add_to "${LIST_VARS[$k]}" "$v"; fi
    done <<<"$got"
  done
  conf_uniq
}

# conf_data_paths FILE -> "NAME<TAB>PATH" for every rw, rw-file and ro of every
# tool: the data dirs each tool owns
conf_data_paths() {
  local n k v
  conf_tool_kv "$1" | while IFS=$'\t' read -r n k v; do
    case $k in rw|rw-file|ro) home_of "$v"; printf '%s\t%s\n' "$n" "$REPLY" ;; esac
  done
}

# conf_shared_hints FILE NAME  ->  several tools may use the same files (e.g.
# two tools both rw = ~/.shared). That is allowed; this only notes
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
    for w in "${mine[@]}"; do
      if overlaps "$w" "$path"; then
        rw=$(readlink -m -- "$w"); rp=$(readlink -m -- "$path")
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
    printf 'hint: %s is shared with [%s]\n' "$(tildify "$p")" "$(IFS=,; echo "${tools[*]}")"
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


# list_tools FILE  ->  every tool with its status and what it may see;
#   sets LIST_TODO = number of tools that `sync` can fix (not-synced/replaced)
list_tools() {
  local n st w more r name run f pad="                                    "
  local -A seen=() used=()
  LIST_TODO=0
  for f in "$(conf_tools_dir "$1")"/*.conf; do
    [[ -f $f && ! $(basename -- "$f" .conf) =~ ^[A-Za-z0-9_-]+$ ]] || continue
    warn "skipped $(tildify "$f"): a tool's file is NAME.conf (letters, digits, _ and - only)"
  done
  printf '  %-12s %-4s %-11s %s\n' TOOL TYPE STATUS PROGRAM
  for n in $(conf_tools "$1"); do
    seen[$n]=1
    conf_load "$1" "$n" || { f=$(conf_tool_file "$1" "$n"); [[ -f $f ]] || f=$1
                           printf '  %-12s %-4s %-11s %s\n' "$n" - broken "fix it in $(tildify "$f")"; used[broken]=1; continue; }
    st=$(tool_status); used[$st]=1
    [[ $st != not-synced && $st != replaced ]] || LIST_TODO=$((LIST_TODO + 1))
    w=${T_WRAPPED:-${T_EXEC:-?}}
    more=""; (( ${#T_WRAPS[@]} < 2 )) || more="  (+$(( ${#T_WRAPS[@]} - 1 )) more)"
    if (( ${#T_RUN[@]} )); then w="${T_RUN[*]}"; more="  (start: $P_NAME $n)"; fi
    printf '  %-12s %-4s %-11s %s%s\n' "$n" "$T_TYPE" "$st" "$(tildify "$w")" "$more"
    # what it may see (paths shown with ~)
    local -a see=("project $(tildify "$T_PROJECT")")
    for r in "${T_RW[@]}";     do see+=("rw $(tildify "$r")"); done
    for r in "${T_RWFILE[@]}"; do see+=("rw-file $(tildify "$r")"); done
    for r in "${T_RO[@]}";     do see+=("ro $(tildify "$r")"); done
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
