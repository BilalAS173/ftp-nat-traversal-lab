#!/usr/bin/env bash
# Step 4: nft ct helper attached in the router, active FTP off vs on.
# Run: tests/rootless.sh bash tests/test_ftp_helper.sh
set -u
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "ok - $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL - $1"; }

bash bin/setup.sh >/dev/null 2>&1 && ok "setup (3-namespace client-behind-NAT)" || bad "setup"
SUM=$(md5sum ftproot/putfile.bin | awk '{print $1}')

if ip netns exec client python3 bin/ftp_client.py 10.0.2.2 putfile.bin /tmp/helper_off \
  --mode active --timeout 4 >/dev/null 2>&1; then
  bad "active FTP fails with helper off"
else
  ok "active FTP fails with helper off"
fi

bash bin/ftp_helper.sh on >/dev/null 2>&1 && ok "nft ftp helper rule applied" || bad "nft ftp helper rule applied"

ip netns exec router nft list ruleset | grep -q 'ct helper set "ftp_helper"' \
  && ok "ct helper rule present" || bad "ct helper rule present"

ip netns exec client python3 bin/ftp_client.py 10.0.2.2 putfile.bin /tmp/helper_on \
  --mode active --timeout 6 --checksum "$SUM" \
  --port-bind 10.0.1.2:2020 --port-announce 10.0.2.1 \
  && [[ $(md5sum /tmp/helper_on | awk '{print $1}') == "$SUM" ]] \
  && ok "active FTP succeeds with helper on" || bad "active FTP succeeds with helper on"

bash bin/ftp_helper.sh off >/dev/null 2>&1 || true
bash bin/teardown.sh >/dev/null 2>&1 || true
echo "----"; echo "pass=$PASS fail=$FAIL"; [[ $FAIL -eq 0 ]]
