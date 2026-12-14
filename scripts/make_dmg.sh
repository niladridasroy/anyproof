#!/bin/zsh
# Packages build/AnyProof.app as build/AnyProof.dmg. Run scripts/build.sh first.
set -euo pipefail
root=${0:A:h:h}
cd "$root"

dmgbuild_version=2.0.0
tools=build/dmg-tools
if [[ ! -x $tools/bin/dmgbuild ]]; then
  python3 -m venv "$tools"
  "$tools/bin/pip" install --quiet "dmgbuild==$dmgbuild_version"
fi

# One TIFF holding both sizes, so the background stays sharp on Retina screens.
tiffutil -cathidpicheck Resources/dmg-background.png Resources/dmg-background@2x.png -out build/dmg-background.tiff

rm -f build/AnyProof.dmg
"$tools/bin/dmgbuild" -s scripts/dmg_settings.py -D app=build/AnyProof.app -D background=build/dmg-background.tiff \
  AnyProof build/AnyProof.dmg
echo "built: build/AnyProof.dmg"
