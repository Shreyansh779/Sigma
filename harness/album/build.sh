#!/bin/sh
set -e
HERE=$(dirname "$0")
SRC=$(cd "$HERE/../../tweak/Sources" && pwd)
OUT=$HERE/build
. "$HERE/../sim-app.sh"
sim_app AlbumHarness \
    "Redesigned/Album/AlbumField.x Redesigned/Album/AlbumHeader.x Redesigned/Album/AlbumRows.x Redesigned/Album/AlbumSections.x" \
    -O0 -I"$SRC" -I"$SRC/Redesigned/Album" -I"$OUT/gen" -Wno-deprecated-declarations \
    "$HERE/main.m" "$HERE/stubs.m" --gen --core --kit \
    "$SRC"/Shared/LockScreenArtwork/SGAppleArtwork.m "$SRC"/Shared/LockScreenArtwork/SGArtworkFile.m \
    "$SRC"/Shared/LockScreenArtwork/SGCanvas.m "$SRC"/Shared/AdBlock/Protobuf.m \
    -framework UIKit -framework QuartzCore -framework CoreGraphics -framework CoreImage -framework Foundation -framework Symbols -framework Metal \
    -framework AVFoundation -framework CoreMedia
