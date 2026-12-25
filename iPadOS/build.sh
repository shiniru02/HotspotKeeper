#!/bin/bash
# Сборка неподписанного .ipa HotspotKeeper для iPad (swiftc + clang + actool),
# без Xcode-проекта. Подпись — при установке своим сертификатом
# (в профиле: Hotspot Configuration + Access WiFi Information).
set -euo pipefail

export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
PROJ="$(cd "$(dirname "$0")" && pwd)"
OUT="${OUT:-$HOME/FilesMac/WorkVibecode/Result/HotspotKeeper-iPad}"
BUILD="$(mktemp -d)"
trap 'rm -rf "$BUILD"' EXIT

# SIM=1 — сборка для симулятора (.app в $OUT/sim), иначе .ipa для устройства.
if [ "${SIM:-0}" = 1 ]; then PLAT=iphonesimulator; TARGET="arm64-apple-ios17.0-simulator"
else PLAT=iphoneos; TARGET="arm64-apple-ios17.0"; fi
SDK="$(xcrun --sdk $PLAT --show-sdk-path)"
APPBIN="HotspotKeeper"
VER="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$PROJ/Info.plist")"
APP="$BUILD/Payload/$APPBIN.app"
mkdir -p "$APP"

echo "→ HotspotKeeper для iPad $VER, SDK: $(basename "$SDK")"

echo "→ Objective-C мост (приватный API)"
xcrun -sdk $PLAT clang -c -fobjc-arc -target "$TARGET" \
  -isysroot "$SDK" \
  -o "$BUILD/HotspotBridge.o" "$PROJ/HotspotBridge.m"

echo "→ Swift + линковка"
cat > "$BUILD/protocols.json" <<'JSON'
["AppIntent","AppEntity","TransientAppEntity","AppEnum","EntityQuery","AppShortcutsProvider","AppShortcutProviding","DynamicOptionsProvider","AppIntentsPackage","_IntentValue","_AssistantIntentsProvider"]
JSON
SWIFT_SRCS=("$PROJ/App.swift" "$PROJ/Keeper.swift" "$PROJ/SettingsView.swift" "$PROJ/UpdateBanner.swift")
xcrun -sdk $PLAT swiftc \
  -sdk "$SDK" -target "$TARGET" -module-name "$APPBIN" -wmo -O \
  -import-objc-header "$PROJ/Bridging-Header.h" \
  -emit-const-values-path "$BUILD/$APPBIN.swiftconstvalues" \
  -Xfrontend -const-gather-protocols-file -Xfrontend "$BUILD/protocols.json" \
  -framework SwiftUI -framework UIKit -framework Foundation -framework NetworkExtension -framework Network -framework AppIntents \
  -o "$APP/$APPBIN" \
  "${SWIFT_SRCS[@]}" "$BUILD/HotspotBridge.o"

echo "→ Иконка (actool)"
xcrun actool "$PROJ/Assets.xcassets" --compile "$APP" \
  --platform $PLAT --minimum-deployment-target 17.0 \
  --target-device ipad --target-device iphone \
  --app-icon AppIcon --output-partial-info-plist "$BUILD/icon.plist" \
  --output-format human-readable-text --notices --warnings >/dev/null

cp "$PROJ/Info.plist" "$APP/Info.plist"
/usr/libexec/PlistBuddy -c "Merge $BUILD/icon.plist" "$APP/Info.plist" >/dev/null

echo "→ Быстрая команда (подпись на Mac: shortcuts sign)"
for k in Reconnect Auto; do
  python3 -I "$PROJ/make_shortcut.py" "$BUILD/raw-$k.shortcut" $([ $k = Auto ] && echo --auto)
  shortcuts sign --mode anyone -i "$BUILD/raw-$k.shortcut" -o "$APP/$k.shortcut" 2>/dev/null
  [ -s "$APP/$k.shortcut" ] || { echo "✗ команда $k не подписана (нужен iCloud на Mac)"; exit 1; }
done

echo "→ Метаданные App Intents (действие для Команд)"
printf '%s\n' "${SWIFT_SRCS[@]}" > "$BUILD/sources.txt"
echo "$BUILD/$APPBIN.swiftconstvalues" > "$BUILD/constvals.txt"
xcrun appintentsmetadataprocessor \
  --output "$APP" \
  --toolchain-dir "$DEVELOPER_DIR/Toolchains/XcodeDefault.xctoolchain" \
  --module-name "$APPBIN" --sdk-root "$SDK" \
  --xcode-version "$(xcodebuild -version | awk '/Build version/{print $3}')" \
  --platform-family iOS --deployment-target 17.0 --target-triple "$TARGET" \
  --source-file-list "$BUILD/sources.txt" \
  --swift-const-vals-list "$BUILD/constvals.txt" \
  --binary-file "$APP/$APPBIN" >/dev/null 2>&1 || true
[ -f "$APP/Metadata.appintents/extract.actionsdata" ] || { echo "✗ Metadata.appintents не создан"; exit 1; }

echo "→ Ad-hoc подпись с entitlements (переподпись возьмёт их из бинарника)"
if [ "${SIM:-0}" = 1 ]; then codesign -f -s - "$APP" 2>/dev/null   # симулятор не пускает с закрытыми entitlements
else codesign -f -s - --entitlements "$PROJ/Entitlements.plist" "$APP" 2>/dev/null; fi

mkdir -p "$OUT"
if [ "${SIM:-0}" = 1 ]; then
  rm -rf "$OUT/sim"; mkdir -p "$OUT/sim"; cp -R "$APP" "$OUT/sim/"
  echo "✓ $OUT/sim/$APPBIN.app"; exit 0
fi
IPA="$OUT/HotspotKeeper-iPad-$VER-unsigned.ipa"
rm -f "$IPA"
( cd "$BUILD" && zip -qry "$IPA" Payload )
echo "✓ $IPA"
ls -lh "$IPA"
