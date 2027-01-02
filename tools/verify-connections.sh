#!/usr/bin/env bash
# Prove home statistics come from the real official core:
# generated config (test/core_start_config_test.dart, mixed inbounds,
# control port 13057, secret test-secret) -> official sing-box run ->
# real HTTP request through the mixed inbound -> GET /connections
# must report non-zero uploadTotal/downloadTotal, memory > 0 and a
# live connections[] entry with metadata/chains/rule/start.
#
# Regression class: home cards showed all zeros because the UI read
# a native stub returning "" and parsed modified-core private fields
# (startTime/*Direct/*Speed) that the official core never sends.
# This script also asserts those private fields are ABSENT, so the
# Dart side can never silently depend on them again.
#
# Usage:
#   SING_BOX_BIN=/path/to/sing-box bash tools/verify-connections.sh
#   bash tools/verify-connections.sh /path/to/sing-box
set -euo pipefail

cd "$(dirname "$0")/.."

SING_BOX_BIN="${1:-${SING_BOX_BIN:-sing-box}}"
if ! command -v "$SING_BOX_BIN" >/dev/null 2>&1 && [ ! -x "$SING_BOX_BIN" ]; then
  echo "verify-connections: sing-box binary not found: $SING_BOX_BIN" >&2
  exit 2
fi

WORK="$(mktemp -d)"
PIDS=()
cleanup() {
  for pid in "${PIDS[@]:-}"; do kill "$pid" 2>/dev/null || true; done
  rm -rf "$WORK"
}
trap cleanup EXIT

echo "== generating config (mixed inbounds, clash_api 13057)"
flutter test test/core_start_config_test.dart \
  --dart-define="CORE_START_CONFIG_OUT=$WORK/config.json" >/dev/null
test -s "$WORK/config.json"

echo "== local HTTP target on 127.0.0.1:18080"
python3 - <<'PY' &
import http.server, time
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path == "/slow":
            time.sleep(8)
        body = b"x" * 65536
        self.send_response(200)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)
    def log_message(self, *a):
        pass
http.server.ThreadingHTTPServer(("127.0.0.1", 18080), H).serve_forever()
PY
PIDS+=($!)

echo "== official core run"
mkdir -p "$WORK/run"
(cd "$WORK/run" && exec "$SING_BOX_BIN" run -c "$WORK/config.json") \
  >"$WORK/core.log" 2>&1 &
PIDS+=($!)
ok=0
for _ in $(seq 1 40); do
  if curl -s -m 2 -H "Authorization: Bearer test-secret" \
      "http://127.0.0.1:13057/version" >/dev/null 2>&1; then
    ok=1; break
  fi
  sleep 0.5
done
[ "$ok" = 1 ] || { cat "$WORK/core.log"; echo "clash_api never came up" >&2; exit 1; }

echo "== real request through mixed inbound (direct port 13065)"
# env -u no_proxy: CI/dev shells often list 127.0.0.1 in no_proxy,
# which would make curl bypass the mixed inbound entirely and the
# core would (correctly) report zero traffic.
env -u no_proxy -u NO_PROXY curl -s -m 10 -x "http://127.0.0.1:13065" "http://127.0.0.1:18080/" \
  -o "$WORK/body.bin"
test "$(wc -c < "$WORK/body.bin")" = "65536"

echo "== hold one live connection, then snapshot /connections"
env -u no_proxy -u NO_PROXY curl -s -m 15 -x "http://127.0.0.1:13065" "http://127.0.0.1:18080/slow" \
  -o /dev/null &
PIDS+=($!)
sleep 1
curl -s -m 5 -H "Authorization: Bearer test-secret" \
  "http://127.0.0.1:13057/connections" > "$WORK/connections.json"
cat "$WORK/connections.json"; echo
python3 - "$WORK/connections.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
assert d["downloadTotal"] > 0, d
assert d["uploadTotal"] > 0, d
assert d["memory"] > 0, d
conns = d["connections"]
assert isinstance(conns, list) and len(conns) >= 1, d
c = conns[0]
for key in ("id", "metadata", "upload", "download", "start", "chains", "rule"):
    assert key in c, (key, c)
for key in ("network", "type", "sourceIP", "sourcePort",
            "destinationIP", "destinationPort", "host"):
    assert key in c["metadata"], (key, c["metadata"])
# Modified-core private fields must NOT be present: the UI derives
# speed/runtime locally and shows "—" for the direct/proxy split.
for key in ("startTime", "downloadTotalDirect", "uploadTotalDirect",
            "downloadSpeed", "uploadSpeed", "memoryTotal",
            "connectionsInCount", "connectionsOutCount", "goroutines"):
    assert key not in d, (key, d)
print("verify-connections: snapshot OK "
      f"up={d['uploadTotal']} down={d['downloadTotal']} "
      f"memory={d['memory']} connections={len(conns)}")
PY

echo "verify-connections: OK (generated config -> official core -> mixed request -> /connections totals/memory/live connection)"
