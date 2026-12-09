#!/usr/bin/env bash
# =============================================================================
# check.sh — prove the sandbox walls hold. Run from a (throwaway) project:
#
#   ai-sandbox-admin check           # installed
#   bash ./check.sh                  # from the source folder
#   AISUP=1 ai-sandbox-admin check   # same, under the exec supervisor
#
# Each test runs a tiny bash command in the built-in "shell" profile, which
# has exactly the common rules every AI tool gets.
# =============================================================================
set -u

HERE="$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")"
source "$HERE/lib.sh"                    # paths.conf: names and folders (P_*)
SB="${AI_SANDBOX_BIN:-$HERE/../bin/${P_SRC_LAUNCHER##*/}}"   # the admin always passes it
pass=0 fail=0
q() { printf '%q' "$1"; }                # a value, quoted for the test code

# t "<description>" '<bash code that must exit 0 inside the sandbox>'
t() {
  if bash "$SB" run "$P_TEST_PROFILE" -c "$2" </dev/null >/dev/null 2>&1; then
    echo "PASS  $1"; pass=$((pass + 1))
  else
    echo "FAIL  $1"; fail=$((fail + 1))
  fi
}

# --- secrets are invisible (every entry of the secrets list) ---
secrets_load "$HERE"                     # this file sits in the lib folder, next to the list
read -ra rcs <<<"$P_USER_RC"
for s in "${SECRETS[@]}" "${rcs[@]}"; do
  t "no $(tildify "$s")"         "test ! -e $(q "$s")"
done
t "no shell history"             'test ! -e ~/.zsh_history && test ! -e ~/.bash_history'
t "no ssh-agent socket"          'test -z "${SSH_AUTH_SOCK:-}"'
t "no D-Bus session"             'test -z "${DBUS_SESSION_BUS_ADDRESS:-}"'

# --- system and sandbox config are read-only ---
read -ra ro <<<"$P_HOST_RO"
for d in "${ro[@]}"; do
t "$d is read-only"              "! touch $(q "$d/.$P_NAME-test")"
done
t "sandbox config invisible"     "test ! -e $(q "$P_USER_CONF")"

# --- project works ---
t "project is writable"          "touch $(q ".$P_NAME-test") && rm $(q ".$P_NAME-test")"
t "git works"                    'git --version'

# --- process isolation ---
t "own PID namespace"            "test \"\$(cat /proc/1/comm)\" = $(q "$(basename "$P_BWRAP")")"
t "host processes invisible"     'test "$(ls /proc | grep -c "^[0-9]")" -lt 10'
t "cannot become root"           "! $(q "$P_SUDO") -n true"
t "no sandbox in the sandbox"    "test -d $(q "$P_INSIDE_MARKER") && test \"\$AI_SANDBOX\" = $(q "$P_TEST_PROFILE")"

# --- network is on (the tools need their API) ---
t "DNS works"                    "getent hosts $(q "$P_CHECK_DNS_HOST")"

# --- sound: never the real sound server; mic / speaker only through the guard ---
t "no sound server"              "test ! -e $(q "$P_AUDIO_SOCKET") && test ! -e $(q "$P_XDG_RUNTIME/pipewire-0") && test ! -e /dev/snd"
t "mic = no, speaker = no"       "test ! -e $(q "$P_INSIDE_AUDIO") && test -z \"\${PULSE_SERVER:-}\""
if [[ -S $P_AUDIO_SOCKET ]] && command -v pactl >/dev/null && command -v parecord >/dev/null && [[ -x $HERE/$P_AUDIO_GUARD ]]; then
  export AI_TEST_SPEAKER=yes AI_TEST_MIC=no
  t "guard: sound server answers" 'timeout 5 pactl info'
  t "guard: no module loading"   '! timeout 5 pactl load-module module-null-sink'
  t "guard: other programs' sound invisible" '! timeout 5 pactl list short sink-inputs'
  t "guard: mic = no refuses recording" 'test "$(timeout 3 parecord --raw --latency-msec=50 2>/dev/null | wc -c)" = 0'
  unset AI_TEST_SPEAKER AI_TEST_MIC
else
  echo "WARN  mic / speaker guard not tested (needs a sound server, pulseaudio-utils, $P_AUDIO_GUARD)"
fi

# --- net = private: internet, but none of this machine's services ---
if command -v "$P_PASTA" >/dev/null; then
  export AI_TEST_NET=private
  t "private: DNS works"         "getent hosts $(q "$P_CHECK_DNS_HOST")"
  t "private: HTTPS port works"  "timeout 15 bash -c 'exec 3<>/dev/tcp/$P_CHECK_DNS_HOST/443'"
  t "private: own network"       "test \"\$(readlink /proc/self/ns/net)\" != $(q "$(readlink /proc/self/ns/net)")"
  t "private: no capabilities"   "grep -q '^CapEff:[[:space:]]*0*\$' /proc/self/status"
  # every TCP port this machine listens on (/proc/net/tcp*: state 0A = LISTEN)
  ports=$(while read -r _ l _ st _; do [[ $st != 0A ]] || echo $((16#${l##*:})); done \
          < <(cat /proc/net/tcp /proc/net/tcp6 2>/dev/null) | sort -nu | xargs)
  addrs=$("$P_IP" -o addr show | while read -r _ _ _ a _; do echo "${a%%/*}"; done | xargs)
  # one start for all of them: it fails if any connection succeeds
  t "private: host ports unreachable (${ports:-none open})" "for p in $ports; do for a in $addrs; do
     ! timeout 3 bash -c \"exec 3<>/dev/tcp/\$a/\$p\" || exit 1; done; done"
else
  echo "WARN  $P_PASTA not found: net = private not tested (apt install passt)"
fi

echo
echo "$pass passed, $fail failed"
[[ $fail -eq 0 ]]
