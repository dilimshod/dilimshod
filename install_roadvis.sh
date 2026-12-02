#!/bin/bash
# Сборка и установка RoadVis на подключённый кабелем iPhone.
# Нужно: Xcode 16+ (лучше 26) с добавленным Apple ID, iPhone с «Режимом разработчика», интернет
# (Xcode скачает пакет MapLibre).
# Запуск: bash install_roadvis.sh [путь к папке RoadVis]
#   По умолчанию берётся ~/dilimshod/RoadVis, если она есть; иначе ветка RoadVis скачивается в ~/Desktop/roadvis-src.
set -euo pipefail

say() { printf '\n\033[1;32m▶ %s\033[0m\n' "$1"; }
die() { printf '\n\033[1;31m✖ %s\033[0m\n' "$1"; exit 1; }
BRANCH="claude/ios-vehicle-recognition-navigation-jirxe3"
REPO="https://github.com/dilimshod/dilimshod.git"

# 1. Исходники RoadVis
DIR="${1:-}"
if [ -z "$DIR" ]; then
  if [ -d "$HOME/dilimshod/RoadVis/RoadVis.xcodeproj" ]; then
    DIR="$HOME/dilimshod/RoadVis"
  else
    SRC="$HOME/Desktop/roadvis-src"
    if [ ! -d "$SRC/.git" ]; then
      say "Скачиваю RoadVis"
      git clone --depth 1 -b "$BRANCH" "$REPO" "$SRC"
    fi
    DIR="$SRC/RoadVis"
  fi
fi
[ -d "$DIR/RoadVis.xcodeproj" ] || die "Не найден $DIR/RoadVis.xcodeproj"
REPO_DIR=$(git -C "$DIR" rev-parse --show-toplevel 2>/dev/null || true)
if [ -n "$REPO_DIR" ]; then
  CUR=$(git -C "$REPO_DIR" rev-parse --abbrev-ref HEAD)
  if [ "$CUR" = "$BRANCH" ]; then
    say "Обновляю RoadVis (git pull)"
    git -C "$REPO_DIR" pull --ff-only || echo "git pull не удался — собираю текущую версию"
  else
    echo "Внимание: в $REPO_DIR открыта ветка $CUR, а не $BRANCH — собираю то, что есть."
  fi
fi
cd "$DIR"

# 2. Team ID из сертификата Apple Development
if [ -z "${TEAM:-}" ]; then
  TEAM=$(security find-certificate -a -c "Apple Development" -p 2>/dev/null \
    | openssl x509 -noout -subject 2>/dev/null | sed -n 's/.*OU *= *\([A-Z0-9]\{10\}\).*/\1/p' | head -1 || true)
fi
[ -n "$TEAM" ] || die "Не нашёл Team ID. Xcode → Settings → Accounts → Apple ID → Manage Certificates → + → Apple Development, затем снова. Или: TEAM=ВАШ_ID bash install_roadvis.sh"
BUNDLE_ID="com.$(echo "${USER}" | tr -cd 'a-zA-Z0-9').roadvis"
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
    if x.get("hardwareProperties", {}).get("platform") == "iOS" and x.get("connectionProperties", {}).get("pairingState") == "paired":
        print(x.get("identifier", "")); break
EOF
)
rm -f "$DEV_JSON"
[ -n "$DEVICE" ] || die "iPhone не найден. Подключите кабелем, разблокируйте, «Доверять», включите Режим разработчика."

# 4. Сборка
BUILD="$DIR/build"
mkdir -p "$BUILD"
LOG="$BUILD/build.log"
say "Собираю RoadVis (первый раз — 5–10 минут, Xcode скачивает MapLibre)"
xcodebuild -project RoadVis.xcodeproj -scheme RoadVis -configuration Debug \
  -destination 'generic/platform=iOS' -derivedDataPath "$BUILD" \
  DEVELOPMENT_TEAM="$TEAM" PRODUCT_BUNDLE_IDENTIFIER="$BUNDLE_ID" CODE_SIGN_STYLE=Automatic \
  -allowProvisioningUpdates -allowProvisioningDeviceRegistration build 2>&1 | tee "$LOG" \
  | grep -E "error:|BUILD (SUCCEEDED|FAILED)" || true
grep -q "BUILD SUCCEEDED" "$LOG" || die "Сборка не удалась. Пришлите Claude: grep -n 'error:' $LOG"

# 5. Установка и запуск
APP="$BUILD/Build/Products/Debug-iphoneos/RoadVis.app"
[ -d "$APP" ] || die "Не найден $APP"
say "Устанавливаю на iPhone"
xcrun devicectl device install app --device "$DEVICE" "$APP"
xcrun devicectl device process launch --device "$DEVICE" "$BUNDLE_ID" >/dev/null 2>&1 \
  || echo "Если приложение не открылось: Настройки → Основные → VPN и управление устройством → ваш Apple ID → Доверять."
say "Готово: RoadVis на iPhone"
