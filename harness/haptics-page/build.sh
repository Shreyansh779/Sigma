#!/bin/sh
# Builds the Vibrations settings harness for the simulator: Shared/Haptics' settings and control taps, the
# Settings/ framework as they are in the tweak, stubs.m for Music Haptics.
set -e
HERE=$(dirname "$0")
SRC=$(cd "$HERE/../../tweak/Sources" && pwd)
OUT=$HERE/build
. "$HERE/../sim-app.sh"
sim_app HapticsPageHarness "" \
    -O0 -I"$SRC" -Wall -Werror -Wno-deprecated-declarations \
    "$HERE/main.m" "$HERE/stubs.m" \
    "$SRC"/Shared/Haptics/HapticsSettings.m "$SRC"/Shared/Haptics/SGFeedback.m \
    "$SRC"/Settings/SGPage.m "$SRC"/Settings/SGPageStyle.m "$SRC"/Settings/SGModPage.m "$SRC"/Settings/SGGlowSwitch.m \
    "$SRC"/Core/SGLog.m "$SRC"/Core/SGPrefs.m "$SRC"/Core/SGViewTree.m "$SRC"/Core/SGFlagForce.m "$SRC"/Core/SGUIMode.m \
    -framework UIKit -framework QuartzCore -framework CoreGraphics -framework Foundation
