#!/usr/bin/env bash
# setup.sh — build the 3-namespace NAT topology (and services in Task 3).
source "${BASH_SOURCE[0]%/*}/lib.sh"
maybe_reexec_privileged "$0" "$@"
require_root
check_deps
ensure_dirs
pre_clean   # idempotent: clear stale state before building

ns_new() { ip netns add "$1"; }
link_up() { ip -n "$1" link set lo up; }

ns_new "$NETNS_CLIENT"
ns_new "$NETNS_ROUTER"
ns_new "$NETNS_SERVER"

# --- veth pair: client <-> router ---------------------------------------------
ip link add c0 type veth peer name cr0
ip link set c0 netns "$NETNS_CLIENT"
ip link set cr0 netns "$NETNS_ROUTER"

# --- veth pair: router <-> server ---------------------------------------------
ip link add sr0 type veth peer name s0
ip link set s0 netns "$NETNS_SERVER"
ip link set sr0 netns "$NETNS_ROUTER"

# --- addresses -----------------------------------------------------------------
ip -n "$NETNS_CLIENT" addr add "$CLIENT_IP" dev c0
ip -n "$NETNS_ROUTER" addr add "$ROUTER_LAN_IP" dev cr0
ip -n "$NETNS_ROUTER" addr add "$ROUTER_WAN_IP" dev sr0
ip -n "$NETNS_SERVER" addr add "$SERVER_IP" dev s0

ip -n "$NETNS_CLIENT" link set c0 up
ip -n "$NETNS_ROUTER" link set cr0 up
ip -n "$NETNS_ROUTER" link set sr0 up
ip -n "$NETNS_SERVER" link set s0 up

link_up "$NETNS_CLIENT"; link_up "$NETNS_ROUTER"; link_up "$NETNS_SERVER"

# --- routing: default gw for client & server -----------------------------------
ip -n "$NETNS_CLIENT" route add default via "$ROUTER_LAN_IP_PLAIN"
ip -n "$NETNS_SERVER" route add default via "$ROUTER_WAN_IP_PLAIN"

# --- router: forwarding + NAT ---------------------------------------------------
ip netns exec "$NETNS_ROUTER" sysctl -qw net.ipv4.ip_forward=1
ip netns exec "$NETNS_ROUTER" iptables -t nat -A POSTROUTING \
  -s "$CLIENT_IP_PLAIN"/24 -o sr0 -j MASQUERADE

# Emulate real NAT isolation: a fresh server->client connection must not work
# (no route to private space), while replies to MASQUERADE'd conns (which
# appear in FORWARD as ESTABLISHED after conntrack DNAT) must. The static
# port-forward port stays open — that is what S4 (port-forwarding) relies on.
ip netns exec "$NETNS_ROUTER" iptables -A FORWARD -i sr0 -d "$CLIENT_IP_PLAIN"/24 \
  -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT
ip netns exec "$NETNS_ROUTER" iptables -A FORWARD -i sr0 -d "$CLIENT_IP_PLAIN"/24 \
  -p tcp --dport "$FTP_DATA_FWD_PORT" -j ACCEPT
ip netns exec "$NETNS_ROUTER" iptables -A FORWARD -i sr0 -d "$CLIENT_IP_PLAIN"/24 -j DROP

# --- services in the server ns -------------------------------------------------
# Stage a random test file; it is both the FTP and HTTP transfer payload.
dd if=/dev/urandom of="$FTP_ROOT/putfile.bin" bs=1M count=1 status=none

FTP_BACKEND_USED=$(select_ftp_backend)
ip netns exec "$NETNS_SERVER" sh -c \
  "exec bash '$LAB_ROOT/bin/start_ftpserver.sh'" \
  >/dev/null 2>&1 &
ip netns exec "$NETNS_SERVER" sh -c \
  "cd '$FTP_ROOT' && exec python3 -m http.server 8000 --bind $SERVER_IP_PLAIN" \
  >/dev/null 2>&1 &
sleep 0.5   # let listeners come up

echo "services: ftp=$FTP_BACKEND_USED 10.0.2.2:21 http=10.0.2.2:8000 file=putfile.bin"
