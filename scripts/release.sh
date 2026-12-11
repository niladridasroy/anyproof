#!/bin/zsh
# Builds, signs, notarizes and staples build/AnyProof.dmg for distribution.
# Needs a "Developer ID Application" certificate in the login keychain and notary credentials saved with:
#   xcrun notarytool store-credentials anyproof --apple-id <Apple ID> --team-id <team ID>
set -euo pipefail
root=${0:A:h:h}
cd "$root"

profile=${ANYPROOF_NOTARY_PROFILE:-anyproof}
identity=$(security find-identity -v -p codesigning | sed -n 's/.*"\(Developer ID Application: .*\)"/\1/p' | head -1)
if [[ -z $identity ]]; then
  echo "No Developer ID Application certificate in the keychain." >&2
  exit 1
fi

ANYPROOF_SIGN=$identity zsh scripts/build.sh
zsh scripts/make_dmg.sh
codesign --force --timestamp --sign "$identity" build/AnyProof.dmg

xcrun notarytool submit build/AnyProof.dmg --keychain-profile "$profile" --wait
xcrun stapler staple build/AnyProof.dmg
xcrun stapler validate build/AnyProof.dmg
spctl --assess --type open --context context:primary-signature -v build/AnyProof.dmg
echo "released: build/AnyProof.dmg"
