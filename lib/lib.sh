# lib.sh — loads the shared helpers of the sandbox scripts, in dependency order.
# The modules sit next to this file: installed flat in the lib folder, and the
# source tree stages them into build/ (stage.sh). Sourced, never run on its own.
_LIB_DIR=$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")
for _m in core paths conf secrets actlog; do source "$_LIB_DIR/$_m.sh"; done
unset _m _LIB_DIR
