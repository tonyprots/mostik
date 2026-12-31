#!/bin/bash
# Проверка тихого обновления: приложение-пустышка (scripts/update-quiet-probe) с настоящим Sparkle и нашими
# SparkleUpdater, SparkleUpdateGuard, QuietInstall обновляет само себя с 1.0 на 2.0 по ленте на 127.0.0.1.
#
# Что проверяется:
#   1. скачивается само и без окон; во время «записи» не ставится; нажали «Обновить» — встаёт после неё, с перезапуском;
#   2. в тихий момент ставится без нажатий;
#   3. выход отменили в последний миг — версия остаётся скачанной и встаёт позже;
#   4. вышли из приложения — новая версия поставлена, само приложение не открывается;
#   5. другое требование подписи — плашка «вручную», ничего не скачано, окна нет;
#   6. человек снял галочку Sparkle — только плашка, ничего не скачано;
#   7. экран заблокирован — ставится сразу, пяти минут не ждёт;
#   8. лента не ответила — следующая проверка через час, а не через сутки.
#
# Mostik, его настройки и связка ключей не трогаются. Нужны vendor/sparkle/current (или MOSTIK_SPARKLE) и OpenSSL 3.
# Подпись цепочки выпуска проверяет scripts/update-e2e.sh.   ~3 минуты.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SPARKLE="${MOSTIK_SPARKLE:-$ROOT/vendor/sparkle/current}"
OPENSSL="$(ls /opt/homebrew/opt/openssl@3/bin/openssl /usr/local/opt/openssl@3/bin/openssl 2>/dev/null | head -1 || true)"
[ -x "$OPENSSL" ] || { echo "update-quiet-e2e: нужен OpenSSL 3 (brew install openssl@3)" >&2; exit 1; }
[ -d "$SPARKLE/Sparkle.framework" ] || { echo "update-quiet-e2e: нет $SPARKLE/Sparkle.framework" >&2; exit 1; }
ID=app.mostik.quiet-probe
WORK="$(mktemp -d /tmp/mostik-quiet.XXXXXX)"
CTL="$WORK/ctl"
APP="$WORK/install/QuietProbe.app"
fail=0

step() { printf '\n=== %s\n' "$*"; }
pass() { printf 'ПРОЙДЕНО: %s\n' "$*"; }
bad() { printf 'ПРОВАЛ: %s\n' "$*"; sed 's/^/    /' "$CTL/log" 2>/dev/null || true; fail=1; }
stop_probe() { pkill -f "$APP/Contents/MacOS/quiet-probe" 2>/dev/null || true; }
cleanup() {
  local rc=$?
  stop_probe
  [ -n "${SERVER_PID:-}" ] && kill "$SERVER_PID" 2>/dev/null || true
  defaults delete "$ID" 2>/dev/null || true
  rm -rf "$WORK" "$HOME/Library/Caches/$ID"
  exit "$rc"
}
trap cleanup EXIT
mkdir -p "$CTL" "$WORK/install" "$WORK/served" "$WORK/v1" "$WORK/v2"

step "Сборка пробы"
swiftc -O -module-name MostikCore \
  "$ROOT/Sources/MostikCore/UpdatePolicy.swift" "$ROOT/Sources/MostikKit/CodeRequirement.swift" \
  "$ROOT/Sources/MostikKit/SparkleUpdateGuard.swift" "$ROOT/Sources/MostikKit/SparkleUpdater.swift" \
  "$ROOT/scripts/update-quiet-probe/main.swift" -o "$WORK/quiet-probe"
"$OPENSSL" genpkey -algorithm ed25519 -outform DER -out "$WORK/ed.der"
tail -c 32 "$WORK/ed.der" | base64 > "$WORK/ed.key"
ED_PUB="$("$OPENSSL" pkey -inform DER -in "$WORK/ed.der" -pubout -outform DER | tail -c 32 | base64)"

make_app() {  # make_app <папка> <версия> <номер сборки>
  local app="$1/QuietProbe.app"
  mkdir -p "$app/Contents/MacOS" "$app/Contents/Frameworks"
  cp "$WORK/quiet-probe" "$app/Contents/MacOS/"
  ditto "$SPARKLE/Sparkle.framework" "$app/Contents/Frameworks/Sparkle.framework"
  # Ключи обновления — как в Mostik: их берёт из его Info.plist, чтобы проба проверяла именно их.
  local auto; auto="$(/usr/libexec/PlistBuddy -c 'Print :SUAutomaticallyUpdate' "$ROOT/Resources/Info.plist")"
  local every; every="$(/usr/libexec/PlistBuddy -c 'Print :SUScheduledCheckInterval' "$ROOT/Resources/Info.plist")"
  cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>$ID</string>
  <key>CFBundleName</key><string>QuietProbe</string>
  <key>CFBundleExecutable</key><string>quiet-probe</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$2</string>
  <key>CFBundleVersion</key><string>$3</string>
  <key>LSMinimumSystemVersion</key><string>14.2</string>
  <key>LSUIElement</key><true/>
  <key>ProbeDir</key><string>$CTL</string>
  <key>NSAppTransportSecurity</key><dict><key>NSAllowsLocalNetworking</key><true/></dict>
  <key>SUFeedURL</key><string>https://tonyprots.github.io/mostik/appcast.xml</string>
  <key>SUPublicEDKey</key><string>$ED_PUB</string>
  <key>SUEnableAutomaticChecks</key><true/>
  <key>SUAutomaticallyUpdate</key><$auto/>
  <key>SUScheduledCheckInterval</key><integer>$every</integer>
  <key>SURequireSignedFeed</key><true/>
  <key>SUVerifyUpdateBeforeExtraction</key><true/>
</dict></plist>
PLIST
  # Без сертификата, но с постоянным требованием подписи: его и сверяет SparkleUpdateGuard.
  codesign --force --deep --sign - "$app" 2>/dev/null
  codesign --force --sign - -r="designated => identifier \"$ID\"" "$app" 2>/dev/null
}
make_app "$WORK/v1" 1.0 1
make_app "$WORK/v2" 2.0 2
ditto -c -k --keepParent "$WORK/v2/QuietProbe.app" "$WORK/served/QuietProbe-2.0.zip"

PORT="$(/usr/bin/python3 -I -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')"
FEED="$WORK/served/appcast.xml"
SIGNATURE="$("$SPARKLE/bin/sign_update" --ed-key-file "$WORK/ed.key" "$WORK/served/QuietProbe-2.0.zip")"
feed() {  # feed <требование подписи>
  cp "$ROOT/release/appcast.xml" "$FEED"
  python3 -I "$ROOT/scripts/appcast.py" "$FEED" --version 2.0 --build 2 --min-system 14.2 \
    --url "http://127.0.0.1:$PORT/QuietProbe-2.0.zip" --signature "$SIGNATURE" --requirement "$1" >/dev/null
  "$SPARKLE/bin/sign_update" --ed-key-file "$WORK/ed.key" "$FEED" >/dev/null
}
SAME="designated => identifier \"$ID\""
feed "$SAME"
/usr/bin/python3 -I -m http.server "$PORT" --bind 127.0.0.1 --directory "$WORK/served" > "$WORK/http.log" 2>&1 &
SERVER_PID=$!
sleep 1
kill -0 "$SERVER_PID" || { cat "$WORK/http.log"; exit 1; }

launch() {  # чистая 1.0; аргументы — управляющие файлы
  stop_probe; sleep 1
  rm -rf "$APP" "$HOME/Library/Caches/$ID" "${CTL:?}/"*
  defaults delete "$ID" 2>/dev/null || true
  # Адрес из defaults главнее Info.plist: в Info.plist SparkleUpdater принимает только настоящий https.
  defaults write "$ID" SUFeedURL "http://127.0.0.1:$PORT/appcast.xml"
  [ -z "${OPT_OUT:-}" ] || defaults write "$ID" SUAutomaticallyUpdate -bool false
  : > "$WORK/http.log"
  ditto "$WORK/v1/QuietProbe.app" "$APP"
  local f; for f in "$@"; do touch "$CTL/$f"; done
  open "$APP"
}
logged() {  # logged <секунд> <строка>
  local i
  for ((i = 0; i < $1; i++)); do grep -qF "$2" "$CTL/log" 2>/dev/null && return 0; sleep 1; done
  return 1
}
version() { /usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist" 2>/dev/null || echo "?"; }
no_windows() { ! grep '^notice ' "$CTL/log" | grep -qv 'windows=0$'; }
downloaded() { grep -q 'QuietProbe-2.0.zip' "$WORK/http.log"; }

step "1. Идёт запись, потом «Обновить»"
launch busy quiet
if logged 60 'notice ready("2.0")' && no_windows; then pass "скачано само, окон нет"; else bad "не скачалось или показало окно"; fi
sleep 15
[ "$(version)" = 1.0 ] && ! grep -q installing "$CTL/log" && pass "во время записи не ставится" || bad "поставилось во время записи"
rm -f "$CTL/quiet"; touch "$CTL/click"
logged 5 'notice afterWork("2.0")' && pass "кнопка ждёт конца записи" || bad "кнопка не ждёт"
rm -f "$CTL/busy"
logged 60 'start 2.0' && [ "$(version)" = 2.0 ] && pass "после записи встала 2.0 и открылась" || bad "2.0 не встала, версия $(version)"

step "2. Тихий момент"
launch quiet
logged 90 'start 2.0' && [ "$(version)" = 2.0 ] && no_windows && pass "встала без нажатий и окон" || bad "сама не встала, версия $(version)"

step "3. Выход отменён в последний миг"
launch hold
logged 60 'notice ready("2.0")' || bad "не скачалось"
touch "$CTL/click"
logged 30 'quit held' && logged 5 'notice afterWork("2.0")' && pass "выход отменён, версия ждёт" || bad "отмена не сработала"
logged 60 'start 2.0' && [ "$(version)" = 2.0 ] && pass "встала со второй попытки" || bad "не встала после отмены, версия $(version)"

step "4. Обычный выход"
launch
logged 60 'notice ready("2.0")' || bad "не скачалось"
sleep 12
[ "$(version)" = 1.0 ] && pass "пока человек работает, не ставится" || bad "поставилось без тихого момента"
touch "$CTL/quit"
for _ in $(seq 30); do [ "$(version)" = 2.0 ] && break; sleep 1; done
sleep 3
[ "$(version)" = 2.0 ] && ! grep -q 'start 2.0' "$CTL/log" && pass "после выхода стоит 2.0, приложение не открылось" || bad "выход: версия $(version)"

step "5. Другое требование подписи"
feed "designated => identifier \"$ID\" and certificate leaf = H\"0000000000000000000000000000000000000000\""
launch quiet
logged 60 'notice manual("2.0")' && sleep 5 && no_windows && ! downloaded && [ "$(version)" = 1.0 ] \
  && ! grep -q 'notice none' "$CTL/log" && pass "только плашка «вручную»" || bad "другое требование, версия $(version)"
feed "$SAME"

step "6. Галочка Sparkle снята"
OPT_OUT=1 launch quiet
logged 60 'notice available("2.0")' && sleep 5 && no_windows && ! downloaded && [ "$(version)" = 1.0 ] \
  && pass "только плашка, ничего не скачано" || bad "снятая галочка, версия $(version)"

step "7. Экран заблокирован"
launch away
logged 90 'start 2.0' && [ "$(version)" = 2.0 ] && no_windows && pass "встала сразу, без пяти минут" || bad "не встала, версия $(version)"

step "8. Лента не отвечает"
kill "$SERVER_PID"; wait "$SERVER_PID" 2>/dev/null || true; SERVER_PID=
launch quiet
logged 60 'update: check failed' && logged 10 'update: next check in 60 min' && no_windows \
  && pass "сбой записан, проверка повторится через час" || bad "после сбоя нет новой проверки через час"

step "Итог"
[ "$fail" = 0 ] && echo "Все проверки пройдены" || echo "Есть провалы — см. выше"
exit "$fail"
