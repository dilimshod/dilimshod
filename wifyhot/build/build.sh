#!/usr/bin/env bash
# Сборка WiFyHot (Linux/macOS/Windows Git Bash):
#   нужен .NET SDK 8+          -> dist/WiFyHot.exe
#   и NSIS 3 (makensis)         -> dist/WiFyHot-Setup-<версия>.exe
#   ./build/build.sh
set -euo pipefail
cd "$(dirname "$0")/.."
DOTNET="${DOTNET:-dotnet}"
MAKENSIS="${MAKENSIS:-makensis}"
VERSION="$(sed -n 's#.*<Version>\(.*\)</Version>.*#\1#p' build/launcher/WiFyHot.csproj)"

"$DOTNET" build build/launcher/WiFyHot.csproj -c Release -o build/launcher/bin/out -nologo
mkdir -p dist
cp build/launcher/bin/out/WiFyHot.exe dist/WiFyHot.exe
echo "OK: dist/WiFyHot.exe"

# README для Windows: .txt с переводами строк CRLF (открывается Блокнотом)
{ printf '\xef\xbb\xbf'; sed 's/$/\r/' README.md; } > dist/README.txt

if command -v "$MAKENSIS" >/dev/null 2>&1; then
    (cd installer && "$MAKENSIS" -V2 -DAPP_VERSION="$VERSION" WiFyHot.nsi)
    echo "OK: dist/WiFyHot-Setup-$VERSION.exe"
else
    echo "makensis не найден — установщик не собран (установите NSIS 3)."
fi
