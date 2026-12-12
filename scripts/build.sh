#!/bin/zsh
# Builds build/AnyProof.app. Pass a signing identity in ANYPROOF_SIGN, or the app is signed ad hoc.
set -euo pipefail
root=${0:A:h:h}
cd "$root"

(cd core && cargo build --release -q \
  && cargo run --release -q --features bindgen --bin uniffi-bindgen -- generate --library target/release/libwa_core.dylib \
       --language swift --out-dir bindings/swift)
cp core/bindings/swift/wa_core.swift Sources/WaCore/wa_core.swift
cp core/bindings/swift/wa_coreFFI.h Sources/wa_coreFFI/wa_coreFFI.h
cp core/bindings/swift/wa_coreFFI.modulemap Sources/wa_coreFFI/module.modulemap
swift build -c release
bin=$(swift build -c release --show-bin-path)
sign=${ANYPROOF_SIGN:--}
version=$(sed -n 's/^version = "\(.*\)"/\1/p' core/Cargo.toml | head -1)
# Sparkle compares this number, so it is derived from the version: 0.1.2 is 1002, 1.4.10 is 1004010.
IFS=. read -r major minor patch <<< "$version"
build_number=$(( major * 1000000 + minor * 1000 + patch ))

app=build/AnyProof.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Frameworks" "$app/Contents/Resources"
cp "$bin/AnyProof" "$app/Contents/MacOS/AnyProof"
cp "$bin/libAnyProofCore.dylib" "$app/Contents/Frameworks/"
ditto "$bin/Sparkle.framework" "$app/Contents/Frameworks/Sparkle.framework"
cp Resources/AppIcon.icns Resources/Logo-light.png Resources/Logo-dark.png Resources/Symbol.png Resources/Symbol@2x.png \
  "$app/Contents/Resources/"
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>io.github.anyproof.AnyProof</string>
  <key>CFBundleName</key><string>AnyProof</string>
  <key>CFBundleExecutable</key><string>AnyProof</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$version</string>
  <key>CFBundleVersion</key><string>$build_number</string>
  <key>NSHumanReadableCopyright</key><string>Copyright © 2026 Niladri Das Roy</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>SUFeedURL</key><string>https://github.com/niladridasroy/anyproof/releases/latest/download/appcast.xml</string>
  <key>SUPublicEDKey</key><string>0Uwvk0xI3SKjpWfgCYS7JQtpb9aTIb0JsfJkJlmPZqo=</string>
  <key>SUEnableAutomaticChecks</key><true/>
  <key>SUAutomaticallyUpdate</key><true/>
  <key>SUScheduledCheckInterval</key><integer>3600</integer>
</dict></plist>
PLIST
if [[ $sign == - ]]; then
  sign_flags=(--timestamp=none)
else
  # Notarization requires the hardened runtime and a secure timestamp.
  sign_flags=(--options runtime --timestamp)
fi
sparkle="$app/Contents/Frameworks/Sparkle.framework/Versions/B"
for part in "$sparkle"/XPCServices/*.xpc "$sparkle/Autoupdate" "$sparkle/Updater.app" "$app/Contents/Frameworks/Sparkle.framework"; do
  codesign --force "${sign_flags[@]}" --sign "$sign" "$part"
done
codesign --force "${sign_flags[@]}" --sign "$sign" "$app/Contents/Frameworks/libAnyProofCore.dylib"
codesign --force "${sign_flags[@]}" --sign "$sign" "$app"
echo "built: $app"
