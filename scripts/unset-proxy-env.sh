# shellcheck shell=sh
# Source me — do not execute:
#   source ./scripts/unset-proxy-env.sh

(return 0 2>/dev/null) || { echo "unset-proxy-env.sh must be sourced:  source $0" >&2; exit 1; }

unset HTTPS_PROXY HTTP_PROXY ALL_PROXY NO_PROXY
unset https_proxy http_proxy all_proxy no_proxy

echo "proxy env unset for this shell"
