#!/bin/bash
# Recopie Felucca, sans le modifier, et régénère ses tables (polices, icônes, samples).
#   bash scripts/maj_amont.sh v1.8.6 [dossier d'un clone complet, sous-modules compris]
# Demande Python 3.10 ou plus ; Pillow et fontTools sont installés dans un dossier temporaire, effacé ensuite.
set -euo pipefail
TAG="${1:?étiquette, par exemple v1.8.6}"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
UP="$HERE/Sources/CTartane/upstream"
PY="$(command -v python3.14 || command -v python3.13 || command -v python3.12 || command -v python3)"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
if [[ -n "${2:-}" ]]; then
    cp -R "$2" "$TMP/src"
else
    git clone -q --depth 1 --branch "$TAG" --recurse-submodules --shallow-submodules https://github.com/hugelton/Felucca.git "$TMP/src"
fi
cd "$TMP/src"
[[ -z "$(git status --porcelain --untracked-files=no)" ]] || { echo "le clone est modifié"; exit 1; }
"$PY" -m venv "$TMP/venv"
"$TMP/venv/bin/pip" -q --disable-pip-version-check install 'pillow==13.0.0' 'fonttools==4.69.1'
export PYTHONDONTWRITEBYTECODE=1
rm -rf build
"$TMP/venv/bin/python" -c 'import sys; sys.path.insert(0,"tools"); import build; build.generate()' >/dev/null
VERSION="$(sed -n 's/^#define FELUCCA_VERSION "\([^"]*\)".*/\1/p' firmware/src/felucca.c | head -n 1)"
[[ "$VERSION" == "$TAG" ]] || { echo "le clone est en $VERSION, pas en $TAG"; exit 1; }
rm -rf "$UP"; mkdir -p "$UP/tests" "$UP/web"
echo "#define FELUCCA_VERSION \"$VERSION\"" > "$UP/version.h"
cp -R firmware tools assets LICENSES LICENSE LICENSING.md CREDITS.md BUILDING.md build.sh "$UP/"
cp tests/hostsim.c "$UP/tests/"
cp -R web/emu web/fukiai.ttf web/FUKIAI-LICENSE.txt "$UP/web/"
cp -R build/gen "$UP/gen"
rm -f "$UP/firmware/bsp/.git" "$UP/firmware/engines/.git"
{ echo "https://github.com/hugelton/Felucca"; echo "$TAG"; git rev-parse HEAD
  echo "firmware/bsp $(git -C firmware/bsp rev-parse HEAD)"; echo "firmware/engines $(git -C firmware/engines rev-parse HEAD)"; } > "$UP/ORIGINE.txt"
echo "✓ $TAG recopié dans $UP"
