#!/usr/bin/env bash
# install.sh — THE way to install (stages build/, then runs the admin's install)
#   as root (preferred, e.g. `su -`): system-wide in /usr/local, root-owned
#   as a normal user:                 into ~/.local
HERE="$(dirname "$(readlink -f "$0")")"
bash "$HERE/stage.sh" || exit 1          # build/: the flat layout the scripts read
source "$HERE/build/lib.sh"              # paths.conf: the admin script's path
exec bash "$HERE/$P_SRC_ADMIN" install
