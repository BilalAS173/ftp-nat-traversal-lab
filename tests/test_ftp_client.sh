#!/usr/bin/env bash
# Canonical raw-socket FTP client tests: passive, active, STOR, checksum guard,
# and the legacy bin/ftpclient.py wrapper.
# Run: tests/rootless.sh bash tests/test_ftp_client.sh
set -u
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "ok - $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL - $1"; }

bash bin/setup.sh >/dev/null 2>&1 && ok "setup (with services)" || bad "setup (with services)"
SUM=$(md5sum ftproot/putfile.bin | awk '{print $1}')

ip netns exec client python3 bin/ftp_client.py 10.0.2.2 putfile.bin /tmp/canon_get \
  --mode passive --checksum "$SUM" \
  && [[ $(md5sum /tmp/canon_get | awk '{print $1}') == "$SUM" ]] \
  && ok "canonical client passive RETR + checksum" || bad "canonical client passive RETR + checksum"

ip netns exec client python3 bin/ftpclient.py 10.0.2.2 putfile.bin /tmp/wrap_get \
  --mode passive --checksum "$SUM" \
  && [[ $(md5sum /tmp/wrap_get | awk '{print $1}') == "$SUM" ]] \
  && ok "legacy wrapper passive RETR + checksum" || bad "legacy wrapper passive RETR + checksum"

ip netns exec router iptables -t nat -A PREROUTING -i sr0 -p tcp -d 10.0.2.1 \
  --dport 2020 -j DNAT --to-destination 10.0.1.2:2020
ip netns exec client python3 bin/ftp_client.py 10.0.2.2 putfile.bin /tmp/canon_act \
  --mode active --port-bind 10.0.1.2:2020 --port-announce 10.0.2.1 \
  --timeout 8 --checksum "$SUM" \
  && [[ $(md5sum /tmp/canon_act | awk '{print $1}') == "$SUM" ]] \
  && ok "canonical client active RETR + checksum" || bad "canonical client active RETR + checksum"
ip netns exec router iptables -t nat -D PREROUTING -i sr0 -p tcp -d 10.0.2.1 \
  --dport 2020 -j DNAT --to-destination 10.0.1.2:2020

echo "canonical upload" > /tmp/canon_up
ip netns exec client python3 bin/ftp_client.py 10.0.2.2 put /tmp/canon_up canon_up.bin \
  --mode passive --timeout 8 \
  && [[ -f ftproot/canon_up.bin ]] \
  && ok "canonical client STOR" || bad "canonical client STOR"

rm -f /tmp/bad_get
if ip netns exec client python3 bin/ftp_client.py 10.0.2.2 putfile.bin /tmp/bad_get \
  --mode passive --checksum deadbeef >/dev/null 2>&1; then
  bad "checksum mismatch exits nonzero"
elif [[ -f /tmp/bad_get ]]; then
  ok "checksum mismatch exits nonzero"
else
  bad "checksum mismatch exits nonzero"
fi

bash bin/teardown.sh >/dev/null 2>&1
echo "----"; echo "pass=$PASS fail=$FAIL"; [[ $FAIL -eq 0 ]]
