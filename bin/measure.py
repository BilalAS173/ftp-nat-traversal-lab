#!/usr/bin/env python3
"""Measurement driver for the FTP NAT traversal lab.

Runs a scenario x condition x size x repeat matrix, records raw CSV rows,
and builds mean/sample-standard-deviation tables from the raw rows.
"""
import argparse
import csv
import hashlib
import os
import shlex
import shutil
import signal
import statistics
import subprocess
import sys
import time
from datetime import datetime, timezone
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SCENARIOS = [
    "http_baseline",
    "ftp_passive",
    "ftp_active_off",
    "ftp_active_helper",
    "ftp_active_forward",
    "ftp_passive_upload",
]
CONDITIONS = {
    "C1": (0, 0, "20mbit"),
    "C2": (20, 0, "20mbit"),
    "C3": (50, 1, "20mbit"),
}
SIZES = {"1M": 1 << 20, "10M": 10 << 20, "100M": 100 << 20}
FIELDS = [
    "timestamp", "scenario", "condition", "size", "run", "pass",
    "setup_s", "transfer_s", "throughput_mbps", "bytes", "md5_ok",
    "error", "tcp_syns", "conntrack_entries",
]


def reexec_privileged():
    if os.geteuid() == 0:
        return
    script = shlex.quote(str(Path(__file__).resolve()))
    args = " ".join(shlex.quote(a) for a in sys.argv[1:])
    inner = f"mount -t tmpfs tmpfs /run 2>/dev/null; exec python3 {script} {args}"
    os.execvp("unshare", ["unshare", "-Urmn", "bash", "-c", inner])


def run(cmd, **kwargs):
    return subprocess.run(cmd, cwd=ROOT, text=True, capture_output=True, **kwargs)


def md5(path):
    h = hashlib.md5()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def ensure_files(sizes):
    root = ROOT / "ftproot"
    root.mkdir(exist_ok=True)
    for name in sizes:
        path = root / f"file_{name}.bin"
        if not path.exists():
            with open(path, "wb") as f:
                remaining = SIZES[name]
                while remaining:
                    n = min(remaining, 1 << 20)
                    f.write(os.urandom(n))
                    remaining -= n
    for name in sizes:
        local = Path(f"/tmp/measure_up_{name}.bin")
        if not local.exists():
            with open(local, "wb") as f:
                remaining = SIZES[name]
                while remaining:
                    n = min(remaining, 1 << 20)
                    f.write(os.urandom(n))
                    remaining -= n


def setup_topology(scenario):
    t0 = time.perf_counter()
    result = run(["bash", "bin/setup.sh"])
    if result.returncode:
        raise RuntimeError(result.stderr.strip() or "setup failed")
    for _ in range(30):
        probe = run(["ip", "netns", "exec", "client", "curl", "-fsS",
                     "--max-time", "1", "http://10.0.2.2:8000/"])
        if probe.returncode == 0:
            break
        time.sleep(0.2)
    if scenario == "ftp_active_helper":
        result = run(["bash", "bin/ftp_helper.sh", "on"])
    elif scenario == "ftp_active_forward":
        result = run(["ip", "netns", "exec", "router", "nft", "-f",
                      str(ROOT / "rules/active_dnat.nft")])
    if result.returncode:
        raise RuntimeError(result.stderr.strip() or "rule setup failed")
    return time.perf_counter() - t0


def apply_condition(condition):
    delay, loss, rate = CONDITIONS[condition]
    result = run(["bash", "bin/impair.sh", str(delay), str(loss), rate])
    if result.returncode:
        raise RuntimeError(result.stderr.strip() or "impair failed")


def start_capture(pcaps, tag):
    paths = [pcaps / f"{tag}_client.pcap", pcaps / f"{tag}_server.pcap"]
    procs = []
    for interface, path in zip(("cr0", "sr0"), paths):
        procs.append(subprocess.Popen(
            ["ip", "netns", "exec", "router", "tcpdump", "-U", "-i", interface,
             "-w", str(path)],
            cwd=ROOT, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL))
    return procs, paths


def stop_capture(procs, paths):
    for proc in procs:
        proc.send_signal(signal.SIGINT)
    for proc in procs:
        try:
            proc.wait(timeout=10)
        except subprocess.TimeoutExpired:
            proc.kill()
    if shutil.which("editcap"):
        for path in paths:
            run(["editcap", "-F", "pcapng", str(path),
                 str(path.with_suffix(".pcapng"))])


def pcap_syns(paths):
    total = 0
    if not shutil.which("tshark"):
        return -1
    for path in paths:
        result = run(["tshark", "-r", str(path),
                      "-Y", "tcp.flags.syn==1 && tcp.flags.ack==0",
                      "-T", "fields", "-e", "frame.number"])
        if result.returncode == 0:
            total += len([line for line in result.stdout.splitlines() if line])
    return total


def conntrack_entries():
    result = run(["ip", "netns", "exec", "router", "cat", "/proc/net/nf_conntrack"])
    return len([line for line in result.stdout.splitlines() if line.strip()])


def build_command(scenario, size, destination):
    if scenario == "http_baseline":
        return ["ip", "netns", "exec", "client", "curl", "-fsS",
                "--max-time", str(destination["timeout"]),
                f"http://10.0.2.2:8000/file_{size}.bin", "-o", destination["local"]]
    client = ["ip", "netns", "exec", "client", "python3", "bin/ftp_client.py",
              "10.0.2.2"]
    if scenario == "ftp_passive_upload":
        return client + ["put", destination["source"], f"up_{size}.bin",
                         "--mode", "passive", "--timeout", str(destination["timeout"])]
    client += [f"file_{size}.bin", destination["local"], "--timeout",
               str(destination["timeout"])]
    if scenario in ("ftp_passive", "ftp_passive_upload"):
        client += ["--mode", "passive"]
    else:
        client += ["--mode", "active"]
    if scenario in ("ftp_active_helper", "ftp_active_forward"):
        client += ["--port-bind", "10.0.1.2:2020",
                   "--port-announce", "10.0.2.1"]
    if scenario != "ftp_active_off":
        client += ["--checksum", destination["expected"]]
    return client


def last_error(result):
    stderr = getattr(result, "stderr", None) or ""
    stdout = getattr(result, "stdout", None) or getattr(result, "output", None) or ""
    lines = [line.strip() for line in (stderr + "\n" + stdout).splitlines()
             if line.strip()]
    return lines[-1][:200].replace(",", ";") if lines else ""


def run_one(scenario, condition, size, index, args, expected_by_size):
    unique = f"{scenario}_{condition}_{size}_{index}"
    pcaps = ROOT / args.pcaps
    pcaps.mkdir(parents=True, exist_ok=True)
    local = f"/tmp/measure_{unique}.bin"
    source = f"/tmp/measure_up_{size}.bin"
    timeout = min(args.timeout, 5) if scenario == "ftp_active_off" else args.timeout
    destination = {
        "local": local,
        "source": source,
        "expected": expected_by_size[size],
        "timeout": timeout,
    }
    setup_s = setup_topology(scenario)
    apply_condition(condition)
    procs, paths = start_capture(pcaps, unique)
    time.sleep(0.5)
    start = time.perf_counter()
    try:
        result = run(build_command(scenario, size, destination),
                     timeout=args.timeout + 20)
        rc = result.returncode
        error = "" if rc == 0 else last_error(result)
    except subprocess.TimeoutExpired as exc:
        rc = 124
        error = last_error(exc)
        result = subprocess.CompletedProcess([], rc, "", error)
    transfer_s = time.perf_counter() - start
    stop_capture(procs, paths)

    md5_ok = "no"
    if rc == 0:
        if scenario == "http_baseline" or scenario != "ftp_passive_upload":
            md5_ok = "yes" if md5(local) == expected_by_size[size] else "no"
        else:
            uploaded = ROOT / "ftproot" / f"up_{size}.bin"
            md5_ok = "yes" if uploaded.exists() and md5(uploaded) == md5(source) else "no"
    passed = rc == 0 and md5_ok == "yes"
    bytes_count = SIZES[size]
    throughput = (bytes_count / (1024 * 1024)) / transfer_s if transfer_s else 0.0
    row = {
        "timestamp": datetime.now(timezone.utc).isoformat(timespec="seconds"),
        "scenario": scenario,
        "condition": condition,
        "size": size,
        "run": index,
        "pass": "yes" if passed else "no",
        "setup_s": f"{setup_s:.3f}",
        "transfer_s": f"{transfer_s:.3f}",
        "throughput_mbps": f"{throughput:.3f}",
        "bytes": bytes_count,
        "md5_ok": md5_ok,
        "error": error,
        "tcp_syns": pcap_syns(paths),
        "conntrack_entries": conntrack_entries(),
    }
    run(["bash", "bin/teardown.sh"])
    Path(local).unlink(missing_ok=True)
    return row


def existing_keys(path):
    if not path.exists():
        return set()
    with open(path, newline="") as f:
        return {(r["scenario"], r["condition"], r["size"], r["run"])
                for r in csv.DictReader(f)}


def write_summary(csv_path, args):
    rows = list(csv.DictReader(open(csv_path, newline="")))
    groups = {}
    for row in rows:
        key = (row["scenario"], row["condition"], row["size"])
        groups.setdefault(key, []).append(row)
    mean_path = ROOT / args.mean
    std_path = ROOT / args.std
    table_path = ROOT / args.table
    for path in (mean_path, std_path):
        path.parent.mkdir(parents=True, exist_ok=True)
    with open(mean_path, "w", newline="") as fm, open(std_path, "w", newline="") as fs:
        wm = csv.writer(fm)
        ws = csv.writer(fs)
        header = ["scenario", "condition", "size", "n", "mean_transfer_s",
                  "mean_throughput_mbps", "pass_rate"]
        wm.writerow(header)
        ws.writerow(["scenario", "condition", "size", "n", "std_transfer_s",
                     "std_throughput_mbps", "pass_rate"])
        table = ["# Measurement summary", "",
                 "Values are mean and sample standard deviation over the listed runs.",
                 "", "| Scenario | Condition | Size | n | Mean transfer (s) | SD transfer (s) | Mean MB/s | Pass rate |",
                 "|---|---|---|---:|---:|---:|---:|---:|"]
        for key in sorted(groups):
            group = groups[key]
            transfers = [float(r["transfer_s"]) for r in group]
            rates = [float(r["throughput_mbps"]) for r in group]
            passes = sum(r["pass"] == "yes" for r in group)
            rate = passes / len(group)
            mt = statistics.mean(transfers)
            mr = statistics.mean(rates)
            st = statistics.stdev(transfers) if len(transfers) > 1 else 0.0
            sr = statistics.stdev(rates) if len(rates) > 1 else 0.0
            wm.writerow([*key, len(group), f"{mt:.3f}", f"{mr:.3f}", f"{rate:.3f}"])
            ws.writerow([*key, len(group), f"{st:.3f}", f"{sr:.3f}", f"{rate:.3f}"])
            table.append(f"| {key[0]} | {key[1]} | {key[2]} | {len(group)} | "
                         f"{mt:.3f} | {st:.3f} | {mr:.3f} | {rate:.3f} |")
        table_path.parent.mkdir(parents=True, exist_ok=True)
        table_path.write_text("\n".join(table) + "\n")
    return len(rows), len(groups)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--scenarios", default=",".join(SCENARIOS))
    parser.add_argument("--conditions", default=",".join(CONDITIONS))
    parser.add_argument("--sizes", default=",".join(SIZES))
    parser.add_argument("--repeats", type=int, default=3)
    parser.add_argument("--timeout", type=int, default=180)
    parser.add_argument("--output", default="results/measurements.csv")
    parser.add_argument("--mean", default="results/mean.csv")
    parser.add_argument("--std", default="results/std.csv")
    parser.add_argument("--table", default="docs/results_tables.md")
    parser.add_argument("--pcaps", default="pcaps/measure")
    parser.add_argument("--resume", action="store_true")
    parser.add_argument("--summary-only", action="store_true")
    args = parser.parse_args()
    reexec_privileged()

    out = ROOT / args.output
    out.parent.mkdir(parents=True, exist_ok=True)
    if args.summary_only:
        rows, groups = write_summary(out, args)
        print(f"summarized {rows} rows into {groups} cells")
        return

    scenarios = [s for s in args.scenarios.split(",") if s]
    conditions = [c for c in args.conditions.split(",") if c]
    sizes = [s for s in args.sizes.split(",") if s]
    ensure_files(sizes)
    expected_by_size = {s: md5(ROOT / "ftproot" / f"file_{s}.bin") for s in sizes}
    done = existing_keys(out) if args.resume else set()
    new_file = not out.exists() or not args.resume
    with open(out, "a", newline="") as f:
        writer = csv.DictWriter(f, fieldnames=FIELDS)
        if new_file:
            writer.writeheader()
        count = 0
        for size in sizes:
            for condition in conditions:
                for scenario in scenarios:
                    for index in range(1, args.repeats + 1):
                        key = (scenario, condition, size, index)
                        if key in done:
                            continue
                        row = run_one(scenario, condition, size, index, args,
                                      expected_by_size)
                        writer.writerow(row)
                        f.flush()
                        count += 1
                        print(f"[{count}] {scenario} {condition} {size} "
                              f"run={index} pass={row['pass']} "
                              f"transfer={row['transfer_s']}s", flush=True)
    rows, groups = write_summary(out, args)
    print(f"wrote {count} new rows; {rows} rows total; {groups} cells")


if __name__ == "__main__":
    main()
