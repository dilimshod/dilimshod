#!/bin/bash
# Сборка и установка «LiDAR Скан» на подключённый кабелем iPhone.
# Нужно: Xcode с добавленным Apple ID (Settings → Accounts), iPhone с «Режимом разработчика».
# Запуск: bash install_on_iphone.sh   (необязательно: TEAM=XXXXXXXXXX bash install_on_iphone.sh)
set -euo pipefail
cd "$(dirname "$0")"

say() { printf '\n\033[1;32m▶ %s\033[0m\n' "$1"; }
die() { printf '\n\033[1;31m✖ %s\033[0m\n' "$1"; exit 1; }

# 1. XcodeGen
if [ ! -x xcodegen/bin/xcodegen ]; then
  say "Скачиваю XcodeGen"
  curl -fL -o xcodegen.zip "https://github.com/yonaskolb/XcodeGen/releases/latest/download/xcodegen.zip"
  unzip -qo xcodegen.zip
  xattr -dr com.apple.quarantine xcodegen 2>/dev/null || true
fi

# 2. Команда разработчика (Team ID) из сертификата Apple Development
if [ -z "${TEAM:-}" ]; then
  TEAM=$(security find-certificate -a -c "Apple Development" -p 2>/dev/null \
    | openssl x509 -noout -subject 2>/dev/null | sed -n 's/.*OU *= *\([A-Z0-9]\{10\}\).*/\1/p' | head -1 || true)
fi
if [ -z "$TEAM" ]; then
  die "Не нашёл Team ID. Откройте Xcode → Settings → Accounts → ваш Apple ID → Manage Certificates → + → Apple Development, затем запустите скрипт снова. Или: TEAM=ВАШ_ID bash install_on_iphone.sh"
fi
BUNDLE_ID="com.$(echo "${USER}" | tr -cd 'a-zA-Z0-9').lidarscanner"
say "Team: $TEAM · Bundle ID: $BUNDLE_ID"

# 3. iPhone
say "Ищу подключённый iPhone"
DEV_JSON=$(mktemp)
xcrun devicectl list devices --json-output "$DEV_JSON" >/dev/null 2>&1 || true
DEVICE=$(/usr/bin/python3 - "$DEV_JSON" <<'EOF'
import json, sys
try:
    d = json.load(open(sys.argv[1]))
except Exception:
    sys.exit(0)
for x in d.get("result", {}).get("devices", []):
    hw = x.get("hardwareProperties", {})
    if hw.get("platform") == "iOS" and x.get("connectionProperties", {}).get("pairingState") == "paired":
        print(x.get("identifier", "")); break
EOF
)
rm -f "$DEV_JSON"
[ -n "$DEVICE" ] || die "iPhone не найден. Подключите кабелем, разблокируйте, нажмите «Доверять», включите Режим разработчика."

# 4. Проект и сборка
say "Генерирую проект"
./xcodegen/bin/xcodegen --quiet
say "Собираю (первый раз — несколько минут)"
xcodebuild -project LidarScanner.xcodeproj -target LidarScanner -configuration Debug -sdk iphoneos \
  SYMROOT="$PWD/build" DEVELOPMENT_TEAM="$TEAM" PRODUCT_BUNDLE_IDENTIFIER="$BUNDLE_ID" CODE_SIGN_STYLE=Automatic \
  -allowProvisioningUpdates -allowProvisioningDeviceRegistration build 2>&1 | tee build.log \
  | grep -E "error:|warning: .*deprecated|BUILD (SUCCEEDED|FAILED)" || true
grep -q "BUILD SUCCEEDED" build.log || die "Сборка не удалась. Пришлите Claude ошибки: grep -n 'error:' build.log"

# 5. Установка и запуск
APP="build/Debug-iphoneos/LidarScanner.app"
say "Устанавливаю на iPhone"
xcrun devicectl device install app --device "$DEVICE" "$APP"
xcrun devicectl device process launch --device "$DEVICE" "$BUNDLE_ID" >/dev/null 2>&1 \
  || echo "Если приложение не открылось: Настройки → Основные → VPN и управление устройством → ваш Apple ID → Доверять."
say "Готово: «LiDAR Скан» на iPhone"
