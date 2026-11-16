#!/usr/bin/env bash
# Impairment tests: netem+tbf must stack on router ifaces, then clear.
# Run: tests/rootless.sh bash tests/test_impair.sh
set -u
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "ok - $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL - $1"; }

bash bin/setup.sh >/dev/null 2>&1

bash bin/impair.sh 50 2 10mbit >/dev/null 2>&1 && ok "apply_impair exits 0" || bad "apply_impair exits 0"

for IF in cr0 sr0; do
  OUT=$(ip netns exec router tc qdisc show dev $IF)
  echo "$OUT" | grep -q 'netem' && ok "$IF: netem present" || bad "$IF: netem present"
  echo "$OUT" | grep -q 'tbf' && ok "$IF: tbf present" || bad "$IF: tbf present"
done

bash bin/impair.sh clear >/dev/null 2>&1 && ok "clear exits 0" || bad "clear exits 0"
for IF in cr0 sr0; do
  ip netns exec router tc qdisc show dev $IF | grep -qE 'netem|tbf' \
    && bad "$IF: qdiscs cleared" || ok "$IF: qdiscs cleared"
done

bash bin/teardown.sh >/dev/null 2>&1
echo "----"; echo "pass=$PASS fail=$FAIL"; [[ $FAIL -eq 0 ]]
