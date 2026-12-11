#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
if [[ "$(uname -s)" != Darwin ]]; then
  echo "This app needs macOS and Xcode Command Line Tools (xcode-select --install)." >&2
  exit 1
fi
MODE="${1:---native}"
if [[ "$MODE" == --universal ]]; then
  ARCHS=(arm64 x86_64)
elif [[ "$MODE" == --native ]]; then
  ARCHS=("$(uname -m)")
else
  echo "Usage: $0 [--native|--universal]" >&2; exit 2
fi
APP="$ROOT/dist/PageGap.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"
plutil -lint "$APP/Contents/Info.plist"
bins=()
for m in "${ARCHS[@]}"; do
  args=(-c release --arch "$m" --scratch-path "$ROOT/.build/pack-$m")
  xcrun swift build "${args[@]}"
  b="$(xcrun swift build "${args[@]}" --show-bin-path)/PageGap"
  test -x "$b"
  bins+=("$b")
done
EXE="$APP/Contents/MacOS/PageGap"
if [[ "${#bins[@]}" -eq 2 ]]; then
  xcrun lipo -create "${bins[@]}" -output "$EXE"
else
  cp "${bins[0]}" "$EXE"
fi
chmod 755 "$EXE"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
xcrun swift "$ROOT/scripts/make-icon.swift" "$TMP/1024.png"
mkdir "$TMP/PageGap.iconset"
for n in 16 32 128 256 512; do
  sips -z "$n" "$n" "$TMP/1024.png" --out "$TMP/PageGap.iconset/icon_${n}x${n}.png" >/dev/null
  sips -z "$((n*2))" "$((n*2))" "$TMP/1024.png" --out "$TMP/PageGap.iconset/icon_${n}x${n}@2x.png" >/dev/null
done
iconutil -c icns "$TMP/PageGap.iconset" -o "$APP/Contents/Resources/PageGap.icns"
codesign --force --sign - "$APP"
codesign --verify --strict "$APP"
xcrun lipo -archs "$EXE"
echo "Built $APP"
