#!/bin/sh
# The audio effects' filters against their definitions (check.c). Needs a Mac, for Accelerate.
cd "$(dirname "$0")" || exit 1
source=../../tweak/Sources/Shared/AudioEffects
out=${TMPDIR:-/tmp}/sg-dsp-check
${CC:-cc} -std=gnu11 -O2 -Wall -Wextra -Werror -Wno-unknown-pragmas -I$source -x c \
    check.c $source/SGDSPFilters.m ${LIBS:--framework Accelerate} -o "$out" && "$out"
