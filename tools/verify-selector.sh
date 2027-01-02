#!/usr/bin/env bash
# Rig: candidate switching via clash_api selector PUT must NOT
# restart the core, and the actual exit must follow the switch.
#
# Starts the official sing-box core with a selector wrapping
# direct/block/urltest, then switches easylink-select
# direct -> block -> direct, asserting:
#   * core PID unchanged, "sing-box started" logged exactly once
#   * mixed-inbound request succeeds via direct, fails via block,
#     succeeds again after switching back
# Usage: tools/verify-selector.sh [path-to-sing-box]
set -euo pipefail
CORE="${1:-$HOME/workspace/karing-fork/sing-box-cli}"
WORK="$(mktemp -d)"
trap 'kill ${CORE_PID:-} ${HTTP_PID:-} 2>/dev/null || true; rm -rf "$WORK"' EXIT

cat > "$WORK/config.json" <<'JSON'
{
  "log": {"level": "info", "timestamp": true},
  "inbounds": [
    {"type": "mixed", "tag": "mixed-in", "listen": "127.0.0.1", "listen_port": 13065}
  ],
  "outbounds": [
    {"type": "selector", "tag": "easylink-select",
     "outbounds": ["urltest", "direct", "block"], "default": "direct"},
    {"type": "urltest", "tag": "urltest", "outbounds": ["direct"],
     "url": "https://www.gstatic.com/generate_204", "interval": "3m", "tolerance": 50},
    {"type": "direct", "tag": "direct"},
    {"type": "block", "tag": "block"}
  ],
  "route": {"final": "easylink-select", "auto_detect_interface": true},
  "experimental": {
    "clash_api": {"external_controller": "127.0.0.1:13057", "secret": "test-secret"}
  }
}
JSON

python3 -m http.server 18080 --bind 127.0.0.1 --directory "$WORK" \
  >"$WORK/http.log" 2>&1 &
HTTP_PID=$!
"$CORE" run -c "$WORK/config.json" >"$WORK/core.log" 2>&1 &
CORE_PID=$!
for _ in $(seq 1 50); do
  curl -s -o /dev/null -H "Authorization: Bearer test-secret" \
    http://127.0.0.1:13057/proxies/easylink-select && break
  sleep 0.2
done

fetch() {
  env -u no_proxy -u NO_PROXY curl -s -o /dev/null -w '%{http_code}' \
    --max-time 5 -x http://127.0.0.1:13065 http://127.0.0.1:18080/ || echo FAIL
}
switch() {
  curl -s -o /dev/null -w '%{http_code}' -X PUT \
    -H "Authorization: Bearer test-secret" -H 'Content-Type: application/json' \
    -d "{\"name\":\"$1\"}" http://127.0.0.1:13057/proxies/easylink-select
}
now() {
  curl -s -H "Authorization: Bearer test-secret" \
    http://127.0.0.1:13057/proxies/easylink-select | python3 -c \
    'import json,sys; print(json.load(sys.stdin)["now"])'
}

echo "initial now=$(now) fetch=$(fetch) pid=$CORE_PID"
[ "$(fetch)" = "200" ]
echo "switch->block http=$(switch block) now=$(now) fetch=$(fetch)"
[ "$(now)" = "block" ]
[ "$(fetch)" != "200" ]
echo "switch->direct http=$(switch direct) now=$(now) fetch=$(fetch)"
[ "$(now)" = "direct" ]
[ "$(fetch)" = "200" ]
echo "switch->urltest http=$(switch urltest) now=$(now)"
[ "$(now)" = "urltest" ]

kill -0 "$CORE_PID"
STARTS=$(grep -c "sing-box started" "$WORK/core.log" || true)
echo "core pid=$CORE_PID starts=$STARTS"
[ "$STARTS" = "1" ]
echo "PASS selector switching without core restart"
