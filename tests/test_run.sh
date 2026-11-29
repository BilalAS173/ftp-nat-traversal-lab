#!/usr/bin/env bash
# Driver tests: CSV metrics, S2/S5 pass, impairment changes duration.
# Run: tests/rootless.sh bash tests/test_run.sh
set -u
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "ok - $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL - $1"; }
CSV=results/results.csv
rm -f "$CSV"

bash bin/run.sh --scenario all >/dev/null 2>&1 && ok "run.sh all exits 0" || bad "run.sh all exits 0"
head -1 "$CSV" | grep -q 'scenario,profile,pass,duration_ms,bytes,retransmits,md5_ok,error' \
  && ok "CSV header correct" || bad "CSV header correct"
awk -F, 'NR>1 && $1=="S2" && $3=="y" && $7=="y"' "$CSV" | grep -q . && ok "S2 pass=y md5_ok=y" || bad "S2 pass=y md5_ok=y"
awk -F, 'NR>1 && $1=="S5" && $3=="y" && $7=="y"' "$CSV" | grep -q . && ok "S5 pass=y md5_ok=y" || bad "S5 pass=y md5_ok=y"
awk -F, 'NR>1 && $1=="S1"{print $8}' "$CSV" | grep -qi 'timed out' \
  && ok "S1 error text recorded (timeout)" || bad "S1 error text recorded (timeout)"

bash bin/run.sh --scenario S2 --delay 50 --loss 2 --rate 10mbit >/dev/null 2>&1 \
  && ok "S2 impaired run exits 0" || bad "S2 impaired run exits 0"
IMP_DUR=$(awk -F, '$1=="S2" && $2=="d50-l2-r10mbit"{print $4}' "$CSV" | tail -1)
PLAIN_DUR=$(awk -F, '$1=="S2" && $2=="d0-l0-roff"{print $4}' "$CSV" | tail -1)
awk -v a="$IMP_DUR" -v b="$PLAIN_DUR" 'BEGIN{exit !(a+0 > b+0)}' \
  && ok "impaired duration ($IMP_DUR) > plain ($PLAIN_DUR)" || bad "impaired duration ($IMP_DUR) > plain ($PLAIN_DUR)"

bash bin/teardown.sh >/dev/null 2>&1
echo "----"; echo "pass=$PASS fail=$FAIL"; [[ $FAIL -eq 0 ]]
