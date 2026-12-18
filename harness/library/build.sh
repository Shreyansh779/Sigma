#!/bin/sh
set -e
HERE=$(dirname "$0")
# The sources of the checkout this harness sits in, unless SRC names others (an older tree, to compare).
SRC=${SRC:-$(cd "$HERE/../../tweak/Sources" && pwd)}
OUT=$HERE/build
. "$HERE/../sim-app.sh"
sim_app LibraryHarness "Redesigned/Library/LibraryHeader.x" \
    -O0 -I"$SRC" -I"$SRC/Redesigned/Library" -I"$OUT/gen" -Wno-deprecated-declarations \
    "$HERE/main.m" "$HERE/stubs.m" --gen --core --kit \
    -framework UIKit -framework QuartzCore -framework CoreGraphics -framework CoreImage -framework Foundation -framework Symbols -framework Metal
