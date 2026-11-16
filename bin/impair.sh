#!/usr/bin/env bash
# impair.sh — tc netem+tbf impairments on router interfaces.
# Usage: impair.sh clear
#        impair.sh <delay_ms> <loss_pct> <rate>      e.g.: impair.sh 50 2 10mbit
# netem and tbf stack: tbf is root qdisc (handle 1:), netem is its child (30:).
source "${BASH_SOURCE[0]%/*}/lib.sh"
maybe_reexec_privileged "$0" "$@"
require_root
check_deps

IFACES=(cr0 sr0)   # both router-facing interfaces (both directions impaired)

clear_impair() {
  local ns="$NETNS_ROUTER" if
  for if in "${IFACES[@]}"; do
    ip netns exec "$ns" tc qdisc del dev "$if" root 2>/dev/null || true
  done
}

apply_impair() {
  local delay_ms=$1 loss_pct=$2 rate=$3 ns="$NETNS_ROUTER" if
  for if in "${IFACES[@]}"; do
    ip netns exec "$ns" tc qdisc replace dev "$if" root handle 1: \
      tbf rate "$rate" latency 50ms burst 32kbit
    ip netns exec "$ns" tc qdisc add dev "$if" parent 1: handle 30: \
      netem delay "${delay_ms}ms" loss "${loss_pct}%" limit 10000
  done
}

case "${1:-}" in
  clear)
    clear_impair
    echo "impair: off"
    ;;
  "")
    echo "usage: $0 clear | <delay_ms> <loss_pct> <rate>" >&2
    exit 2
    ;;
  *)
    [[ $# -eq 3 ]] || { echo "usage: $0 clear | <delay_ms> <loss_pct> <rate>" >&2; exit 2; }
    apply_impair "$@"
    echo "impair: delay=${1}ms loss=${2}% rate=$3 on ${IFACES[*]}"
    ;;
esac
