#!/usr/bin/env bash
# Packs dist/Open-RaceMenu-Port-<version>.zip. The plugin in release/plugins is built beforehand from this source.
set -euo pipefail
cd "$(dirname "$0")/.."
root="$PWD"
zip="$root/dist/Open-RaceMenu-Port-$(cat release/VERSION).zip"
(cd release && sha256sum -c SHA256SUMS)
rm -rf dist
mkdir -p dist/pack/licences
cp -r release/plugins scripts README.md CHANGELOG.md LICENSE dist/pack/
cp third_party/minhook/LICENSE.txt dist/pack/licences/MinHook-LICENSE.txt
(cd dist/pack && zip -qr "$zip" .)
rm -rf dist/pack
unzip -l "$zip"
