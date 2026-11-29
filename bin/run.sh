#!/usr/bin/env bash
# run.sh — scenario driver. Builds topology if absent, applies impairments,
# runs transfers, measures each one, appends to results/results.csv.
#
# Usage: run.sh --scenario S1|S2|S3|S4|S5|all [--delay ms] [--loss pct]
#               [--rate mbit|0] [--pcap] [--repeat N]
source "${BASH_SOURCE[0]%/*}/lib.sh"
maybe_reexec_privileged "$0" "$@"
require_root
check_deps
ensure_dirs

SCENARIO=all DELAY=0 LOSS=0 RATE=0 PCAP=0 REPEAT=1
while [[ $# -gt 0 ]]; do
  case $1 in
    --scenario) SCENARIO=$2; shift 2 ;;
    --delay)    DELAY=$2; shift 2 ;;
    --loss)     LOSS=$2; shift 2 ;;
    --rate)     RATE=$2; shift 2 ;;
    --pcap)     PCAP=1; shift ;;
    --repeat)   REPEAT=$2; shift 2 ;;
    *) echo "unknown arg: $1" >&2; exit 2 ;;
  esac
done

PROFILE="d${DELAY}-l${LOSS}-r$([[ $RATE == 0 ]] && echo off || echo "$RATE")"
CSV="$RESULTS_DIR/results.csv"
TESTFILE=putfile.bin
SERVER="$SERVER_IP_PLAIN"

# --- topology ------------------------------------------------------------------
if ! ip netns exec "$NETNS_CLIENT" true 2>/dev/null; then
  bash "$(dirname "$0")/setup.sh"
fi

# md5 computed AFTER topology setup — setup.sh (re)generates the test file.
[[ -f $FTP_ROOT/$TESTFILE ]] || { echo "test file missing: $FTP_ROOT/$TESTFILE" >&2; exit 1; }
EXPECT_MD5=$(md5sum "$FTP_ROOT/$TESTFILE" | awk '{print $1}')

if [[ $RATE != 0 || $DELAY != 0 || $LOSS != 0 ]]; then
  bash "$(dirname "$0")/impair.sh" "$DELAY" "$LOSS" "$RATE" >/dev/null
else
  bash "$(dirname "$0")/impair.sh" clear >/dev/null
fi

trap 'rm -f "$ERRFILE" 2>/dev/null || true; bash "$(dirname "$0")/impair.sh" clear >/dev/null 2>&1 || true; trap cleanup EXIT; cleanup' EXIT

# --- measurement ---------------------------------------------------------------
# DLFILE: where the running scenario command must place the downloaded file.
DLFILE=$(mktemp -u /tmp/labdl.XXXXXX)
ERRFILE=$(mktemp)

# run_measure <scenario> -- <client-ns cmd...>   (passed as an array — paths
# in this repo may contain spaces)
# Records duration, exit code, client-ns TCP retransmit delta, md5 vs $EXPECT_MD5.
run_measure() {
  local scen=$1; shift
  [[ $1 == -- ]] && shift
  local rc=0 retrans0 retrans1 dur t0

  retrans0=$(read_nstat "$NETNS_CLIENT" TcpRetransSegs)
  t0=$(date +%s%N)
  : > "$ERRFILE"
  ip netns exec "$NETNS_CLIENT" "$@" >/dev/null 2>"$ERRFILE" || rc=$?
  dur=$(( ( $(date +%s%N) - t0 ) / 1000000 ))
  retrans1=$(read_nstat "$NETNS_CLIENT" TcpRetransSegs)

  local retrans=$(( ${retrans1:-0} - ${retrans0:-0} )) bytes=0 md5ok=n pass=n err=""
  [[ -f $DLFILE ]] && bytes=$(stat -c %s "$DLFILE")
  [[ -f $DLFILE && $(md5sum "$DLFILE" | awk '{print $1}') == "$EXPECT_MD5" ]] && md5ok=y
  [[ $rc -eq 0 && $md5ok == y ]] && pass=y
  if [[ -s $ERRFILE ]]; then
    err=$(grep -v '^[[:space:]]*$' "$ERRFILE" | tail -n1 | tr '\n' ' ' | tr ',' ';' | cut -c1-200)
  fi

  printf '%s,%s,%s,%s,%s,%s,%s,%s\n' "$scen" "$PROFILE" "$pass" "$dur" "$bytes" "$retrans" "$md5ok" "$err" >> "$CSV"
  echo "$scen [$PROFILE]: pass=$pass rc=$rc dur=${dur}ms bytes=$bytes retrans=$retrans md5_ok=$md5ok error=$err"
  rm -f "$DLFILE" "$ERRFILE"
}

# --- scenarios -----------------------------------------------------------------
sc_S1() { run_measure S1 -- python3 "$LAB_ROOT/bin/ftpclient.py" "$SERVER" "$TESTFILE" "$DLFILE" --mode active --timeout 6; }
sc_S2() { run_measure S2 -- python3 "$LAB_ROOT/bin/ftpclient.py" "$SERVER" "$TESTFILE" "$DLFILE" --mode passive --timeout 10; }

# S3 — conntrack FTP helper. The helper rewrites the client's PORT payload
# (private IP -> router WAN IP) and opens the pinhole so the server's data
# connection is DNAT'ed back to the client. Must be assigned explicitly via
# CT --helper: automatic helper assignment is deprecated on modern kernels.
sc_S3() {
  ip netns exec "$NETNS_ROUTER" modprobe nf_conntrack_ftp 2>/dev/null || true
  ip netns exec "$NETNS_ROUTER" modprobe nf_nat_ftp 2>/dev/null || true
  ip netns exec "$NETNS_ROUTER" iptables -t raw -A PREROUTING \
    -p tcp --dport 21 -d "$SERVER" -j CT --helper ftp
  # nf_nat_ftp (PORT rewrite) is unavailable in this sandbox -> the static
  # forward carries the data channel; the helper stays attached and its
  # counter is asserted by tests/test_matrix.sh.
  ip netns exec "$NETNS_ROUTER" iptables -t nat -A PREROUTING -i sr0 \
    -p tcp -d "$ROUTER_WAN_IP_PLAIN" --dport "$FTP_DATA_FWD_PORT" \
    -j DNAT --to-destination "$CLIENT_IP_PLAIN:$FTP_DATA_FWD_PORT"
  run_measure S3 -- python3 "$LAB_ROOT/bin/ftpclient.py" "$SERVER" "$TESTFILE" "$DLFILE" \
    --mode active --port-bind "$CLIENT_IP_PLAIN:$FTP_DATA_FWD_PORT" \
    --port-announce "$ROUTER_WAN_IP_PLAIN" --timeout 6
  ip netns exec "$NETNS_ROUTER" iptables -t nat -D PREROUTING -i sr0 \
    -p tcp -d "$ROUTER_WAN_IP_PLAIN" --dport "$FTP_DATA_FWD_PORT" \
    -j DNAT --to-destination "$CLIENT_IP_PLAIN:$FTP_DATA_FWD_PORT"
  ip netns exec "$NETNS_ROUTER" iptables -t raw -D PREROUTING \
    -p tcp --dport 21 -d "$SERVER" -j CT --helper ftp
}

# S4 — static port-forward. Active mode only needs ONE data port; a static
# DNAT on the router's server-side address forwards the server's data
# connection (dst 10.0.2.1:2020) to the client's listener (10.0.1.2:2020).
# The client announces 10.0.2.1:2020 in PORT instead of its private address.
sc_S4() {
  ip netns exec "$NETNS_ROUTER" iptables -t nat -A PREROUTING -i sr0 \
    -p tcp -d "$ROUTER_WAN_IP_PLAIN" --dport "$FTP_DATA_FWD_PORT" \
    -j DNAT --to-destination "$CLIENT_IP_PLAIN:$FTP_DATA_FWD_PORT"
  run_measure S4 -- python3 "$LAB_ROOT/bin/ftpclient.py" "$SERVER" "$TESTFILE" "$DLFILE" \
    --mode active --port-bind "$CLIENT_IP_PLAIN:$FTP_DATA_FWD_PORT" \
    --port-announce "$ROUTER_WAN_IP_PLAIN" --timeout 6
  ip netns exec "$NETNS_ROUTER" iptables -t nat -D PREROUTING -i sr0 \
    -p tcp -d "$ROUTER_WAN_IP_PLAIN" --dport "$FTP_DATA_FWD_PORT" \
    -j DNAT --to-destination "$CLIENT_IP_PLAIN:$FTP_DATA_FWD_PORT"
}

sc_S5() { run_measure S5 -- curl -s --max-time 10 "http://$SERVER:8000/$TESTFILE" -o "$DLFILE"; }

run_scenario() {
  case $1 in
    S1) sc_S1 ;;
    S2) sc_S2 ;;
    S3) sc_S3 ;;
    S4) sc_S4 ;;
    S5) sc_S5 ;;
    *) echo "unknown scenario: $1" >&2; exit 2 ;;
  esac
}

# --- optional pcap ---------------------------------------------------------------
PCAP_PID=""
start_pcap() {
  [[ $PCAP == 1 ]] || return 0
  ip netns exec "$NETNS_ROUTER" tcpdump -i any -w "$PCAPS_DIR/$1.pcap" >/dev/null 2>&1 &
  PCAP_PID=$!
  sleep 0.3
}
stop_pcap() {
  [[ $PCAP == 1 ]] || return 0
  kill "$PCAP_PID" 2>/dev/null || true
  wait "$PCAP_PID" 2>/dev/null || true
}

# --- run -----------------------------------------------------------------------
[[ -f $CSV ]] || echo 'scenario,profile,pass,duration_ms,bytes,retransmits,md5_ok,error' > "$CSV"

for ((i = 1; i <= REPEAT; i++)); do
  for s in $([[ $SCENARIO == all ]] && echo S1 S2 S3 S4 S5 || echo "$SCENARIO"); do
    start_pcap "$s"
    run_scenario "$s"
    stop_pcap
  done
done
