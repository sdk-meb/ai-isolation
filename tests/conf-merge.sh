#!/usr/bin/env bash
# =============================================================================
# conf-merge.sh — tests the layered config merge (lib/conf.sh, conf_load).
#
#   bash tests/conf-merge.sh          (or: make test)
#
# Works in a throwaway folder and HOME: your config and state are never read
# or written. The library is copied there the way stage.sh copies it.
# =============================================================================
set -u

ROOT="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/.." && pwd)"
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
export HOME="$T/home"; mkdir -p "$HOME"
unset XDG_CONFIG_HOME XDG_STATE_HOME XDG_DATA_HOME XDG_CACHE_HOME

mkdir -p "$T/lib"
cp "$ROOT"/lib/*.sh "$ROOT"/config/* "$T/lib/"
pass=0 fail=0 OUT="" ERR=""

check() {   # check DESCRIPTION EXPECTED ACTUAL
  if [[ $2 == "$3" ]]; then
    echo "PASS  $1"; pass=$((pass + 1))
  else
    echo "FAIL  $1"; echo "      expected: [$2]"; echo "      got:      [$3]"; fail=$((fail + 1))
  fi
}

# global GLOBAL-LINES...  -> tools.conf: the base defaults, then the given lines
globals() {
  rm -rf "$T/conf"; mkdir -p "$T/conf/tools.d"
  { echo "type = cli"; echo "project = cwd"; echo "aisup = no"
    for l in "$@"; do echo "$l"; done; } > "$T/conf/tools.conf"
}
# tool NAME LINES...  -> tools.d/NAME.conf (a tool gets exec = /bin/true unless
# its lines name an exec of their own)
tool() {
  local name=$1 l has_exec=0; shift
  for l in "$@"; do [[ $l == exec* ]] && has_exec=1; done
  { (( has_exec )) || echo "exec = /bin/true"; for l in "$@"; do echo "$l"; done; } > "$T/conf/tools.d/$name.conf"
}

# load RUNNER TOOL  -> OUT = "rc=..", then the settings; ERR = the error text
load() {
  local out rc
  out=$(
    exec 2>"$T/err"
    source "$T/lib/lib.sh"
    CONF_RUNNER=$1 conf_load "$T/conf/tools.conf" "$2"; echo "rc=$?"
    echo "type=$T_TYPE"; echo "net=$T_NET"; echo "exec=$T_EXEC"
    echo "ro=${T_RO[*]}"; echo "rw=${T_RW[*]}"
  )
  OUT=$out
  ERR=$(<"$T/err")
}
field() { sed -n "s/^$1=//p" <<<"$OUT"; }

# --- lists extend across files, repeats dropped -------------------------------
globals "ro = /g"
tool x "ro = /x"
load "" x
check "list: global and tool values are both kept" "/g /x" "$(field ro)"

globals "rw = /r"
tool x "rw = /r" "rw = /x"
load "" x
check "list: a repeat is dropped (first kept)" "/r /x" "$(field rw)"

# --- a bare key clears what was read before it --------------------------------
globals "ro = /g"
tool x "ro" "ro = /x"
load "" x
check "list: bare key clears the earlier values" "/x" "$(field ro)"

globals "ro = /g"
tool x "ro"
load "" x
check "list: bare key alone leaves the list empty" "" "$(field ro)"

# --- single-value keys: later file wins ----------------------------------------
globals "net = host"
tool x
load "" x
check "single: global value is used when the tool sets none" "host" "$(field net)"

globals "net = host"
tool x "net = none"
load "" x
check "single: the tool's value replaces the global one" "none" "$(field net)"

globals "net = host"
tool x "net"
load "" x
check "single: bare key unsets the global value (needed key: error)" "" "$(field net)"

# --- the same key twice in ONE file is an error ------------------------------
globals
tool x "net = host" "net = none"
load "" x
check "single: twice in one tool file is an error" "2" "$(field rc)"
check "single: the error says 'set twice'" "1" "$(grep -c "set twice" <<<"$ERR")"

globals "net = host" "net = none"
tool x
load "" x
check "single: twice in tools.conf is an error" "2" "$(field rc)"

# --- exec is the tool's own; global keys only are not exec -------------------
globals "exec = /bin/false"
tool x
load "" x
check "exec: a global exec is refused" "2" "$(field rc)"

# --- runner layer: tools.conf < runner.conf < tool.conf ----------------------
globals "rw = /g" "net = host"
tool runner "rw = /runner" "net = none" "ro = /runner-ro" "exec = /bin/false"
tool x "rw = /x" "net = private"
load runner x
check "runner: tool's own single value wins over runner and global" "private" "$(field net)"
check "runner: lists come from global, runner, then tool" "/g /runner /x" "$(field rw)"
check "runner: the runner's exec is not passed on" "/bin/true" "$(field exec)"
check "runner: the runner's list values are passed on" "/runner-ro" "$(field ro)"

load runner runner
check "runner: a tool is not its own runner (its own file only)" "none" "$(field net)"

globals "net = host"
tool runner "net = none"
tool x
load runner x
check "runner: runner's value beats the global one" "none" "$(field net)"

load ghost x
check "runner: a runner with no file is ignored" "0" "$(field rc)"

# --- required keys -------------------------------------------------------------
rm -rf "$T/conf"; mkdir -p "$T/conf/tools.d"
echo "project = cwd" > "$T/conf/tools.conf"; echo "exec = /bin/true" > "$T/conf/tools.d/x.conf"
load "" x
check "required: a missing type is an error" "2" "$(field rc)"
check "required: the error names the key" "1" "$(grep -c "'type' has no value" <<<"$ERR")"

# -----------------------------------------------------------------------------
echo
echo "$pass passed, $fail failed"
(( fail == 0 ))
