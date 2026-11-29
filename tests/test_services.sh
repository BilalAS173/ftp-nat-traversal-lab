#!/usr/bin/env bash
# Service tests: FTP (active+passive, get+put) and HTTP reachable from client ns.
# Run: tests/rootless.sh bash tests/test_services.sh
set -u
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "ok - $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL - $1"; }

bash bin/setup.sh >/dev/null 2>&1 && ok "setup (with services)" || bad "setup (with services)"
[[ -f ftproot/putfile.bin ]] && ok "test file staged in ftproot" || bad "test file staged in ftproot"

SUM=$(md5sum ftproot/putfile.bin | awk '{print $1}')

# passive FTP download (curl default)
ip netns exec client curl -s --max-time 10 ftp://10.0.2.2/putfile.bin -o /tmp/dl_pasv \
  && [[ $(md5sum /tmp/dl_pasv | awk '{print $1}') == "$SUM" ]] \
  && ok "ftp passive RETR + md5" || bad "ftp passive RETR + md5"

# active FTP download (PORT) — server-side support; the lab's NAT emulation
# drops fresh server->client conns, so give it the static forward (as S4 does)
ip netns exec router iptables -t nat -A PREROUTING -i sr0 -p tcp -d 10.0.2.1 \
  --dport 2020 -j DNAT --to-destination 10.0.1.2:2020
ip netns exec client python3 bin/ftpclient.py 10.0.2.2 putfile.bin /tmp/dl_act \
  --mode active --port-bind 10.0.1.2:2020 --port-announce 10.0.2.1 --timeout 8 \
  && [[ $(md5sum /tmp/dl_act | awk '{print $1}') == "$SUM" ]] \
  && ok "ftp active RETR + md5" || bad "ftp active RETR + md5"
ip netns exec router iptables -t nat -D PREROUTING -i sr0 -p tcp -d 10.0.2.1 \
  --dport 2020 -j DNAT --to-destination 10.0.1.2:2020

# ftp upload (STOR)
ip netns exec client curl -s --max-time 10 -T /etc/hostname ftp://10.0.2.2/upfile.bin \
  && [[ -f ftproot/upfile.bin ]] \
  && ok "ftp STOR" || bad "ftp STOR"

# http baseline
ip netns exec client curl -s --max-time 10 http://10.0.2.2:8000/putfile.bin -o /tmp/dl_http \
  && [[ $(md5sum /tmp/dl_http | awk '{print $1}') == "$SUM" ]] \
  && ok "http GET + md5" || bad "http GET + md5"

bash bin/teardown.sh >/dev/null 2>&1
echo "----"; echo "pass=$PASS fail=$FAIL"; [[ $FAIL -eq 0 ]]
