#!/bin/bash
# Fetches the Lucide icon font (lucide-static from npm) into this directory:
# lucide.ttf, LICENSE and codepoints.txt ("name codepoint" per line; the font's
# own glyph names lack the aliases, e.g. "music" is "eighth-notes" there).
# update.sh [VERSION], default: the latest.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
version=${1:-$(curl -sfL https://registry.npmjs.org/lucide-static/latest | python3 -Ic 'import json, sys; print(json.load(sys.stdin)["version"])')}
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
curl -sfL "https://registry.npmjs.org/lucide-static/-/lucide-static-$version.tgz" | tar xz -C "$work"
cp "$work/package/font/lucide.ttf" "$work/package/LICENSE" "$here/"
python3 -Ic 'import json, sys
for name, cp in sorted(json.load(open(sys.argv[1])).items()): print(name, format(cp, "x"))' \
    "$work/package/font/codepoints.json" > "$here/codepoints.txt"
echo "$version" > "$here/VERSION"
echo "Lucide $version"
