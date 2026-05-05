#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(dirname "$SCRIPT_DIR")"
PID_FILE="$ROOT/run/mihomo.pid"
LOG="$ROOT/data/logs/mihomo.log"
CTRL="127.0.0.1:9090"

if [[ -f "$PID_FILE" ]] && kill -0 "$(cat "$PID_FILE")" 2>/dev/null; then
  echo "running (pid=$(cat "$PID_FILE"))"
else
  echo "not running"
  exit 0
fi

if curl -fsS "http://$CTRL/version" >/dev/null 2>&1; then
  echo
  echo "version:        $(curl -fsS "http://$CTRL/version")"
  echo
  echo "default route:"
  curl -fsS "http://$CTRL/proxies/Default" 2>/dev/null \
    | python3 -c "import json,sys
d=json.load(sys.stdin)
print('  now:', d.get('now'))
print('  all:', d.get('all'))" 2>/dev/null \
    || echo "  (could not parse)"
  echo
  echo "Anthropic node:"
  curl -fsS "http://$CTRL/proxies/Anthropic" 2>/dev/null \
    | python3 -c "import json,sys
d=json.load(sys.stdin)
print('  via:', d.get('now'))" 2>/dev/null \
    || echo "  (could not parse)"
  ACTIVE="$(curl -fsS "http://$CTRL/proxies/Anthropic" 2>/dev/null \
    | python3 -c "import json,sys;d=json.load(sys.stdin);v=d.get('now') or ''
# unwrap one level: if Anthropic→AnthropicAuto, dig into it
print(v)" 2>/dev/null || true)"
  if [[ "$ACTIVE" == "AnthropicAuto" ]]; then
    ACTIVE="$(curl -fsS "http://$CTRL/proxies/AnthropicAuto" 2>/dev/null \
      | python3 -c "import json,sys;print(json.load(sys.stdin).get('now') or '')" 2>/dev/null || true)"
    echo "  resolved: $ACTIVE"
  elif [[ "$ACTIVE" == "SubManual" ]]; then
    ACTIVE="$(curl -fsS "http://$CTRL/proxies/SubManual" 2>/dev/null \
      | python3 -c "import json,sys;print(json.load(sys.stdin).get('now') or '')" 2>/dev/null || true)"
    echo "  resolved: $ACTIVE"
  fi
  echo
  echo "subscription provider 'sub':"
  curl -fsS "http://$CTRL/providers/proxies/sub" 2>/dev/null \
    | python3 -c "import json,sys
d=json.load(sys.stdin)
print('  updated:', d.get('updatedAt'))
print('  nodes:  ', len(d.get('proxies',[])))" 2>/dev/null \
    || echo "  (could not parse)"
fi

echo
echo "--- last 20 log lines ($LOG) ---"
[[ -f "$LOG" ]] && tail -n 20 "$LOG" || echo "(no log yet)"
