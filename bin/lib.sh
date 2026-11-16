#!/usr/bin/env bash
# lib.sh — shared helpers for the FTP NAT traversal lab.
# Source from other bin/ scripts:  source "$(dirname "$0")/lib.sh"
# shellcheck shell=bash

set -euo pipefail

# ---- Constants (see docs/specs/2026-11-16-ftp-nat-lab-design.md) ------------
NETNS_CLIENT=client
NETNS_ROUTER=router
NETNS_SERVER=server

CLIENT_IP=10.0.1.2/24
ROUTER_LAN_IP=10.0.1.1/24
ROUTER_WAN_IP=10.0.2.1/24
SERVER_IP=10.0.2.2/24

CLIENT_IP_PLAIN=10.0.1.2
ROUTER_LAN_IP_PLAIN=10.0.1.1
ROUTER_WAN_IP_PLAIN=10.0.2.1
SERVER_IP_PLAIN=10.0.2.2

RESULTS_DIR=results
PCAPS_DIR=pcaps
TEST_FILE_SIZE=1M
LAB_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
FTP_ROOT="$LAB_ROOT/ftproot"   # Ruling: /srv/ftp not writable rootless; repo-local instead

FTP_DATA_FWD_PORT=2020        # S4 port-forward: ROUTER_WAN:2020 -> CLIENT:2020

REQUIRED_BINS=(ip iptables tc python3 tcpdump nstat md5sum curl awk)

# ---- Privilege ----------------------------------------------------------------
# Not root? Re-exec inside a user+mount+net namespace where we are root.
# Falls back to a clear error if unshare is unavailable.
maybe_reexec_privileged() {
  [[ ${EUID:-$(id -u)} -eq 0 ]] && return 0
  if ! command -v unshare >/dev/null 2>&1; then
    echo "ERROR: need root (sudo) — user-namespace fallback unavailable." >&2
    exit 1
  fi
  exec unshare -Urmn bash -c 'mount -t tmpfs tmpfs /run && exec "$0" "$@"' "$0" "$@"
}

# ---- Guards ------------------------------------------------------------------
require_root() {
  if [[ ${EUID:-$(id -u)} -ne 0 ]]; then
    echo "ERROR: this lab needs root (netns/iptables/tc). Re-run with sudo." >&2
    exit 1
  fi
}

check_deps() {
  local missing=() b
  for b in "${REQUIRED_BINS[@]}"; do
    command -v "$b" >/dev/null 2>&1 || missing+=("$b")
  done
  if ((${#missing[@]})); then
    echo "ERROR: missing required binaries: ${missing[*]}" >&2
    echo "Install them with your distro's package manager, then re-run." >&2
    exit 1
  fi
}

ensure_dirs() {
  mkdir -p "$RESULTS_DIR" "$PCAPS_DIR" "$FTP_ROOT"
}

# ---- Topology lifecycle ------------------------------------------------------
# pre_clean: idempotent — safe to run when nothing exists yet.
pre_clean() {
  local ns
  # Kill daemons we may have started inside namespaces (must run before ns delete).
  for ns in "$NETNS_SERVER" "$NETNS_ROUTER" "$NETNS_CLIENT"; do
    if ip netns list | awk '{print $1}' | grep -qx "$ns"; then
      ip netns pids "$ns" 2>/dev/null | xargs -r kill 2>/dev/null || true
      ip netns del "$ns" 2>/dev/null || true
    fi
  done
  # Stray qdiscs on host are not created by this lab; nothing else to clean.
  return 0
}

# cleanup: trap alias so every script can do:  trap cleanup EXIT
cleanup() { pre_clean; }
