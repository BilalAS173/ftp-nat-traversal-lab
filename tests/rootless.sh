#!/usr/bin/env bash
# Rootless test wrapper: run a lab test without real root.
# Usage: tests/rootless.sh <cmd...>
# Under real root it just runs the command; otherwise it re-execs inside a
# user+mount+net namespace where we hold CAP_NET_ADMIN, with a private /run
# so `ip netns add` can create /run/netns.
set -euo pipefail
if [[ $(id -u) -eq 0 ]]; then
  exec "$@"
fi
exec unshare -Urmn bash -c 'mount -t tmpfs tmpfs /run && exec "$0" "$@"' "$@"
