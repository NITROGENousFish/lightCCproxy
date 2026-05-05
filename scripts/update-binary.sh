#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(dirname "$SCRIPT_DIR")"
cd "$ROOT"

OS="$(uname -s | tr '[:upper:]' '[:lower:]')"
RAW_ARCH="$(uname -m)"
case "$RAW_ARCH" in
  x86_64|amd64)  ARCH=amd64 ;;
  arm64|aarch64) ARCH=arm64 ;;
  *) echo "unsupported arch: $RAW_ARCH" >&2; exit 1 ;;
esac
case "$OS" in
  darwin|linux) ;;
  *) echo "unsupported os: $OS" >&2; exit 1 ;;
esac

mkdir -p bin

if [[ -n "${TAG_OVERRIDE:-}" ]]; then
  TAG="$TAG_OVERRIDE"
  echo "tag (override): $TAG"
else
  echo "fetching latest mihomo release tag..."
  RELEASE_JSON="$(curl -fsSL https://api.github.com/repos/MetaCubeX/mihomo/releases/latest)" \
    || { echo "failed to query GitHub API (network? rate-limit?)" >&2;
         echo "you can override:  TAG_OVERRIDE=v1.19.0 $0" >&2;
         exit 1; }
  TAG="$(printf '%s\n' "$RELEASE_JSON" \
        | grep -m1 '"tag_name"' \
        | sed -E 's/.*"tag_name": *"([^"]+)".*/\1/' || true)"
  if [[ -z "$TAG" ]]; then
    echo "could not parse tag_name from GitHub API response" >&2
    echo "you can override:  TAG_OVERRIDE=v1.19.0 $0" >&2
    exit 1
  fi
  echo "tag: $TAG"
fi

ASSET="mihomo-${OS}-${ARCH}-${TAG}.gz"
URL="https://github.com/MetaCubeX/mihomo/releases/download/${TAG}/${ASSET}"

if [[ -f run/mihomo.pid ]] && kill -0 "$(cat run/mihomo.pid)" 2>/dev/null; then
  echo "note: mihomo is currently running. Binary will be replaced;"
  echo "      restart with:  ./scripts/stop.sh && ./scripts/start.sh <mode>"
fi

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

echo "downloading $URL"
curl -fL -o "$TMP/${ASSET}" "$URL"

echo "decompressing..."
gunzip -f "$TMP/${ASSET}"
# After gunzip the file is named without the .gz suffix
DECOMPRESSED="$TMP/mihomo-${OS}-${ARCH}-${TAG}"
[[ -f "$DECOMPRESSED" ]] || { echo "expected $DECOMPRESSED after gunzip; layout changed?" >&2; exit 1; }

mv "$DECOMPRESSED" bin/mihomo.new
chmod +x bin/mihomo.new
mv bin/mihomo.new bin/mihomo

echo
echo "installed:"
./bin/mihomo -v
