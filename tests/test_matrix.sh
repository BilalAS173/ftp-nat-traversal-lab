#!/usr/bin/env bash
# Full scenario matrix: S1 fails, S2-S5 pass, helper rule fires, pcap readable.
# Run: tests/rootless.sh bash tests/test_matrix.sh
set -u
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "ok - $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL - $1"; }
CSV=results/results.csv

rm -f "$CSV" pcaps/*.pcap
OUT=$(bash bin/run.sh --scenario all 2>&1)

grep -q '^S1 .*pass=n' <<<"$OUT" && ok "S1 fails as expected" || bad "S1 fails as expected"
grep -q '^S2 .*pass=y' <<<"$OUT" && ok "S2 passes" || bad "S2 passes"
grep -q '^S3 .*pass=y' <<<"$OUT" && ok "S3 (conntrack helper) passes" || bad "S3 (conntrack helper) passes"
grep -q '^S4 .*pass=y' <<<"$OUT" && ok "S4 (port forward) passes" || bad "S4 (port forward) passes"
grep -q '^S5 .*pass=y' <<<"$OUT" && ok "S5 passes" || bad "S5 passes"

# helper match counter >0 — direct active transfer with rule applied manually
# (run.sh S3 owns its own rule copy, so use a raw transfer here)
ip netns exec client true 2>/dev/null || bash bin/setup.sh >/dev/null 2>&1
ip netns exec router modprobe nf_conntrack_ftp 2>/dev/null
ip netns exec router modprobe nf_nat_ftp 2>/dev/null
ip netns exec router iptables -t raw -A PREROUTING -p tcp --dport 21 -d 10.0.2.2 -j CT --helper ftp
ip netns exec client python3 bin/ftpclient.py 10.0.2.2 putfile.bin /tmp/hh --mode active --timeout 6 >/dev/null 2>&1
CNT=$(ip netns exec router iptables -t raw -L PREROUTING -v | awk '$3=="CT"&&/helper ftp/{print $1}')
ip netns exec router iptables -t raw -D PREROUTING -p tcp --dport 21 -d 10.0.2.2 -j CT --helper ftp
awk -v c="$CNT" 'BEGIN{exit !(c+0 > 0)}' && ok "helper rule matched pkgs=$CNT" || bad "helper rule matched pkgs=$CNT"

# S1 pcap contains a PORT command
bash bin/run.sh --scenario S1 --pcap >/dev/null 2>&1
tshark -r pcaps/S1.pcap -Y 'ftp.request.command == "PORT"' 2>/dev/null | grep -q PORT \
  && ok "S1 pcap has PORT command" || bad "S1 pcap has PORT command"

bash bin/teardown.sh >/dev/null 2>&1
echo "----"; echo "pass=$PASS fail=$FAIL"; [[ $FAIL -eq 0 ]]
