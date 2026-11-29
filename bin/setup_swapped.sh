#!/usr/bin/env bash
# Four-namespace topology with the FTP server behind R1 and a public client.
set -euo pipefail
source "${BASH_SOURCE[0]%/*}/lib.sh"
maybe_reexec_privileged "$@"
check_deps

for ns in client r1 r2 server; do
  ip netns del "$ns" 2>/dev/null || true
done

for ns in client r1 r2 server; do ip netns add "$ns"; done

ip link add c0 type veth peer name r2-pub
ip link add r1-b type veth peer name r2-b
ip link add r1-a type veth peer name s0
ip link set c0 netns client
ip link set r2-pub netns r2
ip link set r1-b netns r1
ip link set r2-b netns r2
ip link set r1-a netns r1
ip link set s0 netns server

ip netns exec client ip addr add 203.0.113.10/24 dev c0
ip netns exec r2 ip addr add 203.0.113.1/24 dev r2-pub
ip netns exec r1 ip addr add 10.0.12.1/30 dev r1-b
ip netns exec r2 ip addr add 10.0.12.2/30 dev r2-b
ip netns exec r1 ip addr add 192.168.1.1/24 dev r1-a
ip netns exec server ip addr add 192.168.1.10/24 dev s0

for ns in client r1 r2 server; do ip netns exec "$ns" ip link set lo up; done
ip netns exec client ip link set c0 up
ip netns exec r2 ip link set r2-pub up
ip netns exec r2 ip link set r2-b up
ip netns exec r1 ip link set r1-b up
ip netns exec r1 ip link set r1-a up
ip netns exec server ip link set s0 up

for ns in r1 r2; do ip netns exec "$ns" sysctl -qw net.ipv4.ip_forward=1; done
ip netns exec client ip route add default via 203.0.113.1
ip netns exec server ip route add default via 192.168.1.1
ip netns exec r1 ip route add default via 10.0.12.2
# R2 deliberately has no route to 192.168.1.0/24.

ip netns exec r1 nft -f "$LAB_ROOT/rules/r1_nat.nft"

ensure_dirs
if [[ ! -f "$FTP_ROOT/putfile.bin" ]]; then
  head -c 1048576 /dev/urandom > "$FTP_ROOT/putfile.bin"
fi
PIDS="$LAB_ROOT/.superpowers/swapped.pids"
mkdir -p "${PIDS%/*}"
: > "$PIDS"
ip netns exec server python3 "$LAB_ROOT/bin/ftpserver.py" \
  --host 192.168.1.10 --root "$FTP_ROOT" \
  --pasv-min 50000 --pasv-max 50010 --pasv-address 10.0.12.1 \
  > /tmp/ftp_swapped.log 2>&1 &
echo $! >> "$PIDS"
sleep 1
echo "swapped topology ready: client=203.0.113.10 server=192.168.1.10 nat=10.0.12.1"
