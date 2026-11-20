#!/usr/bin/env bash
# install.sh — THE way to install (runs the source copy:  ai-sandbox-admin.sh install)
#   as root (preferred, e.g. `su -`): system-wide in /usr/local, root-owned
#   as a normal user:                 into ~/.local
HERE="$(dirname "$(readlink -f "$0")")"
source "$HERE/lib.sh"                    # paths.conf: the admin script's name
exec bash "$HERE/$P_SRC_ADMIN" install
