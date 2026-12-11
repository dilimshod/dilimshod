#!/usr/bin/env bash
# Сборка WiFyHot.exe (нужен .NET SDK 8+; собирается и на Linux/macOS, и на Windows).
#   ./build/build.sh            -> dist/WiFyHot.exe
set -euo pipefail
cd "$(dirname "$0")/.."
DOTNET="${DOTNET:-dotnet}"
"$DOTNET" build build/launcher/WiFyHot.csproj -c Release -o build/launcher/bin/out -nologo
mkdir -p dist
cp build/launcher/bin/out/WiFyHot.exe dist/WiFyHot.exe
echo "OK: dist/WiFyHot.exe"
