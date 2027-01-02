#!/usr/bin/env bash
# End-to-end proof with the official core, in the exact shape of the
# user's subscription: Clash YAML vless+ws CF-style nodes parsed and
# turned into a client config BY OUR CODE (test/delay_rig_config_test
# .dart), then:
#   1. official sing-box actually starts the generated config;
#   2. clash_api delay succeeds for direct and for the node
#      (Chinese tag, URL-encoded) against a local HTTPS target;
#   3. a real HTTPS request through the mixed inbound returns the
#      target body, and the server core log proves it traversed the
#      vless node (not a direct shortcut).
# Both variants run: vless+ws+tls (SNI only in WS Host, h2 ALPN,
# ?ed= in path) and vless+ws plain. The node is a local sing-box
# vless inbound; the target is a local HTTPS server.
#
# Usage:
#   SING_BOX_BIN=/path/to/sing-box bash tools/verify-delay.sh
#   bash tools/verify-delay.sh /path/to/sing-box
set -euo pipefail

cd "$(dirname "$0")/.."

SING_BOX_BIN="${1:-${SING_BOX_BIN:-sing-box}}"
if ! command -v "$SING_BOX_BIN" >/dev/null 2>&1 && [ ! -x "$SING_BOX_BIN" ]; then
  echo "verify-delay: sing-box binary not found: $SING_BOX_BIN" >&2
  exit 2
fi

WORK="$(mktemp -d)"
PIDS=()
cleanup() {
  for pid in "${PIDS[@]:-}"; do kill "$pid" 2>/dev/null || true; done
  rm -rf "$WORK"
}
trap cleanup EXIT

fail_with_logs() {
  echo "verify-delay: FAILED: $1" >&2
  for f in "$WORK"/client*.log "$WORK"/server.log; do
    [ -f "$f" ] && { echo "--- $f ---"; cat "$f"; }
  done
  exit 1
}

echo "== generating client configs (ws+tls and plain ws, default CN DNS + fakeip)"
flutter test test/delay_rig_config_test.dart \
  --dart-define="DELAY_RIG_CONFIG_OUT=$WORK/client.json" \
  --dart-define="DELAY_RIG_PLAIN_OUT=$WORK/client-plain.json"
test -s "$WORK/client.json"
test -s "$WORK/client-plain.json"

echo "== certificates (local CA + server cert)"
openssl req -x509 -newkey rsa:2048 -nodes -days 2 \
  -keyout "$WORK/ca.key" -out "$WORK/ca.crt" \
  -subj "/CN=EasyLink Delay Rig CA" \
  -addext "basicConstraints=critical,CA:TRUE" \
  -addext "keyUsage=critical,keyCertSign,cRLSign" >/dev/null 2>&1
openssl req -newkey rsa:2048 -nodes \
  -keyout "$WORK/server.key" -out "$WORK/server.csr" \
  -subj "/CN=localhost" >/dev/null 2>&1
printf 'subjectAltName=DNS:localhost,DNS:worker.example.com,DNS:target.example.com,IP:127.0.0.1\n' \
  > "$WORK/server.ext"
openssl x509 -req -days 2 -in "$WORK/server.csr" \
  -CA "$WORK/ca.crt" -CAkey "$WORK/ca.key" -CAcreateserial \
  -extfile "$WORK/server.ext" -out "$WORK/server.crt" >/dev/null 2>&1

# The delay target is a local HTTPS server, so the client core must
# trust the rig CA. NOTE: clash_api delay runs urltest on
# context.Background() (experimental/clashapi/proxies.go), which
# carries no certificate store — RootCAs falls back to the SYSTEM
# pool only, and a top-level "certificate" config does NOT help.
# (It also blanks http:// delay URLs to the default generate_204,
# so the delay target must be https.) Inject the rig CA via
# SSL_CERT_FILE when launching the client cores below. Rig
# scaffolding only — generated configs stay exactly as generated.

# Server core: vless ws+tls inbound (14443) + vless plain ws inbound
# (14444). Both inbounds enable ws early data like the CF edge does:
# the generated client puts the vless header in early data
# (max_early_data from ?ed=2048), and a server without it never
# reads that header and the connection hangs until timeout.
# target.example.com resolves to the local HTTPS target via
# a hosts DNS server, so a request routed through the node lands
# locally while the client still sees a public-looking domain.
cat > "$WORK/server.json" <<EOF
{
  "log": {"level": "info", "timestamp": true},
  "dns": {
    "servers": [{
      "type": "hosts",
      "tag": "hosts",
      "predefined": {"target.example.com": ["127.0.0.1"]}
    }],
    "final": "hosts"
  },
  "inbounds": [
    {
      "type": "vless",
      "tag": "vless-in",
      "listen": "127.0.0.1",
      "listen_port": 14443,
      "users": [{"uuid": "00000000-0000-4000-8000-000000000001"}],
      "tls": {
        "enabled": true,
        "server_name": "worker.example.com",
        "certificate_path": "$WORK/server.crt",
        "key_path": "$WORK/server.key"
      },
      "transport": {"type": "ws", "path": "/ws", "max_early_data": 2048, "early_data_header_name": "Sec-WebSocket-Protocol"}
    },
    {
      "type": "vless",
      "tag": "vless-plain-in",
      "listen": "127.0.0.1",
      "listen_port": 14444,
      "users": [{"uuid": "00000000-0000-4000-8000-000000000001"}],
      "transport": {"type": "ws", "path": "/ws", "max_early_data": 2048, "early_data_header_name": "Sec-WebSocket-Protocol"}
    }
  ],
  "outbounds": [{"type": "direct", "tag": "direct"}],
  "route": {"final": "direct", "default_domain_resolver": "hosts"}
}
EOF

echo "== local HTTPS target on 127.0.0.1:18443"
python3 - "$WORK" <<'PY' &
import http.server, ssl, sys
work = sys.argv[1]
class H(http.server.BaseHTTPRequestHandler):
    def do_HEAD(self):
        self.send_response(200)
        self.end_headers()
    def do_GET(self):
        self.send_response(200)
        self.end_headers()
        self.wfile.write(b"ok")
    def log_message(self, *a):
        pass
ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
ctx.load_cert_chain(f"{work}/server.crt", f"{work}/server.key")
srv = http.server.HTTPServer(("127.0.0.1", 18443), H)
srv.socket = ctx.wrap_socket(srv.socket, server_side=True)
srv.serve_forever()
PY
PIDS+=($!)

echo "== server core (vless ws+tls + plain ws inbounds)"
"$SING_BOX_BIN" run -c "$WORK/server.json" >"$WORK/server.log" 2>&1 &
PIDS+=($!)
sleep 1

delay_check() {
  local control_port="$1" tag="$2"
  local encoded url body
  encoded="$(python3 -c 'import sys,urllib.parse;print(urllib.parse.quote(sys.argv[1],safe=""))' "$tag")"
  # 127.0.0.1 (cert has IP SAN), not localhost: outbound dials
  # resolve via default_domain_resolver (public UDP primary), which
  # rightly refuses localhost; the rig must not depend on that.
  url="$(python3 -c 'import urllib.parse;print(urllib.parse.quote("https://127.0.0.1:18443/",safe=""))')"
  body="$(curl -s -m 15 -H "Authorization: Bearer test-secret" \
    "http://127.0.0.1:$control_port/proxies/$encoded/delay?timeout=8000&url=$url")"
  echo "delay[$tag] -> $body"
  python3 -c 'import json,sys; d=json.loads(sys.argv[1]); assert d.get("delay",0)>0, d' "$body"
}

# Real request through the mixed inbound; must return the target
# body AND grow the server core log (proves it went through the
# vless node, not direct).
mixed_check() {
  local mixed_port="$1"
  local before after body
  before="$(wc -l < "$WORK/server.log")"
  body="$(curl -s -m 15 -k -x "http://127.0.0.1:$mixed_port" \
    "https://target.example.com:18443/")"
  echo "mixed[$mixed_port] -> $body"
  [ "$body" = "ok" ] || return 1
  sleep 0.5
  after="$(wc -l < "$WORK/server.log")"
  echo "server log lines: $before -> $after"
  [ "$after" -gt "$before" ]
}

run_variant() {
  local name="$1" config="$2" control_port="$3" mixed_port="$4" node_tag="$5"
  echo "== variant: $name"
  "$SING_BOX_BIN" check -c "$config" \
    || fail_with_logs "$name: generated config rejected by core check"
  # Own working dir per variant: the generated config enables a
  # relative cache.db, and two cores sharing one die on its lock.
  mkdir -p "$WORK/run-$name"
  (cd "$WORK/run-$name" && \
    SSL_CERT_FILE="$WORK/ca.crt" exec "$SING_BOX_BIN" run -c "$config") \
    >"$WORK/client-$name.log" 2>&1 &
  local client_pid=$!
  PIDS+=($client_pid)
  local ok=0
  for _ in $(seq 1 40); do
    if curl -s -m 2 -H "Authorization: Bearer test-secret" \
        "http://127.0.0.1:$control_port/version" >/dev/null 2>&1; then
      ok=1; break
    fi
    sleep 0.5
  done
  [ "$ok" = 1 ] || fail_with_logs "$name: clash_api never came up"
  delay_check "$control_port" "direct" \
    || fail_with_logs "$name: delay[direct] failed"
  delay_check "$control_port" "$node_tag" \
    || fail_with_logs "$name: delay[node] failed"
  mixed_check "$mixed_port" \
    || fail_with_logs "$name: mixed inbound request failed or bypassed node"
  kill "$client_pid" 2>/dev/null || true
  echo "variant $name: OK"
}

run_variant "ws-tls" "$WORK/client.json" 13057 13067 "CF 节点 [rig]"
run_variant "ws-plain" "$WORK/client-plain.json" 13058 13077 "CF plain [rig]"

# Variant 3: the on-device false-negative shape. Without the rig CA
# in the core's cert store, clash_api delay (Go TLS, background
# context, no injected store) fails for every node, while real
# traffic through the mixed inbound still flows. This is why
# connection validation now probes the traffic path first and
# treats delay as auxiliary only.
echo "== variant: delay-false-negative (no CA in core store)"
mkdir -p "$WORK/run-noca"
(cd "$WORK/run-noca" && exec "$SING_BOX_BIN" run -c "$WORK/client.json") \
  >"$WORK/client-noca.log" 2>&1 &
noca_pid=$!
PIDS+=($noca_pid)
ok=0
for _ in $(seq 1 40); do
  if curl -s -m 2 -H "Authorization: Bearer test-secret" \
      "http://127.0.0.1:13057/version" >/dev/null 2>&1; then
    ok=1; break
  fi
  sleep 0.5
done
[ "$ok" = 1 ] || fail_with_logs "noca: clash_api never came up"
if delay_check 13057 "CF 节点 [rig]"; then
  fail_with_logs "noca: delay unexpectedly succeeded without CA"
fi
echo "delay[node] failed as expected (false negative)"
mixed_check 13067 \
  || fail_with_logs "noca: mixed traffic failed too (not a false negative)"
kill "$noca_pid" 2>/dev/null || true
echo "variant delay-false-negative: OK (delay fails, traffic flows)"

echo "verify-delay: OK (parse -> generate -> core start -> delay -> mixed request, ws+tls and plain ws, delay false-negative shape)"
