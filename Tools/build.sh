#!/bin/sh
# Build for this Mac. The optional unsigned output stays separate from the local app.
set -eu
cd "$(dirname "$0")/.."
work="$(mktemp -d "${TMPDIR:-/tmp}/VoyagerOne.XXXXXXXX")"
trap 'rm -rf "$work"' EXIT

name='Voyager One'
out=dist
destination="platform=macOS,arch=$(uname -m)"
if [ "${1-}" = --universal ]; then
    out=dist/Universal
    destination="generic/platform=macOS"
    shift
fi
case "$#:${1-}" in
    0:) ;;
    1:--unsigned)
        out="$out/Unsigned"
        # Apple Silicon's linker otherwise signs the executable even with Xcode signing off.
        set -- CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY= \
            'OTHER_LDFLAGS=$(inherited) -Wl,-no_adhoc_codesign'
        ;;
    *) echo "Usage: $0 [--universal] [--unsigned]" >&2; exit 64 ;;
esac

verify_voyager_bundle() {
    helper="$1/Contents/Helpers/VoyagerOneService"
    test -x "$helper"
    test -x "$1/Contents/MacOS/$name"
    test -s "$1/Contents/Resources/VoyagerOne.icns"
    for table in ru.lproj/Localizable en.lproj/Localizable en.lproj/Service; do
        plutil -lint -s "$1/Contents/Resources/$table.strings"
    done
    if [ "$destination" = "generic/platform=macOS" ]; then
        for binary in "$1/Contents/MacOS/$name" "$helper"; do
            architectures="$(/usr/bin/lipo -archs "$binary")"
            for arch in arm64 x86_64; do
                case " $architectures " in
                    *" $arch "*) ;;
                    *) echo "Missing $arch in $binary" >&2; exit 1 ;;
                esac
            done
        done
    fi
    if [ "${out##*/}" = Unsigned ]; then
        test ! -e "$1/Contents/_CodeSignature"
        for binary in "$1/Contents/MacOS/$name" "$helper"; do
            for arch in $(/usr/bin/lipo -archs "$binary"); do
                diagnostic="$(LC_ALL=C codesign -d --architecture "$arch" "$binary" 2>&1 || true)"
                case "$diagnostic" in
                    *'code object is not signed at all'*) ;;
                    *) echo "Could not verify unsigned executable: $binary ($arch)" >&2; exit 1 ;;
                esac
            done
        done
    else
        codesign --verify --strict -R '=identifier "com.voyagerone.mac.service"' "$helper"
        codesign --verify --deep --strict -R '=identifier "com.voyagerone.mac"' "$1"
    fi
}

xcodebuild -quiet -project "$name.xcodeproj" -scheme "$name" \
  -destination "$destination" -derivedDataPath "$work/DerivedData" \
  -configuration Release "$@" build
app="$work/DerivedData/Build/Products/Release/$name.app"
verify_voyager_bundle "$app"
ditto -c -k --sequesterRsrc --keepParent "$app" "$work/$name.zip"
unzip -tq "$work/$name.zip"
ditto -x -k "$work/$name.zip" "$work/unpacked"
verify_voyager_bundle "$work/unpacked/$name.app"

mkdir -p "$out"
if [ -e "$out/$name.app" ]; then
    mv "$out/$name.app" "$work/previous.app"
fi
ditto "$app" "$out/$name.app"
mv -f "$work/$name.zip" "$out/$name.zip"
verify_voyager_bundle "$out/$name.app"
printf '%s\n' "$out/$name.app" "$out/$name.zip"
