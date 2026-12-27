#!/bin/sh
# AutoMix's engine and mixer against made-up songs. Needs any C compiler; nothing of Apple's.
cd "$(dirname "$0")" || exit 1
out=${TMPDIR:-/tmp}/sg-automix-check
${CC:-cc} -std=gnu11 -O2 -Wall -Wextra -Werror -Wno-unused-parameter -x c \
    check.c ../../tweak/Sources/Shared/AutoMix/SGMixEngine.m ../../tweak/Sources/Shared/AutoMix/SGMixBuild.m -lm -o "$out" && "$out"
