#!/usr/bin/env bash
# teardown.sh — destroy lab namespaces and kill services. Idempotent.
source "$(dirname "$0")/lib.sh"
maybe_reexec_privileged "$0" "$@"
require_root
pre_clean
echo "topology: down"
