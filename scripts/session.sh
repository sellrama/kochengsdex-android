#!/usr/bin/env bash
# Berjalan setelah emulator boot. Layar: scrcpy -> VNC -> noVNC -> Cloudflared. Perintah: poll panel (allowlist).
set -uo pipefail
MIN="${SESSION_MINUTES:-300}"; [ "$MIN" -gt 340 ] && MIN=340
BASE="${CALLBACK_URL%/callback}"
AUTH="Authorization: Bearer $SESSION_TOKEN"
post() { curl -fsS -m 20 -X POST "$CALLBACK_URL" -H "$AUTH" -H 'Content-Type: application/json' -d "$1" >/dev/null || true; }

export DISPLAY=:99
Xvfb :99 -screen 0 1080x2400x24 >/dev/null 2>&1 &
sleep 2
adb wait-for-device
scrcpy --no-audio --max-fps 30 -b 6M --window-borderless >/tmp/scrcpy.log 2>&1 &
sleep 3
x11vnc -display :99 -forever -shared -nopw -rfbport 5900 -quiet >/tmp/vnc.log 2>&1 &
websockify --web=/usr/share/novnc 6080 localhost:5900 >/tmp/ws.log 2>&1 &
sleep 2
cloudflared tunnel --no-autoupdate --url http://localhost:6080 >/tmp/cf.log 2>&1 &

URL=""
for i in $(seq 1 40); do
  URL=$(grep -o 'https://[a-z0-9-]*\.trycloudflare\.com' /tmp/cf.log | head -1)
  [ -n "$URL" ] && break; sleep 2
done
[ -z "$URL" ] && { post '{"status":"error","message":"tunnel gagal"}'; exit 1; }

EXPIRES=$(( $(date +%s) + MIN*60 ))
post "{\"status\":\"ready\",\"url\":\"$URL/vnc.html?autoconnect=1&resize=scale\",\"expires_at\":$EXPIRES}"
echo "Session ready"

declare -A KC=([back]=4 [home]=3 [recents]=187 [vol_up]=24 [vol_down]=25 [power]=26 [enter]=66 [del]=67)
while [ "$(date +%s)" -lt "$EXPIRES" ]; do
  RESP=$(curl -fsS -m 10 "$BASE/poll" -H "$AUTH" 2>/dev/null || echo '{"cmds":[]}')
  while IFS= read -r c; do
    [ -z "$c" ] && continue
    case "$(jq -r .type <<<"$c")" in
      key)  k=$(jq -r .key <<<"$c"); [ -n "${KC[$k]:-}" ] && adb shell input keyevent "${KC[$k]}" ;;
      text) t=$(jq -r .text <<<"$c" | tr ' ' '\n' | tr -cd '[:alnum:]._@\n-' | paste -sd'\001' | sed 's/\x01/%s/g')
            [ -n "$t" ] && adb shell input text "$t" ;;
      open_url) adb shell am start -a android.intent.action.VIEW -d "$(jq -r .url <<<"$c")" >/dev/null ;;
      install)  id=$(jq -r .apk <<<"$c" | tr -cd 'a-f0-9')
                if curl -fsS -m 300 "$BASE/apk/$id" -H "$AUTH" -o /tmp/in.apk && adb install -r -g /tmp/in.apk >/tmp/inst.log 2>&1
                then post '{"message":"APK terpasang"}'; else post '{"message":"APK gagal dipasang"}'; fi ;;
    esac
  done < <(jq -c '.cmds[]?' <<<"$RESP")
  sleep 2
done
post '{"status":"ended"}'
