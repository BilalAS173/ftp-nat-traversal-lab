#!/usr/bin/env bash
# setup.sh — build the 3-namespace NAT topology (and services in Task 3).
source "$(dirname "$0")/lib.sh"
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

echo "topology: up (client=$CLIENT_IP_PLAIN router=$ROUTER_LAN_IP_PLAIN/$ROUTER_WAN_IP_PLAIN server=$SERVER_IP_PLAIN)"
