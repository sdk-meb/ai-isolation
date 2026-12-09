# paths.sh — loads paths.conf: every name, folder and program the scripts use.
# Part of lib.sh: sourced by lib.sh, never run on its own.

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
