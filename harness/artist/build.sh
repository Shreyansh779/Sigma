#!/bin/sh
set -e
HERE=$(dirname "$0")
SRC=$(cd "$HERE/../../tweak/Sources" && pwd)
OUT=$HERE/build
. "$HERE/../sim-app.sh"
sim_app ArtistHarness \
    "Redesigned/Artist/ArtistField.x Redesigned/Artist/ArtistHeader.x Redesigned/Artist/ArtistSections.x Redesigned/Artist/ArtistFollow.x" \
    -O0 -I"$SRC" -I"$SRC/Redesigned/Artist" -I"$OUT/gen" -Wno-deprecated-declarations \
    "$HERE/main.m" "$HERE/stubs.m" --gen --core --kit \
    -framework UIKit -framework QuartzCore -framework CoreGraphics -framework CoreImage -framework Foundation -framework Symbols -framework Metal
