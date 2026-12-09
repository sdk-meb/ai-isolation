#!/usr/bin/env bash
# stage.sh — assemble build/: one flat folder with the files the scripts and the
# installer read, in the same layout the install puts in the lib folder.
# install.sh and make run it; the source tree itself is never run directly.
set -euo pipefail
ROOT="$(dirname "$(readlink -f "$0")")"
rm -rf "$ROOT/build"; mkdir -p "$ROOT/build"
cp "$ROOT"/lib/*.sh "$ROOT"/config/* "$ROOT"/share/* "$ROOT/build/"
