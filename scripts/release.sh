#!/bin/zsh
# Builds, signs, notarizes and staples build/AnyProof.dmg, and writes the Sparkle appcast for it.
# Raise the version in core/Cargo.toml before each release: it names the GitHub release tag.
# Needs a "Developer ID Application" certificate in the login keychain and notary credentials saved with:
#   xcrun notarytool store-credentials anyproof --apple-id <Apple ID> --team-id <team ID>
set -euo pipefail
root=${0:A:h:h}
cd "$root"

profile=${ANYPROOF_NOTARY_PROFILE:-anyproof}
version=$(sed -n 's/^version = "\(.*\)"/\1/p' core/Cargo.toml | head -1)
if gh release view "v$version" --repo niladridasroy/anyproof >/dev/null 2>&1; then
  echo "v$version is already released. Raise the version in core/Cargo.toml first." >&2
  exit 1
fi
identity=$(security find-identity -v -p codesigning | sed -n 's/.*"\(Developer ID Application: .*\)"/\1/p' | head -1)
if [[ -z $identity ]]; then
  echo "No Developer ID Application certificate in the keychain." >&2
  exit 1
fi

ANYPROOF_SIGN=$identity zsh scripts/build.sh

# The app gets its own ticket so it still verifies offline once copied out of the disk image.
ditto -c -k --keepParent build/AnyProof.app build/AnyProof.zip
xcrun notarytool submit build/AnyProof.zip --keychain-profile "$profile" --wait
rm build/AnyProof.zip
xcrun stapler staple build/AnyProof.app

zsh scripts/make_dmg.sh
codesign --force --timestamp --sign "$identity" build/AnyProof.dmg

xcrun notarytool submit build/AnyProof.dmg --keychain-profile "$profile" --wait
xcrun stapler staple build/AnyProof.dmg
xcrun stapler validate build/AnyProof.dmg
spctl --assess --type open --context context:primary-signature -v build/AnyProof.dmg

# The appcast is signed with the Sparkle key in the login keychain; the app trusts only that key.
rm -rf build/updates && mkdir build/updates
cp build/AnyProof.dmg build/updates/
.build/artifacts/sparkle/Sparkle/bin/generate_appcast \
  --download-url-prefix "https://github.com/niladridasroy/anyproof/releases/download/v$version/" build/updates
echo "ready: build/updates/AnyProof.dmg and build/updates/appcast.xml"
echo "publish: gh release create v$version build/updates/AnyProof.dmg build/updates/appcast.xml"
