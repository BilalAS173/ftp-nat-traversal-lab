#!/usr/bin/env bash
# Check summary-only aggregation: mean, sample stdev, and Markdown table.
set -u
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "ok - $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL - $1"; }
D=/tmp/opencode/measure_test
mkdir -p "$D"
cat > "$D/rows.csv" <<'EOF'
timestamp,scenario,condition,size,run,pass,setup_s,transfer_s,throughput_mbps,bytes,md5_ok,error,tcp_syns,conntrack_entries
2026-11-29T00:00:00+00:00,ftp_passive,C1,1M,1,yes,1.0,1.000,1.000,1048576,yes,,4,2
2026-11-29T00:00:01+00:00,ftp_passive,C1,1M,2,yes,1.0,2.000,2.000,1048576,yes,,4,2
EOF
python3 bin/measure.py --summary-only --output "$D/rows.csv" \
  --mean "$D/mean.csv" --std "$D/std.csv" --table "$D/table.md" >/dev/null 2>&1 \
  && ok "summary-only runs" || bad "summary-only runs"
grep -q 'ftp_passive,C1,1M,2,1.500,1.500,1.000' "$D/mean.csv" \
  && ok "mean row" || bad "mean row"
grep -q 'ftp_passive,C1,1M,2,0.707,0.707,1.000' "$D/std.csv" \
  && ok "sample stdev row" || bad "sample stdev row"
grep -q '| ftp_passive | C1 | 1M | 2 |' "$D/table.md" \
  && ok "markdown table row" || bad "markdown table row"
python3 - <<'PY' && ok "last_error handles None streams" || bad "last_error handles None streams"
import importlib.util
import subprocess
from pathlib import Path
path = Path("bin/measure.py").resolve()
spec = importlib.util.spec_from_file_location("measure_mod", path)
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)
exc = subprocess.TimeoutExpired(["cmd"], 1, output=None, stderr=None)
assert module.last_error(exc) == ""
PY
echo "----"; echo "pass=$PASS fail=$FAIL"; [[ $FAIL -eq 0 ]]
