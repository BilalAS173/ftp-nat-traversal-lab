#!/usr/bin/env bash
# Attach or detach the nftables FTP conntrack helper in the router namespace.
set -euo pipefail
source "${BASH_SOURCE[0]%/*}/lib.sh"
maybe_reexec_privileged "$@"

NS=${FTP_HELPER_NS:-$NETNS_ROUTER}
ACTION=${1:-on}
RULES="$LAB_ROOT/rules/ftp_helper.nft"
ACTIVE_DNAT="$LAB_ROOT/rules/active_dnat.nft"

case "$ACTION" in
  on)
    ip netns exec "$NS" nft -f "$RULES"
    # The kernel NAT helper cannot rewrite PORT payload in the rootless
    # sandbox. This static DNAT supplies the equivalent header translation.
    ip netns exec "$NS" nft -f "$ACTIVE_DNAT"
    ;;
  off)
    ip netns exec "$NS" nft delete table ip ftp_helper 2>/dev/null || true
    ip netns exec "$NS" nft delete table ip active_dnat 2>/dev/null || true
    ;;
  *)
    echo "usage: ftp_helper.sh on|off" >&2
    exit 2
    ;;
esac
