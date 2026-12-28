#!/bin/sh
set -eu

cd "$(dirname "$0")"
configuration="${CONFIGURATION:-release}"
if [ "${SIGNING_IDENTITY:--}" != "-" ]; then
    echo "This build only supports ad hoc signing. Unset SIGNING_IDENTITY." >&2
    exit 1
fi

root=$(pwd -P)
mkdir -p build
stage=$(mktemp -d "$root/build/.package.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
package="$root"
debug_info=none
if [ "$configuration" = debug ]; then
    debug_info=dwarf
    # Some debug assertions embed absolute Swift filenames even with prefix maps.
    package=$(mktemp -d /private/tmp/NativeNotch.XXXXXXXX)
    trap 'rm -rf "$stage" "$package"' EXIT
    cp -R Package.swift Sources "$package/"
fi

swift build --arch arm64 --package-path "$package" --configuration "$configuration" \
    -debug-info-format "$debug_info" -Xswiftc -file-prefix-map -Xswiftc "$package=."
binary_directory=$(swift build --arch arm64 --package-path "$package" --configuration "$configuration" --show-bin-path)

app="$stage/Native Notch.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$app/Contents/Helpers"
prepare_binary() {
    # Strip the linker's debug map from the copy, preserving SwiftPM's debug files.
    xcrun strip -S -o "$2" "$binary_directory/$1"
    # SwiftPM can add its build-only framework search directory in debug builds.
    if xcrun otool -l "$2" | grep -Fq "path $binary_directory/PackageFrameworks (offset "; then
        xcrun install_name_tool -delete_rpath "$binary_directory/PackageFrameworks" "$2"
    fi
}
helper="$app/Contents/Helpers/NotchMediaHelper"
prepare_binary NotchMediaHelper "$helper"
prepare_binary NativeNotch "$app/Contents/MacOS/NativeNotch"
# Keep the helper signature separate from the host identity and runtime. See NOTICE.md.
codesign --force --sign - --identifier com.apple.nativenotch.mediahelper "$helper"
xcrun actool --compile "$app/Contents/Resources" --platform macosx \
    --minimum-deployment-target 26.0 --app-icon NativeNotch \
    --output-partial-info-plist "$stage/icon-info.plist" "$root/Resources/NativeNotch.icon"
cp Resources/Info.plist "$app/Contents/Info.plist"
cp LICENSE NOTICE.md "$app/Contents/Resources/"
codesign --force --sign - --options runtime \
    --entitlements Resources/Notch.entitlements "$app"

codesign --verify --deep --strict "$app"
# A failed check must never replace a previously verified build.
target="build/Native Notch.app"
if [ -d "$target" ]; then mv "$target" "$stage/previous"; fi
mv "$app" "$target" || {
    if [ -d "$stage/previous" ]; then mv "$stage/previous" "$target"; fi
    exit 1
}
