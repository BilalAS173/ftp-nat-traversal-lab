#!/usr/bin/env bash
# Tear down the swapped four-namespace topology.
set -uo pipefail
source "${BASH_SOURCE[0]%/*}/lib.sh"
maybe_reexec_privileged "$@"

ip netns exec r1 nft delete table ip lab_dnat 2>/dev/null || true
ip netns exec r1 nft delete table ip lab_nat 2>/dev/null || true
PIDS="$LAB_ROOT/.superpowers/swapped.pids"
if [[ -f "$PIDS" ]]; then
  while read -r pid; do kill "$pid" 2>/dev/null || true; done < "$PIDS"
  rm -f "$PIDS"
fi
pkill -f 'bin/ftpserver.py --host 192.168.1.10' 2>/dev/null || true
for ns in client r1 r2 server; do ip netns del "$ns" 2>/dev/null || true; done
echo "swapped topology removed"
