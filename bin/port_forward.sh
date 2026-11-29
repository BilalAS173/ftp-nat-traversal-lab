#!/usr/bin/env bash
# Apply inbound DNAT rules in r1 for the swapped server-behind-NAT topology.
set -euo pipefail
source "${BASH_SOURCE[0]%/*}/lib.sh"
maybe_reexec_privileged "$@"

ACTION=${1:-on}
case "$ACTION" in
  on)
    ip netns exec r1 nft -f "$LAB_ROOT/rules/dnat_full.nft"
    ;;
  control-only)
    ip netns exec r1 nft -f "$LAB_ROOT/rules/dnat_control.nft"
    ;;
  off)
    ip netns exec r1 nft delete table ip lab_dnat 2>/dev/null || true
    ;;
  *)
    echo "usage: port_forward.sh on|control-only|off" >&2
    exit 2
    ;;
esac
