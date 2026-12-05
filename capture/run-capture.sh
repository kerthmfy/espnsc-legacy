#!/bin/sh
# Capture ESPN's live JSON into ./capture-out (or $1).
# A league that starts failing shows up in summary.txt as HTTP-ERROR.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
out=${1:-"$here/capture-out"}
exec python3 "$here/capture.py" "$out"
