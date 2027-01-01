#!/usr/bin/env bash
# Prove the generated config actually STARTS the official sing-box
# core, not only passes `sing-box check`.
#
# Why: a DNS detour to the empty direct outbound passed `check` and
# then failed at start on the phone ("detour to an empty direct
# outbound makes no sense"), twice burning a user install round.
#
# Usage:
#   SING_BOX_BIN=/path/to/sing-box bash tools/verify-core-start.sh
#   bash tools/verify-core-start.sh /path/to/sing-box
#
# Generates the default-CN-DNS + synthetic-vless config (mixed
# inbounds; TUN cannot start in CI/local shells) via
# test/core_start_config_test.dart, runs `sing-box check`, then
# `sing-box run` and requires the "sing-box started" log line with
# no FATAL. Exits non-zero on any failure.
set -euo pipefail

cd "$(dirname "$0")/.."

SING_BOX_BIN="${1:-${SING_BOX_BIN:-sing-box}}"
if ! command -v "$SING_BOX_BIN" >/dev/null 2>&1 && [ ! -x "$SING_BOX_BIN" ]; then
  echo "verify-core-start: sing-box binary not found: $SING_BOX_BIN" >&2
  echo "Set SING_BOX_BIN or pass the path as \$1." >&2
  exit 2
fi

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
CONFIG="$WORK/config.json"
LOG="$WORK/sing-box.log"

echo "== generating config (default CN DNS + synthetic vless, mixed inbounds)"
flutter test test/core_start_config_test.dart \
  --dart-define="CORE_START_CONFIG_OUT=$CONFIG"
test -s "$CONFIG"

echo "== sing-box check"
"$SING_BOX_BIN" check -c "$CONFIG"

echo "== sing-box run (must reach 'sing-box started', no FATAL)"
"$SING_BOX_BIN" run -c "$CONFIG" >"$LOG" 2>&1 &
core_pid=$!
started=0
for _ in $(seq 1 40); do
  if grep -q "sing-box started" "$LOG" 2>/dev/null; then
    started=1
    break
  fi
  if grep -q "FATAL" "$LOG" 2>/dev/null; then
    break
  fi
  if ! kill -0 "$core_pid" 2>/dev/null; then
    break
  fi
  sleep 0.5
done
kill "$core_pid" 2>/dev/null || true
wait "$core_pid" 2>/dev/null || true
cat "$LOG"
if grep -q "FATAL" "$LOG"; then
  echo "verify-core-start: core failed to start (see FATAL above)" >&2
  exit 1
fi
if [ "$started" != "1" ]; then
  echo "verify-core-start: core did not report started within 20s" >&2
  exit 1
fi
echo "verify-core-start: OK (check passed, core started)"
