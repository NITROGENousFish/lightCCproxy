#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(dirname "$SCRIPT_DIR")"
cd "$ROOT"

URL_FILE="$ROOT/claude_url.txt"
RUNTIME="$ROOT/conf/runtime.yaml"
PROVIDERS_DIR="$ROOT/data/providers"
CTRL="127.0.0.1:9090"

[[ -s "$URL_FILE" ]] || { echo "claude_url.txt missing or empty" >&2; exit 1; }
URL="$(grep -m1 -E '^https?://' "$URL_FILE" || true)"
[[ -n "$URL" ]] || { echo "no http(s) URL found in claude_url.txt" >&2; exit 1; }

# warn if URL drifted from currently-loaded runtime config
if [[ -f "$RUNTIME" ]] && ! grep -q -F "$URL" "$RUNTIME"; then
  echo "warning: claude_url.txt URL differs from the URL baked into conf/runtime.yaml."
  echo "         restart mihomo to load the new URL:"
  echo "           ./scripts/stop.sh && ./scripts/start.sh <direct|7890>"
  echo
fi

# preferred path: ask running mihomo to refresh
if curl -fsS "http://$CTRL/version" >/dev/null 2>&1; then
  echo "asking mihomo to refresh provider 'sub'..."
  curl -fsS -X PUT "http://$CTRL/providers/proxies/sub" -o /dev/null
  sleep 1
  curl -fsS "http://$CTRL/providers/proxies/sub" 2>/dev/null \
    | python3 -c "import json,sys
d=json.load(sys.stdin)
print('updated:', d.get('updatedAt'))
print('nodes:  ', len(d.get('proxies',[])))" 2>/dev/null \
    || echo "(refresh sent; could not parse status)"
  exit 0
fi

# fallback: direct download
echo "mihomo not running; downloading subscription directly to data/providers/sub.yaml"
mkdir -p "$PROVIDERS_DIR"
curl -fL -H 'User-Agent: clash.meta' "$URL" -o "$PROVIDERS_DIR/sub.yaml.new"
mv "$PROVIDERS_DIR/sub.yaml.new" "$PROVIDERS_DIR/sub.yaml"
echo "saved. Start mihomo to use it."
