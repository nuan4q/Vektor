#!/bin/bash
#
# Builds an unsigned Vektor.ipa (iPhone app + embedded Apple Watch app)
# without xcodebuild and without simulator runtimes.
#
# Optimizations:
# - Local SSD cache in ${TMPDIR:-/tmp}/vektor-build-cache keyed by SHA-256 of sources,
#   skipping unchanged SwiftUIMath / VektorCore builds.
# - Parallel compilation of watchOS arm64 and arm64_32 slices.
# - Optional `--fast` flag (-Onone) for rapid iteration; default is -O.
#
# Usage:
#   ./tools/build_ipa_unsigned.sh [--fast] [output.ipa]
#
set -euo pipefail

OPT_FLAG="-O"
OUT_IPA="$HOME/Desktop/Vektor-unsigned.ipa"

for arg in "$@"; do
  case "$arg" in
    --fast) OPT_FLAG="-Onone" ;;
    --clean) rm -rf "${TMPDIR:-/tmp}/vektor-build-cache" ;;
    *) OUT_IPA="$arg" ;;
  esac
done

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
CACHE_ROOT="${TMPDIR:-/tmp}/vektor-build-cache/${OPT_FLAG#-}"
BUILD_DIR="$(mktemp -d "${TMPDIR:-/tmp}/vektor-ipa.XXXXXX")"
trap 'rm -rf "$BUILD_DIR"' EXIT

IOS_TARGET="arm64-apple-ios17.2"
WATCH_ARCHS=(arm64 arm64_32)
WATCH_TARGETS=("arm64-apple-watchos10.2" "arm64_32-apple-watchos10.2")

echo "==> Build directory: $BUILD_DIR (opt=$OPT_FLAG, cache=$CACHE_ROOT)"
mkdir -p "$CACHE_ROOT/ios/modules"
for arch in "${WATCH_ARCHS[@]}"; do
  mkdir -p "$CACHE_ROOT/watch-$arch/modules"
  mkdir -p "$BUILD_DIR/watch-$arch"
done
mkdir -p "$BUILD_DIR/Payload/Vektor.app/Watch/VektorWatch.app"

sources() { find "$1" -name '*.swift' ! -name '._*' | sort; }

hash_files() {
  local extra="$1"; shift
  { printf '%s\n' "$extra"; shasum -a 256 "$@"; } | shasum -a 256 | awk '{print $1}'
}

IOS_SOURCES=( $(sources "$ROOT_DIR/Vektor") )
WATCH_SOURCES=( $(sources "$ROOT_DIR/VektorWatch") )
MATH_SOURCES=( $(sources "$ROOT_DIR/Packages/SwiftUIMath/Sources/SwiftUIMath") )
CORE_SOURCES=( $(sources "$ROOT_DIR/Packages/VektorCore/Sources/VektorCore") )

STEP=0
next_step() { STEP=$((STEP + 1)); echo "==> $STEP $*"; }

build_static_lib_cached() {
  local sdk="$1" target="$2" modname="$3" moddir="$4" dep_hash="$5"
  shift 5
  local src_hash
  src_hash="$(hash_files "$sdk|$target|$OPT_FLAG|$dep_hash" "$@")"
  local stamp="$moddir/${modname}.sha256"
  if [[ -f "$stamp" && "$(cat "$stamp")" == "$src_hash" && -f "$moddir/lib${modname}.a" && -f "$moddir/${modname}.swiftmodule" ]]; then
    echo "    [cached] $modname ($target)"
    return 0
  fi
  xcrun --sdk "$sdk" swiftc -target "$target" -swift-version 5 "$OPT_FLAG" -parse-as-library \
    -module-name "$modname" -I "$moddir" \
    -emit-module -emit-module-path "$moddir/${modname}.swiftmodule" \
    -emit-library -static -o "$moddir/lib${modname}.a" \
    "$@"
  echo "$src_hash" > "$stamp"
}

MATH_DEP_HASH="$(hash_files "math|$OPT_FLAG" "${MATH_SOURCES[@]}")"

next_step "SwiftUIMath (iOS + watchOS arm64 & arm64_32 in parallel)"
build_static_lib_cached iphoneos "$IOS_TARGET" SwiftUIMath "$CACHE_ROOT/ios/modules" "" "${MATH_SOURCES[@]}" &
PID_M1=$!
build_static_lib_cached watchos "${WATCH_TARGETS[0]}" SwiftUIMath "$CACHE_ROOT/watch-arm64/modules" "" "${MATH_SOURCES[@]}" &
PID_M2=$!
build_static_lib_cached watchos "${WATCH_TARGETS[1]}" SwiftUIMath "$CACHE_ROOT/watch-arm64_32/modules" "" "${MATH_SOURCES[@]}" &
PID_M3=$!
wait $PID_M1 $PID_M2 $PID_M3

next_step "VektorCore (iOS + watchOS arm64 & arm64_32 in parallel)"
build_static_lib_cached iphoneos "$IOS_TARGET" VektorCore "$CACHE_ROOT/ios/modules" "$MATH_DEP_HASH" "${CORE_SOURCES[@]}" &
PID_C1=$!
build_static_lib_cached watchos "${WATCH_TARGETS[0]}" VektorCore "$CACHE_ROOT/watch-arm64/modules" "$MATH_DEP_HASH" "${CORE_SOURCES[@]}" &
PID_C2=$!
build_static_lib_cached watchos "${WATCH_TARGETS[1]}" VektorCore "$CACHE_ROOT/watch-arm64_32/modules" "$MATH_DEP_HASH" "${CORE_SOURCES[@]}" &
PID_C3=$!
wait $PID_C1 $PID_C2 $PID_C3

next_step "Vektor (iOS) + VektorWatch (arm64 & arm64_32) in parallel"
xcrun --sdk iphoneos swiftc -target "$IOS_TARGET" -swift-version 5 "$OPT_FLAG" -parse-as-library \
  -module-name Vektor -I "$CACHE_ROOT/ios/modules" \
  -L "$CACHE_ROOT/ios/modules" -lVektorCore -lSwiftUIMath \
  "${IOS_SOURCES[@]}" \
  -o "$BUILD_DIR/Payload/Vektor.app/Vektor" &
PID_IOS=$!

xcrun --sdk watchos swiftc -target "${WATCH_TARGETS[0]}" -swift-version 5 "$OPT_FLAG" -parse-as-library \
  -module-name VektorWatch -I "$CACHE_ROOT/watch-arm64/modules" \
  -L "$CACHE_ROOT/watch-arm64/modules" -lVektorCore -lSwiftUIMath \
  "${WATCH_SOURCES[@]}" \
  -o "$BUILD_DIR/watch-arm64/VektorWatch" &
PID_W1=$!

xcrun --sdk watchos swiftc -target "${WATCH_TARGETS[1]}" -swift-version 5 "$OPT_FLAG" -parse-as-library \
  -module-name VektorWatch -I "$CACHE_ROOT/watch-arm64_32/modules" \
  -L "$CACHE_ROOT/watch-arm64_32/modules" -lVektorCore -lSwiftUIMath \
  "${WATCH_SOURCES[@]}" \
  -o "$BUILD_DIR/watch-arm64_32/VektorWatch" &
PID_W2=$!

wait $PID_IOS
wait $PID_W1
wait $PID_W2

next_step "Combine watch slices with lipo"
lipo -create "$BUILD_DIR/watch-arm64/VektorWatch" "$BUILD_DIR/watch-arm64_32/VektorWatch" \
  -output "$BUILD_DIR/Payload/Vektor.app/Watch/VektorWatch.app/VektorWatch"
lipo -info "$BUILD_DIR/Payload/Vektor.app/Watch/VektorWatch.app/VektorWatch"

next_step "Bundles and IPA"
make_plist() {
  src="$1"; dst="$2"; bundle_id="$3"; executable="$4"; name="$5"; min_os="$6"; families="$7"; platform="$8"
  sed -e "s/\$(DEVELOPMENT_LANGUAGE)/ru/g" \
      -e "s/\$(EXECUTABLE_NAME)/$executable/g" \
      -e "s/\$(PRODUCT_BUNDLE_IDENTIFIER)/$bundle_id/g" \
      -e "s/\$(PRODUCT_NAME)/$name/g" \
      -e "s/\$(PRODUCT_BUNDLE_PACKAGE_TYPE)/APPL/g" \
      -e "s/\$(MARKETING_VERSION)/1.0/g" \
      -e "s/\$(CURRENT_PROJECT_VERSION)/1/g" \
      "$src" > "$dst"
  plutil -insert UIDeviceFamily -json "$families" "$dst" 2>/dev/null \
    || plutil -replace UIDeviceFamily -json "$families" "$dst"
  plutil -insert MinimumOSVersion -string "$min_os" "$dst" 2>/dev/null \
    || plutil -replace MinimumOSVersion -string "$min_os" "$dst"
  plutil -insert CFBundleSupportedPlatforms -json "$platform" "$dst" 2>/dev/null \
    || plutil -replace CFBundleSupportedPlatforms -json "$platform" "$dst"
  plutil -convert binary1 "$dst"
  plutil -lint "$dst"
}

make_plist "$ROOT_DIR/Vektor/Info.plist" \
  "$BUILD_DIR/Payload/Vektor.app/Info.plist" \
  "com.vektor.app" "Vektor" "Vektor" "17.2" '[1,2]' '["iPhoneOS"]'

make_plist "$ROOT_DIR/VektorWatch/Info.plist" \
  "$BUILD_DIR/Payload/Vektor.app/Watch/VektorWatch.app/Info.plist" \
  "com.vektor.app.watchkitapp" "VektorWatch" "VektorWatch" "10.2" '[4]' '["WatchOS"]'

ICON_SRC="$ROOT_DIR/Vektor/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png"
if [[ -f "$ICON_SRC" ]]; then
  IOS_ICON_DIR="$BUILD_DIR/Payload/Vektor.app"
  for spec in "AppIcon60x60@2x.png:120" "AppIcon60x60@3x.png:180" "AppIcon76x76@2x~ipad.png:152" "AppIcon76x76@3x~ipad.png:228"; do
    sips -z "${spec##*:}" "${spec##*:}" "$ICON_SRC" --out "$IOS_ICON_DIR/${spec%%:*}" >/dev/null
  done

  WATCH_ICON_DIR="$BUILD_DIR/Payload/Vektor.app/Watch/VektorWatch.app"
  for spec in "AppIcon24x24@2x.png:48" "AppIcon27.5x27.5@2x.png:55" "AppIcon29x29@2x.png:58" "AppIcon40x40@2x.png:80" "AppIcon44x44@2x.png:88" "AppIcon86x86@2x.png:172" "AppIcon98x98@2x.png:196" "AppIcon108x108@2x.png:216"; do
    sips -z "${spec##*:}" "${spec##*:}" "$ICON_SRC" --out "$WATCH_ICON_DIR/${spec%%:*}" >/dev/null
  done

  IOS_PLIST="$BUILD_DIR/Payload/Vektor.app/Info.plist"
  WATCH_PLIST="$BUILD_DIR/Payload/Vektor.app/Watch/VektorWatch.app/Info.plist"
  plutil -insert CFBundleIconFiles -json '["AppIcon60x60"]' "$IOS_PLIST" 2>/dev/null \
    || plutil -replace CFBundleIconFiles -json '["AppIcon60x60"]' "$IOS_PLIST"
  plutil -insert CFBundleIcons -json '{"CFBundlePrimaryIcon":{"CFBundleIconFiles":["AppIcon60x60"]}}' "$IOS_PLIST" 2>/dev/null \
    || plutil -replace CFBundleIcons -json '{"CFBundlePrimaryIcon":{"CFBundleIconFiles":["AppIcon60x60"]}}' "$IOS_PLIST"
  plutil -insert "CFBundleIcons~ipad" -json '{"CFBundlePrimaryIcon":{"CFBundleIconFiles":["AppIcon76x76"]}}' "$IOS_PLIST" 2>/dev/null \
    || plutil -replace "CFBundleIcons~ipad" -json '{"CFBundlePrimaryIcon":{"CFBundleIconFiles":["AppIcon76x76"]}}' "$IOS_PLIST"

  watch_icon_names='["AppIcon24x24","AppIcon27.5x27.5","AppIcon29x29","AppIcon40x40","AppIcon44x44","AppIcon86x86","AppIcon98x98","AppIcon108x108"]'
  plutil -insert CFBundleIconFiles -json "$watch_icon_names" "$WATCH_PLIST" 2>/dev/null \
    || plutil -replace CFBundleIconFiles -json "$watch_icon_names" "$WATCH_PLIST"
  plutil -insert CFBundleIcons -json "{\"CFBundlePrimaryIcon\":{\"CFBundleIconFiles\":$watch_icon_names}}" "$WATCH_PLIST" 2>/dev/null \
    || plutil -replace CFBundleIcons -json "{\"CFBundlePrimaryIcon\":{\"CFBundleIconFiles\":$watch_icon_names}}" "$WATCH_PLIST"
fi

for lproj in "$ROOT_DIR/Vektor/Resources"/*.lproj; do
  [[ -d "$lproj" ]] && cp -R "$lproj" "$BUILD_DIR/Payload/Vektor.app/"
done
for lproj in "$ROOT_DIR/VektorWatch/Resources"/*.lproj; do
  [[ -d "$lproj" ]] && cp -R "$lproj" "$BUILD_DIR/Payload/Vektor.app/Watch/VektorWatch.app/"
done

# Compile Metal shaders into Vektor.app/default.metallib (cached by SHA-256).
METAL_SRC="$ROOT_DIR/Vektor/Resources/VektorShaders.metal"
if [[ -f "$METAL_SRC" ]]; then
  METAL_CACHE="$CACHE_ROOT/ios/metal"
  mkdir -p "$METAL_CACHE"
  METAL_HASH="$(hash_files "metal-ios17.2" "$METAL_SRC")"
  if [[ -f "$METAL_CACHE/metal.sha256" && "$(cat "$METAL_CACHE/metal.sha256")" == "$METAL_HASH" && -f "$METAL_CACHE/default.metallib" ]]; then
    echo "    [cached] VektorShaders.metal -> default.metallib"
  else
    xcrun --sdk iphoneos metal -c -mios-version-min=17.2 "$METAL_SRC" -o "$METAL_CACHE/VektorShaders.air"
    xcrun --sdk iphoneos metallib "$METAL_CACHE/VektorShaders.air" -o "$METAL_CACHE/default.metallib"
    echo "$METAL_HASH" > "$METAL_CACHE/metal.sha256"
  fi
  cp "$METAL_CACHE/default.metallib" "$BUILD_DIR/Payload/Vektor.app/default.metallib"
fi

for bundle_root in \
  "$BUILD_DIR/Payload/Vektor.app" \
  "$BUILD_DIR/Payload/Vektor.app/Watch/VektorWatch.app"; do
  rm -rf "$bundle_root/mathFonts.bundle"
  cp -R "$ROOT_DIR/Packages/SwiftUIMath/Sources/SwiftUIMath/mathFonts.bundle" \
    "$bundle_root/mathFonts.bundle"
done

find "$BUILD_DIR/Payload" -name '._*' -delete 2>/dev/null || true
find "$BUILD_DIR/Payload" \( -name '_CodeSignature' -type d -o -name 'CodeResources' \) -prune -exec rm -rf {} + 2>/dev/null || true
find "$BUILD_DIR/Payload" -name 'embedded.mobileprovision' -type f -delete 2>/dev/null || true

rm -f "$OUT_IPA"
(cd "$BUILD_DIR" && zip -qry "$OUT_IPA" Payload)

echo "==> Result"
echo "IPA:    $OUT_IPA"
echo "SHA256: $(shasum -a 256 "$OUT_IPA" | awk '{print $1}')"
ls -lh "$OUT_IPA"
lipo -info "$BUILD_DIR/Payload/Vektor.app/Watch/VektorWatch.app/VektorWatch"
codesign -dv "$BUILD_DIR/Payload/Vektor.app" 2>&1 || true
codesign -dv "$BUILD_DIR/Payload/Vektor.app/Watch/VektorWatch.app" 2>&1 || true
