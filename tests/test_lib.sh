#!/usr/bin/env bash
# Tests for bin/lib.sh — run: bash tests/test_lib.sh
set -u
PASS=0; FAIL=0
ok()   { PASS=$((PASS+1)); echo "ok - $1"; }
bad()  { FAIL=$((FAIL+1)); echo "FAIL - $1"; }

# T1: constants defined after sourcing
source bin/lib.sh
set +e   # tests assert exit codes explicitly; lib.sh's set -e must not kill the harness
ok "source succeeds"
[[ ${NETNS_CLIENT:-} == client && ${NETNS_ROUTER:-} == router && ${NETNS_SERVER:-} == server ]] \
  && ok "netns constants" || bad "netns constants"
[[ ${CLIENT_IP:-} == 10.0.1.2/24 && ${ROUTER_LAN_IP:-} == 10.0.1.1/24 && ${ROUTER_WAN_IP:-} == 10.0.2.1/24 && ${SERVER_IP:-} == 10.0.2.2/24 ]] \
  && ok "ip constants" || bad "ip constants"
[[ ${RESULTS_DIR:-} == results && ${PCAPS_DIR:-} == pcaps && ${TEST_FILE_SIZE:-} == 1M ]] \
  && ok "dir/size constants" || bad "dir/size constants"

# T2: check_deps passes silently when all binaries present
out=$(check_deps 2>&1); rc=$?
[[ $rc -eq 0 && -z $out ]] && ok "check_deps silent pass" || bad "check_deps silent pass (rc=$rc out=$out)"

# T3: check_deps accumulates ALL missing binaries into ONE error, exit 1
out=$(PATH=/nonexistent check_deps 2>&1); rc=$?
[[ $rc -eq 1 ]] && ok "check_deps exit 1 when deps missing" || bad "check_deps rc=$rc"
for b in ip iptables tc python3 tcpdump nstat md5sum curl awk; do
  grep -qw "$b" <<<"$out" && ok "lists missing: $b" || bad "lists missing: $b"
done

# T4: pre_clean idempotent — twice with no namespaces present, exit 0 both times
pre_clean && ok "pre_clean run 1" || bad "pre_clean run 1"
pre_clean && ok "pre_clean run 2 (idempotent)" || bad "pre_clean run 2 (idempotent)"

# T5: cleanup alias + userns re-exec helper exist
declare -F cleanup >/dev/null && ok "cleanup alias exists" || bad "cleanup alias exists"
declare -F maybe_reexec_privileged >/dev/null && ok "maybe_reexec_privileged exists" || bad "maybe_reexec_privileged exists"

# T6: read_nstat returns the metric value (nstat -z prints a comment line first)
[[ $(read_nstat TcpRetransSegs) =~ ^[0-9]+$ ]] \
  && ok "read_nstat numeric" || bad "read_nstat numeric"

# T7: missing-binary invocation prints ONE combined error, not a cascade
out=$(env PATH=/nonexistent /usr/bin/bash bin/run.sh --scenario S5 2>&1); rc=$?
[[ $rc -eq 1 && $out == *"missing required binaries"* && $out != *"command not found"* ]] \
  && ok "stripped PATH: one combined error" || bad "stripped PATH: one combined error (rc=$rc out=$out)"

# T8: server backend interface — vsftpd config present, explicit python backend works
[[ -f vsftpd.conf ]] && ok "vsftpd.conf present" || bad "vsftpd.conf present"
[[ $(FTP_BACKEND=python select_ftp_backend) == python ]] \
  && ok "select_ftp_backend python" || bad "select_ftp_backend python"

echo "----"; echo "pass=$PASS fail=$FAIL"; [[ $FAIL -eq 0 ]]
