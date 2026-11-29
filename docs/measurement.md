# Measurement driver (step 9)

`bin/measure.py` runs the scenario x condition x size x repeat matrix and
writes one raw CSV row per run.

- Scenarios: `http_baseline`, `ftp_passive`, `ftp_active_off`,
  `ftp_active_helper`, `ftp_active_forward`, `ftp_passive_upload`.
- Conditions: C1 = 0 ms / 0% loss, C2 = 20 ms / 0% loss, C3 = 50 ms / 1%
  loss. All conditions keep the 20 mbit/s `tbf` ceiling.
- Sizes: 1 MB, 10 MB, 100 MB. Default repeat count is 3, giving 162 runs.

Each row records timestamp, scenario, condition, size, repeat index, pass
flag, setup time, transfer time, throughput, bytes, checksum result, last
error line, SYN count from the capture, and conntrack entry count.

Reproduce:

```bash
# Smoke test and aggregation test.
python3 bin/measure.py --conditions C1 --sizes 1M --repeats 1 \
  --output results/smoke.csv --mean results/smoke_mean.csv \
  --std results/smoke_std.csv --table docs/smoke_tables.md
bash tests/test_measure.sh

# Full matrix; 100 MB runs first.
python3 bin/measure.py --sizes 100M,10M,1M --repeats 3 --timeout 300 \
  --output results/measurements.csv --mean results/mean.csv \
  --std results/std.csv --table docs/results_tables.md
```

The full matrix was launched detached on 2026-11-29. Progress is in
`results/overnight.log`; the process ID is in `results/overnight.pid`.
`--resume` skips rows already present in the raw CSV, so an interrupted run
can continue without repeating completed work.

After the job finishes, rebuild tables from the raw rows:

```bash
python3 bin/measure.py --summary-only --output results/measurements.csv \
  --mean results/mean.csv --std results/std.csv \
  --table docs/results_tables.md
```

`results/mean.csv` and `results/std.csv` hold per-cell mean and sample
standard deviation. `docs/results_tables.md` is the human-readable table.
`docs/results_tables_preview.md` was built from the smoke and probe rows
before the full job completed.

Timing note: an early C1 probe removed the `tbf` ceiling and produced an
invalid 0.3 s 100 MB transfer. The driver now applies 20 mbit/s `tbf` for
every condition, including C1. Corrected 100 MB probes took 44.2 s at C1
and 47.1 s at C3.
