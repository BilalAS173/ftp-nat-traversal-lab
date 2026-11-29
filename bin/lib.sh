#!/usr/bin/env bash
# lib.sh — shared helpers for the FTP NAT traversal lab.
# Source from other bin/ scripts:  source "${BASH_SOURCE[0]%/*}/lib.sh"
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
LAB_ROOT="$(cd "${BASH_SOURCE[0]%/*}/.." && pwd)"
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

# ---- FTP server backend -------------------------------------------------------
# FTP_BACKEND=auto|python|vsftpd. vsftpd is optional; the stdlib server is the
# rootless fallback. Prints the selected backend name.
select_ftp_backend() {
  local mode=${FTP_BACKEND:-auto}
  case $mode in
    python)
      echo python
      ;;
    vsftpd)
      if command -v vsftpd >/dev/null 2>&1 && [[ -f "$LAB_ROOT/vsftpd.conf" ]]; then
        echo vsftpd
      else
        echo "ERROR: FTP_BACKEND=vsftpd needs vsftpd and vsftpd.conf" >&2
        return 1
      fi
      ;;
    auto)
      if command -v vsftpd >/dev/null 2>&1 && [[ -f "$LAB_ROOT/vsftpd.conf" ]]; then
        echo vsftpd
      else
        echo python
      fi
      ;;
    *)
      echo "ERROR: FTP_BACKEND must be auto, python, or vsftpd" >&2
      return 1
      ;;
  esac
}

ensure_dirs() {
  mkdir -p "$RESULTS_DIR" "$PCAPS_DIR" "$FTP_ROOT"
}

# read_nstat [netns] metric — print the current value of an nstat counter.
# `nstat -z` prints a "#kernel" comment line first, so skip line 1 (not 2).
read_nstat() {
  local ns=${1:-} metric=${2:-}
  [[ -n $metric ]] || { metric=$ns; ns=; }
  if [[ -n $ns ]]; then
    ip netns exec "$ns" nstat -z "$metric" | awk 'NR>1{print $2}'
  else
    nstat -z "$metric" | awk 'NR>1{print $2}'
  fi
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
