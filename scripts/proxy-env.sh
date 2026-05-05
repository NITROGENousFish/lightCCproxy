# shellcheck shell=sh
# Source me in your shell — do not execute:
#   source ./scripts/proxy-env.sh

(return 0 2>/dev/null) || { echo "proxy-env.sh must be sourced:  source $0" >&2; exit 1; }

export HTTPS_PROXY="http://127.0.0.1:7891"
export HTTP_PROXY="http://127.0.0.1:7891"
export ALL_PROXY="socks5h://127.0.0.1:7891"
export NO_PROXY="localhost,127.0.0.1,::1"
export https_proxy="$HTTPS_PROXY"
export http_proxy="$HTTP_PROXY"
export all_proxy="$ALL_PROXY"
export no_proxy="$NO_PROXY"

echo "proxy env set for this shell → 127.0.0.1:7891"
echo "  unset with:  source ./scripts/unset-proxy-env.sh"
