#!/usr/bin/env bash
# Rig: service groups end-to-end with synthetic samples.
# Dart test generates the config (planner + builder + exit pool:
# subscription socks nodes, Proton OpenVPN, home OpenVPN via urltest
# carrier, 36 WARP WireGuard endpoints); the official core (built
# WITH with_openvpn) starts it; requests through the mixed inbound
# prove each group's real exit, selector PUT switching without a
# core restart, and a capped bandwidth download through YouTube's
# group. Mock exits: jp-fast = working local SOCKS5, us-slow = dead
# port, proton/home/warp = unreachable synthetic endpoints.
# Usage: tools/verify-service-groups.sh [path-to-sing-box]
set -euo pipefail
CORE="${1:-${SING_BOX_BIN:-$HOME/workspace/karing-fork/sing-box-cli}}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
FLUTTER="${FLUTTER_BIN:-flutter}"
WORK="$(mktemp -d)"
SECRET="test-secret"
AUTH="Authorization: Bearer $SECRET"
cleanup() {
  status=$?
  if [ $status -ne 0 ]; then
    echo "--- core log tail ---"
    tail -n 40 "$WORK/core.log" 2>/dev/null || true
  fi
  kill ${CORE_PID:-} ${HTTP_PID:-} 2>/dev/null || true
  rm -rf "$WORK"
  exit $status
}
trap cleanup EXIT

echo "== generate config via Dart planner/builder =="
(cd "$ROOT" && SERVICE_RIG_DIR="$WORK" "$FLUTTER" test test/service_config_test.dart >/dev/null)
test -f "$WORK/config.json"
"$CORE" check -c "$WORK/config.json"
echo "sing-box check OK"

cat > "$WORK/mock.py" <<'PY'
import socket, threading
from http.server import BaseHTTPRequestHandler, HTTPServer

class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path == '/big':
            body = b'x' * (3 * 1024 * 1024)
        else:
            body = b'easylink-mock-ok'
        self.send_response(200)
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        self.wfile.write(body)
    def log_message(self, *args):
        pass

def socks_server(port):
    srv = socket.socket()
    srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    srv.bind(('127.0.0.1', port))
    srv.listen(50)
    while True:
        conn, _ = srv.accept()
        threading.Thread(target=socks_conn, args=(conn,), daemon=True).start()

def socks_conn(conn):
    try:
        greeting = conn.recv(2)
        conn.recv(greeting[1])
        conn.sendall(b'\x05\x00')
        head = conn.recv(4)
        atyp = head[3]
        if atyp == 1:
            addr = socket.inet_ntoa(conn.recv(4))
        elif atyp == 3:
            n = conn.recv(1)[0]
            addr = conn.recv(n).decode()
        else:
            conn.close(); return
        port = int.from_bytes(conn.recv(2), 'big')
        if addr in ('youtube.com', 'copilot.microsoft.com', 'eporner.com'):
            addr = '127.0.0.1'
        upstream = socket.create_connection((addr, port), timeout=5)
        conn.sendall(b'\x05\x00\x00\x01\x7f\x00\x00\x01\x00\x00')
        def pump(a, b):
            try:
                while True:
                    chunk = a.recv(65536)
                    if not chunk:
                        break
                    b.sendall(chunk)
            except OSError:
                pass
            finally:
                try: b.shutdown(socket.SHUT_WR)
                except OSError: pass
        threading.Thread(target=pump, args=(conn, upstream), daemon=True).start()
        pump(upstream, conn)
    except OSError:
        pass
    finally:
        conn.close()

threading.Thread(target=socks_server, args=(11080,), daemon=True).start()
HTTPServer(('127.0.0.1', 18080), Handler).serve_forever()
PY
python3 "$WORK/mock.py" >"$WORK/mock.log" 2>&1 &
HTTP_PID=$!
sleep 0.5

"$CORE" run -c "$WORK/config.json" >"$WORK/core.log" 2>&1 &
CORE_PID=$!
for _ in $(seq 1 50); do
  curl -s -o /dev/null -H "$AUTH" \
    http://127.0.0.1:13059/proxies/svc-youtube && break
  sleep 0.2
done

fetch() { # host -> body or FAIL
  env -u no_proxy -u NO_PROXY curl -s --max-time 8 \
    -x http://127.0.0.1:13067 "http://$1:18080/" || echo FAIL
}
switch() { # selector tag
  curl -s -o /dev/null -w '%{http_code}' -X PUT \
    -H "$AUTH" -H 'Content-Type: application/json' \
    -d "{\"name\":\"$2\"}" "http://127.0.0.1:13059/proxies/$1"
}
now() {
  curl -s -H "$AUTH" \
    "http://127.0.0.1:13059/proxies/$1" | python3 -c \
    'import json,sys; print(json.load(sys.stdin)["now"])'
}

echo "youtube now=$(now svc-youtube) body=$(fetch youtube.com)"
[ "$(now svc-youtube)" = "jp-fast" ]
[ "$(fetch youtube.com)" = "easylink-mock-ok" ]

echo "eporner now=$(now svc-eporner) body=$(fetch eporner.com)"
[ "$(fetch eporner.com)" = "easylink-mock-ok" ]

# Copilot defaults to Proton (synthetic, unreachable): must fail,
# then selector PUT to the working exit must fix it, no restart.
echo "copilot now=$(now svc-copilot) body=$(fetch copilot.microsoft.com)"
[ "$(now svc-copilot)" = "proton-nl" ]
[ "$(fetch copilot.microsoft.com)" != "easylink-mock-ok" ]
echo "copilot switch->jp-fast http=$(switch svc-copilot jp-fast) now=$(now svc-copilot)"
[ "$(fetch copilot.microsoft.com)" = "easylink-mock-ok" ]

# Streaming group: dead exit fails, back to fast exit works.
echo "youtube switch->us-slow http=$(switch svc-youtube us-slow)"
[ "$(fetch youtube.com)" != "easylink-mock-ok" ]
echo "youtube switch->jp-fast http=$(switch svc-youtube jp-fast)"
[ "$(fetch youtube.com)" = "easylink-mock-ok" ]

# Bandwidth download through the YouTube group (3MB cap sample).
SPEED=$(env -u no_proxy -u NO_PROXY curl -s -o /dev/null -w '%{speed_download}' \
  --max-time 10 -x http://127.0.0.1:13067 http://youtube.com:18080/big)
echo "youtube group download speed=${SPEED} B/s"
python3 -c "import sys; sys.exit(0 if float('$SPEED') > 100000 else 1)"

kill -0 "$CORE_PID"
STARTS=$(grep -c "sing-box started" "$WORK/core.log" || true)
echo "core pid=$CORE_PID starts=$STARTS"
[ "$STARTS" = "1" ]
echo "PASS service groups routing + selector switching + bandwidth path"
