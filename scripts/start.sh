#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(dirname "$SCRIPT_DIR")"
cd "$ROOT"

SUB_UPDATE=0
POSARGS=()
for arg in "$@"; do
  case "$arg" in
    --sub-update) SUB_UPDATE=1 ;;
    -h|--help|help)
      cat <<EOF
usage: $0 [direct|7890] [--sub-update]

  direct        default route for non-matched traffic → DIRECT (bypass)  [default]
  7890          default route for non-matched traffic → 127.0.0.1:7890
  --sub-update  force re-download of the subscription (otherwise the cached
                data/providers/sub.yaml is reused if present, with no network fetch)

Anthropic/claude/segment domains always go to subscription nodes.
EOF
      exit 0 ;;
    -*) echo "unknown option: $arg" >&2; exit 2 ;;
    *) POSARGS+=("$arg") ;;
  esac
done

MODE="${POSARGS[0]:-direct}"
case "$MODE" in
  direct) TARGET="DIRECT" ;;
  7890)   TARGET="local-7890" ;;
  *) echo "usage: $0 [direct|7890] [--sub-update]" >&2; exit 2 ;;
esac

BIN="$ROOT/bin/mihomo"
URL_FILE="$ROOT/claude_url.txt"
TEMPLATE="$ROOT/conf/config.template.yaml"
RUNTIME="$ROOT/conf/runtime.yaml"
DATA_DIR="$ROOT/data"
LOG="$DATA_DIR/logs/mihomo.log"
PID_FILE="$ROOT/run/mihomo.pid"
CTRL="127.0.0.1:9090"

# If the user sourced proxy-env.sh in this shell, every curl below would try to
# reach the local controller *through* the proxy we're starting — which is what
# produces "controller didn't respond in 3s". Strip proxy env vars for this script.
unset http_proxy HTTP_PROXY https_proxy HTTPS_PROXY all_proxy ALL_PROXY
export no_proxy='*' NO_PROXY='*'

[[ -x "$BIN" ]]      || { echo "mihomo binary missing → run ./scripts/update-binary.sh" >&2; exit 1; }
[[ -s "$URL_FILE" ]] || { echo "claude_url.txt missing or empty (one subscription URL per line)" >&2; exit 1; }
[[ -f "$TEMPLATE" ]] || { echo "conf/config.template.yaml missing" >&2; exit 1; }

URL="$(grep -m1 -E '^https?://' "$URL_FILE" || true)"
[[ -n "$URL" ]] || { echo "no http(s) URL found in claude_url.txt" >&2; exit 1; }

if [[ -f "$PID_FILE" ]]; then
  PID="$(cat "$PID_FILE")"
  if kill -0 "$PID" 2>/dev/null; then
    echo "mihomo already running (pid=$PID). Stop it first: ./scripts/stop.sh" >&2
    exit 1
  fi
  rm -f "$PID_FILE"
fi

mkdir -p "$DATA_DIR/logs" "$DATA_DIR/providers" "$ROOT/run"

# generate runtime config — | as sed delimiter avoids URL slash collisions
sed "s|__SUB_URL__|$URL|" "$TEMPLATE" > "$RUNTIME"

# subscription cache handling: by default reuse the cached sub.yaml without
# any network fetch; --sub-update forces a fresh download.
SUB_CACHE="$DATA_DIR/providers/sub.yaml"
if [[ "$SUB_UPDATE" -eq 1 ]]; then
  rm -f "$SUB_CACHE"
  echo "subscription update requested — will re-download from URL on startup."
elif [[ -s "$SUB_CACHE" ]]; then
  # Switch the 'sub' proxy-provider from http to file so mihomo loads the cached
  # nodes locally and never re-fetches. Pass --sub-update to refresh.
  python3 - "$RUNTIME" <<'PY'
import re, sys, pathlib
p = pathlib.Path(sys.argv[1])
text = p.read_text()
new, n = re.subn(
    r'^(  sub:\n)    type: http\n    url: "[^"]*"\n    interval: \d+\n',
    r'\1    type: file\n',
    text, count=1, flags=re.MULTILINE,
)
if n != 1:
    sys.stderr.write("warning: could not rewrite 'sub' provider to type:file — template changed?\n")
    sys.exit(0)
p.write_text(new)
PY
  echo "using cached subscription at $SUB_CACHE (pass --sub-update to refresh)."
fi

nohup "$BIN" -d "$DATA_DIR" -f "$RUNTIME" >> "$LOG" 2>&1 &
PID=$!
echo "$PID" > "$PID_FILE"
disown "$PID" 2>/dev/null || true

# wait for controller — up to ~15s (cold starts on slower hosts can exceed 3s)
UP=0
for _ in $(seq 1 150); do
  # process died? bail with the log tail so the user sees why
  if ! kill -0 "$PID" 2>/dev/null; then
    echo "mihomo exited during startup — last lines of $LOG:" >&2
    tail -n 20 "$LOG" >&2 || true
    rm -f "$PID_FILE"
    exit 1
  fi
  if curl -fsS "http://$CTRL/version" >/dev/null 2>&1; then
    UP=1; break
  fi
  sleep 0.1
done

if [[ "$UP" -ne 1 ]]; then
  echo "warning: controller didn't respond in 15s — check $LOG" >&2
  echo "(mihomo may still be starting; default route will be whatever the cache holds)" >&2
  exit 0
fi

curl -fsS -X PUT "http://$CTRL/proxies/Default" \
  -H 'Content-Type: application/json' \
  -d "{\"name\":\"$TARGET\"}" >/dev/null

# ── Anthropic node selection (strict: always one specific node) ──────────
NODENAME_FILE="$ROOT/run_proxy_nodename.txt"

put_json() {  # path payload  → echoes HTTP code
  curl -fsS -o /dev/null -w '%{http_code}' -X PUT "http://$CTRL$1" \
    -H 'Content-Type: application/json' -d "$2"
}
urlenc() { python3 -c "import urllib.parse,sys;print(urllib.parse.quote(sys.argv[1],safe=''))" "$1"; }

# wait for the subscription provider to populate (first run can take several seconds)
echo "loading subscription nodes..."
COUNT=0
for _ in $(seq 1 75); do
  COUNT="$(curl -fsS "http://$CTRL/providers/proxies/sub" 2>/dev/null \
    | python3 -c "import json,sys
try: print(len(json.load(sys.stdin).get('proxies',[])))
except: print(0)" 2>/dev/null || echo 0)"
  [[ "${COUNT:-0}" -gt 0 ]] && break
  sleep 0.2
done
[[ "${COUNT:-0}" -gt 0 ]] || { echo "no nodes loaded from subscription — see $LOG" >&2; exit 1; }

NODES_TMP="$(mktemp)"
trap 'rm -f "$NODES_TMP"' EXIT
curl -fsS "http://$CTRL/providers/proxies/sub" \
  | python3 -c "import json,sys
for p in json.load(sys.stdin).get('proxies',[]): print(p['name'])" > "$NODES_TMP"
NODE_COUNT="$(awk 'END{print NR}' "$NODES_TMP")"

ANTHROPIC_NODE=""
PINNED_FROM_FILE=0

# 1) try the saved name first
if [[ -s "$NODENAME_FILE" ]]; then
  WANT="$(awk 'NF && $0 !~ /^[[:space:]]*#/ {sub(/^[[:space:]]+/,""); sub(/[[:space:]]+$/,""); print; exit}' "$NODENAME_FILE")"
  if [[ -n "$WANT" ]] && grep -Fxq -- "$WANT" "$NODES_TMP"; then
    ANTHROPIC_NODE="$WANT"
    PINNED_FROM_FILE=1
    echo "Anthropic node: matched run_proxy_nodename.txt → '$ANTHROPIC_NODE'"
  elif [[ -n "$WANT" ]]; then
    echo "run_proxy_nodename.txt has '$WANT' but no subscription node matches exactly — entering interactive picker."
  fi
fi

# 2) fall through to interactive picker
if [[ -z "$ANTHROPIC_NODE" ]]; then
  if [[ ! -t 0 ]]; then
    echo "interactive selection required, but stdin is not a TTY." >&2
    echo "available node names:" >&2
    cat "$NODES_TMP" >&2
    echo "set one (exact match) into run_proxy_nodename.txt and re-run." >&2
    exit 1
  fi
  echo
  echo "subscription nodes ($NODE_COUNT):"
  nl -ba -w3 -s') ' "$NODES_TMP"
  echo
  while :; do
    printf 'select Anthropic node [number / exact name / substring / q]: '
    if ! IFS= read -r CHOICE; then
      echo "abort." >&2; exit 1
    fi
    # trim
    CHOICE="${CHOICE#"${CHOICE%%[![:space:]]*}"}"
    CHOICE="${CHOICE%"${CHOICE##*[![:space:]]}"}"
    case "$CHOICE" in
      q|Q)  echo "aborted." >&2; exit 1 ;;
      "")   continue ;;
    esac
    # numeric → index in full list
    if [[ "$CHOICE" =~ ^[0-9]+$ ]] && (( CHOICE >= 1 && CHOICE <= NODE_COUNT )); then
      ANTHROPIC_NODE="$(awk -v n="$CHOICE" 'NR==n{print;exit}' "$NODES_TMP")"
      break
    fi
    # exact name
    if grep -Fxq -- "$CHOICE" "$NODES_TMP"; then
      ANTHROPIC_NODE="$CHOICE"; break
    fi
    # substring filter (case-insensitive), preserve original line numbers
    MATCHES_NL="$(grep -niF -- "$CHOICE" "$NODES_TMP" || true)"
    M_COUNT="$(printf '%s' "$MATCHES_NL" | awk 'NF{c++}END{print c+0}')"
    if [[ "$M_COUNT" -eq 0 ]]; then
      echo "  no match for '$CHOICE'"
    elif [[ "$M_COUNT" -eq 1 ]]; then
      ANTHROPIC_NODE="$(printf '%s' "$MATCHES_NL" | sed -E 's/^[0-9]+://')"
      break
    else
      echo "  $M_COUNT matches:"
      printf '%s\n' "$MATCHES_NL" | awk -F: '{n=$1; sub(/^[0-9]+:/,""); printf "  %3d) %s\n", n, $0}'
      echo "  refine with substring, exact name, or one of the numbers above."
    fi
  done
  printf '%s\n' "$ANTHROPIC_NODE" > "$NODENAME_FILE"
  echo "saved selection → run_proxy_nodename.txt"
fi

# 3) pin SubManual to the chosen node and route Anthropic through it
PAYLOAD="$(python3 -c 'import json,sys;print(json.dumps({"name":sys.argv[1]}))' "$ANTHROPIC_NODE")"
CODE="$(put_json "/proxies/SubManual" "$PAYLOAD" || echo 000)"
if [[ "$CODE" != "204" ]]; then
  echo "failed to pin '$ANTHROPIC_NODE' on SubManual (HTTP $CODE)" >&2
  exit 1
fi
put_json "/proxies/Anthropic" '{"name":"SubManual"}' >/dev/null
ACTIVE_NODE="$ANTHROPIC_NODE"

# 4) speed test on the actual chosen node
echo "speed test → $ACTIVE_NODE"
ENC="$(urlenc "$ACTIVE_NODE")"
RAW="$(curl -fsS --max-time 8 \
  "http://$CTRL/proxies/${ENC}/delay?timeout=5000&url=https%3A%2F%2Fwww.gstatic.com%2Fgenerate_204" \
  || true)"
if [[ -n "$RAW" ]]; then
  printf '%s\n' "$RAW" | python3 -c "import json,sys
try:
    d=json.loads(sys.stdin.read())
    if 'delay' in d: print(f'  latency: {d[\"delay\"]} ms')
    else: print(f'  result:  {d}')
except Exception as e:
    print(f'  (parse error: {e})')"
else
  echo "  (no response — node may be unreachable)"
fi

cat <<EOF

mihomo started (pid=$PID)
  default route   → $TARGET
  Anthropic node  → ${ACTIVE_NODE:-<unknown>}
  inbound         → http+socks5 on 127.0.0.1:7891
  controller      → http://$CTRL
  log             → $LOG

to use in current shell:  source ./scripts/proxy-env.sh
to stop:                  ./scripts/stop.sh
EOF
