#!/bin/sh
# AutoMix against made-up songs: its engine and mixer (check.c), then when it mixes, with a stand-in for Spotify
# (spotify.c). Needs any C compiler; nothing of Apple's.
cd "$(dirname "$0")" || exit 1
source=../../tweak/Sources/Shared/AutoMix
out=${TMPDIR:-/tmp}/sg-automix-check
for check in check spotify; do
    ${CC:-cc} -std=gnu11 -O2 -Wall -Wextra -Werror -Wno-unused-parameter -x c \
        $check.c $source/SGMixEngine.m $source/SGMixBuild.m $source/SGMixDriver.m -lm -lpthread -o "$out" && "$out" "$@" || exit 1
done
