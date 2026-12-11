#!/bin/zsh
# Packages build/AnyProof.app as build/AnyProof.dmg. Run scripts/build.sh first.
set -euo pipefail
root=${0:A:h:h}
cd "$root"

stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
cp -R build/AnyProof.app "$stage/"
cp Resources/INSTALL.txt "$stage/"
ln -s /Applications "$stage/Applications"

rm -f build/AnyProof.dmg
hdiutil create -quiet -volname AnyProof -srcfolder "$stage" -format UDZO build/AnyProof.dmg
echo "built: build/AnyProof.dmg"
