#!/usr/bin/env bash
# Step 7: server behind R1, public client, DNAT for port 21 and passive range.
# Run: tests/rootless.sh bash tests/test_swapped_dnat.sh
set -u
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "ok - $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL - $1"; }

bash bin/setup_swapped.sh >/dev/null 2>&1 && ok "setup (swapped four-namespace topology)" || bad "setup"
SUM=$(md5sum ftproot/putfile.bin | awk '{print $1}')

if ip netns exec client python3 bin/ftp_client.py 10.0.12.1 putfile.bin /tmp/no_forward \
  --mode passive --timeout 4 >/dev/null 2>&1; then
  bad "passive FTP fails without DNAT"
else
  ok "passive FTP fails without DNAT"
fi

bash bin/port_forward.sh control-only >/dev/null 2>&1 && ok "control-only DNAT applied" || bad "control-only DNAT applied"
if ip netns exec client python3 bin/ftp_client.py 10.0.12.1 putfile.bin /tmp/control_only \
  --mode passive --timeout 4 >/dev/null 2>&1; then
  bad "passive data fails without passive-range DNAT"
else
  ok "passive data fails without passive-range DNAT"
fi

bash bin/port_forward.sh off >/dev/null 2>&1 || true
bash bin/port_forward.sh on >/dev/null 2>&1 && ok "full DNAT applied" || bad "full DNAT applied"
ip netns exec client python3 bin/ftp_client.py 10.0.12.1 putfile.bin /tmp/full_forward \
  --mode passive --timeout 8 --checksum "$SUM" \
  && [[ $(md5sum /tmp/full_forward | awk '{print $1}') == "$SUM" ]] \
  && ok "passive FTP succeeds with full DNAT" || bad "passive FTP succeeds with full DNAT"

bash bin/port_forward.sh off >/dev/null 2>&1 || true
bash bin/teardown_swapped.sh >/dev/null 2>&1 || true
echo "----"; echo "pass=$PASS fail=$FAIL"; [[ $FAIL -eq 0 ]]
