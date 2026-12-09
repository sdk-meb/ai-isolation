#!/usr/bin/env bash
# uninstall.sh — shortcut for:  ai-sandbox-admin uninstall
#   as root: removes the system install   as a user: removes your user install
# The tools' own data (their folders in your home) is never touched.
HERE="$(dirname "$(readlink -f "$0")")"
[[ -f $HERE/build/lib.sh ]] || bash "$HERE/stage.sh" || exit 1
source "$HERE/build/lib.sh"              # paths.conf: where the admin is installed
for a in "$P_SYSTEM_BIN/$P_ADMIN" "$P_USER_BIN/$P_ADMIN" "$HERE/$P_SRC_ADMIN"; do
  [[ -f $a ]] && exec bash "$a" uninstall
done
echo "$P_ADMIN not found" >&2; exit 1
