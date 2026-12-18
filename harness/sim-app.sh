# Shared by the simulator harnesses' build.sh, which sets SRC (tweak/Sources) and OUT, sources this file and calls
#   sim_app <App name> "<.x files under SRC>" <clang arguments...>
# The .x files go through logos into $OUT/gen; one clang builds $OUT/<App name>.app, which gets the plain
# Info.plist below. Among the clang arguments, `--gen` stands for the generated .m files, `--core` for the
# Core sources every page needs and `--kit` for the Kit the redesigned pages are drawn with, in that order.
sim_app() {
    name=$1 xfiles=$2; shift 2
    rm -rf "$OUT"; mkdir -p "$OUT/gen" "$OUT/$name.app"
    for f in $xfiles; do
        "$THEOS/bin/logos.pl" -c generator=internal "$SRC/$f" > "$OUT/gen/$(basename "$f" .x).m"
    done
    # Rebuilds the arguments in place, the markers expanded, the rest kept as given.
    for a do
        shift
        case $a in
            --gen) set -- "$@" "$OUT"/gen/*.m ;;
            --core) set -- "$@" "$SRC"/Core/SGLog.m "$SRC"/Core/SGPrefs.m "$SRC"/Core/SGViewTree.m "$SRC"/Core/SGGlass.m \
                "$SRC"/Core/SGBackdrop.m "$SRC"/Core/SGFlagForce.m "$SRC"/Core/SGUIMode.m ;;
            --kit) set -- "$@" "$SRC"/Redesigned/Kit/SGRTokens.m "$SRC"/Redesigned/Kit/SGRPalette.m "$SRC"/Redesigned/Kit/SGRField.m \
                "$SRC"/Redesigned/Kit/SGRGlass.m "$SRC"/Redesigned/Kit/SGRGlyph.m "$SRC"/Redesigned/Kit/SGRRestyle.m \
                "$SRC"/Redesigned/Kit/SGRActionRow.m "$SRC"/Redesigned/Kit/SGRDownload.m "$SRC"/Redesigned/Kit/SGRHeaderInfo.m \
                "$SRC"/Redesigned/Kit/SGRReveal.m "$SRC"/Redesigned/Kit/SGRedesign.m ;;
            *) set -- "$@" "$a" ;;
        esac
    done

    SDK=$(xcrun --sdk iphonesimulator --show-sdk-path)
    xcrun -sdk iphonesimulator clang -target arm64-apple-ios17.0-simulator -fobjc-arc -g -isysroot "$SDK" \
        "$@" -o "$OUT/$name.app/$name"

    id=$(echo "$name" | tr '[:upper:]' '[:lower:]')
    cat > "$OUT/$name.app/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>$name</string>
<key>CFBundleIdentifier</key><string>com.vojta.$id</string>
<key>CFBundleName</key><string>$name</string>
<key>CFBundleVersion</key><string>1</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>UIUserInterfaceStyle</key><string>Dark</string>
<key>UILaunchScreen</key><dict/>
<key>UIApplicationSceneManifest</key><dict>
  <key>UIApplicationSupportsMultipleScenes</key><false/>
</dict>
</dict></plist>
PLIST
    echo "built $OUT/$name.app"
}
