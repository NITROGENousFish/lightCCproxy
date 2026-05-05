#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(dirname "$SCRIPT_DIR")"
PID_FILE="$ROOT/run/mihomo.pid"

if [[ ! -f "$PID_FILE" ]]; then
  echo "no pid file; nothing to stop"
  exit 0
fi

PID="$(cat "$PID_FILE")"
if ! kill -0 "$PID" 2>/dev/null; then
  echo "stale pid file (pid $PID not running); cleaning up"
  rm -f "$PID_FILE"
  exit 0
fi

kill -TERM "$PID"
for _ in $(seq 1 50); do
  kill -0 "$PID" 2>/dev/null || break
  sleep 0.1
done

if kill -0 "$PID" 2>/dev/null; then
  echo "graceful stop timed out; sending SIGKILL"
  kill -KILL "$PID"
fi

rm -f "$PID_FILE"
echo "mihomo stopped (pid=$PID)"
