#!/usr/bin/env bash
# Topology tests for setup/teardown. Run rootless-safe:
#   tests/rootless.sh bash tests/test_topology.sh
# (rootless.sh wraps in unshare -Urmn; under real sudo it runs directly)
set -u
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "ok - $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL - $1"; }

bash bin/setup.sh && ok "setup run 1" || bad "setup run 1"
bash bin/setup.sh && ok "setup run 2 (idempotent)" || bad "setup run 2 (idempotent)"

ip netns list | grep -q client && ip netns list | grep -q router && ip netns list | grep -q server \
  && ok "all 3 namespaces exist" || bad "all 3 namespaces exist"

ip netns exec client ping -c1 -W2 10.0.2.2 >/dev/null 2>&1 \
  && ok "client->server ping via NAT" || bad "client->server ping via NAT"

ip netns exec router sysctl -n net.ipv4.ip_forward | grep -q '^1$' \
  && ok "router ip_forward=1" || bad "router ip_forward=1"

ip netns exec router iptables -t nat -S POSTROUTING | grep -q '10.0.1.0/24.*MASQUERADE' \
  && ok "MASQUERADE rule present" || bad "MASQUERADE rule present"

bash bin/teardown.sh && ok "teardown" || bad "teardown"
ip netns list | grep -qE 'client|router|server' && bad "namespaces gone" || ok "namespaces gone"

echo "----"; echo "pass=$PASS fail=$FAIL"; [[ $FAIL -eq 0 ]]
