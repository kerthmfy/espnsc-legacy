#!/bin/sh
# Theos refuses any project path containing spaces:
#   "Your project is located at ..., which contains spaces. Spaces are not
#    supported in the project path. Stop."
# This workspace lives under "PROJECTS THAT I AM MAKING", so builds are staged
# into a space-free temp dir and produced from there.
#
#   ./stage-build.sh            build a release .deb
#   ./stage-build.sh debug      build with the probe log extra-verbose
#
# The .deb lands in /tmp/espn-build/tweak/packages/.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
stage=/tmp/espn-build
rm -rf "$stage"
mkdir -p "$stage"
# Copy only what Theos needs; never copy .theos (stale absolute paths inside).
( cd "$here/.." && tar -cf - --exclude=.theos --exclude=packages --exclude=obj . ) \
    | ( cd "$stage" && tar -xf - )
cd "$stage/tweak"
make package FINALPACKAGE=1 "$@"
echo
echo "package(s):"
ls -1 "$stage/tweak/packages"/*.deb 2>/dev/null || echo "  none produced"
