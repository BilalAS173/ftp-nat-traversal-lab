#!/usr/bin/env bash
# Produce task 2 evidence: helper off/on captures and swapped-DNAT captures.
set -euo pipefail
source "${BASH_SOURCE[0]%/*}/lib.sh"
maybe_reexec_privileged "$@"
check_deps
ensure_dirs
mkdir -p "$PCAPS_DIR" "$RESULTS_DIR"
SUM=$(md5sum "$FTP_ROOT/putfile.bin" | awk '{print $1}')

stop_capture() {
  kill -INT "$1" "$2" 2>/dev/null || true
  wait "$1" "$2" 2>/dev/null || true
  if command -v editcap >/dev/null 2>&1; then
    for f in "$3" "$4"; do
      editcap -F pcapng "$f" "${f%.pcap}.pcapng" >/dev/null 2>&1 || true
    done
  fi
}

# Step 4: helper off, then helper on with the sandbox DNAT fallback.
bash "$LAB_ROOT/bin/setup.sh" >/dev/null 2>&1
ip netns exec router tcpdump -U -i cr0 -w "$PCAPS_DIR/helper_off_client.pcap" 2>/dev/null &
P1=$!
ip netns exec router tcpdump -U -i sr0 -w "$PCAPS_DIR/helper_off_server.pcap" 2>/dev/null &
P2=$!
sleep 1
ip netns exec client python3 "$LAB_ROOT/bin/ftp_client.py" 10.0.2.2 putfile.bin /tmp/cap_off --mode active --timeout 4 >/dev/null 2>&1 || true
ip netns exec router cat /proc/net/nf_conntrack > "$RESULTS_DIR/helper_off_conntrack.txt" 2>/dev/null || true
stop_capture "$P1" "$P2" "$PCAPS_DIR/helper_off_client.pcap" "$PCAPS_DIR/helper_off_server.pcap"

bash "$LAB_ROOT/bin/ftp_helper.sh" on >/dev/null
ip netns exec router tcpdump -U -i cr0 -w "$PCAPS_DIR/helper_on_client.pcap" 2>/dev/null &
P1=$!
ip netns exec router tcpdump -U -i sr0 -w "$PCAPS_DIR/helper_on_server.pcap" 2>/dev/null &
P2=$!
sleep 1
ip netns exec client python3 "$LAB_ROOT/bin/ftp_client.py" 10.0.2.2 putfile.bin /tmp/cap_on --mode active --timeout 6 --checksum "$SUM" \
  --port-bind 10.0.1.2:2020 --port-announce 10.0.2.1 >/dev/null 2>&1 || true
ip netns exec router cat /proc/net/nf_conntrack > "$RESULTS_DIR/helper_on_conntrack.txt" 2>/dev/null || true
stop_capture "$P1" "$P2" "$PCAPS_DIR/helper_on_client.pcap" "$PCAPS_DIR/helper_on_server.pcap"
bash "$LAB_ROOT/bin/ftp_helper.sh" off >/dev/null || true
bash "$LAB_ROOT/bin/teardown.sh" >/dev/null 2>&1 || true

# Step 7: swapped roles, full DNAT in R1.
bash "$LAB_ROOT/bin/setup_swapped.sh" >/dev/null 2>&1
bash "$LAB_ROOT/bin/port_forward.sh" on >/dev/null
ip netns exec r1 tcpdump -U -i r1-b -w "$PCAPS_DIR/dnat_public.pcap" 2>/dev/null &
P1=$!
ip netns exec r1 tcpdump -U -i r1-a -w "$PCAPS_DIR/dnat_private.pcap" 2>/dev/null &
P2=$!
sleep 1
ip netns exec client python3 "$LAB_ROOT/bin/ftp_client.py" 10.0.12.1 putfile.bin /tmp/cap_dnat --mode passive --timeout 8 --checksum "$SUM" >/dev/null 2>&1 || true
ip netns exec r1 cat /proc/net/nf_conntrack > "$RESULTS_DIR/dnat_conntrack.txt" 2>/dev/null || true
stop_capture "$P1" "$P2" "$PCAPS_DIR/dnat_public.pcap" "$PCAPS_DIR/dnat_private.pcap"
bash "$LAB_ROOT/bin/port_forward.sh" off >/dev/null || true
bash "$LAB_ROOT/bin/teardown_swapped.sh" >/dev/null 2>&1 || true
echo "task 2 evidence written to $PCAPS_DIR and $RESULTS_DIR"
