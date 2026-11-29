# FTP NAT Traversal Lab Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Bash-driven netns lab reproducing active-FTP failure through NAT and comparing conntrack-helper / passive / port-forward fixes against an HTTP baseline, with optional netem/tbf impairments and CSV metrics.

**Architecture:** Shared `lib.sh` builds a 3-namespace topology (client ↔ router(NAT) ↔ server) with trap-based teardown. `run.sh` drives scenarios S1–S5 as functions, each measuring one file transfer. Results append to CSV; optional tcpdump on router.

**Tech Stack:** Bash, iproute2 (netns/veth), iptables (MASQUERADE/CT/DNAT), tc (netem/tbf), vsftpd, lftp, python3 http.server, tcpdump, nstat, md5sum.

**Spec:** `docs/specs/2026-11-16-ftp-nat-lab-design.md`

## Global Constraints

- Root/sudo required; scripts must detect and fail with clear message.
- Portable: no package auto-install; `check_deps` lists all missing binaries at once.
- `set -euo pipefail` in every script; cleanup trap guarantees teardown.
- Addresses fixed: client 10.0.1.2/24, router 10.0.1.1/24 + 10.0.2.1/24, server 10.0.2.2/24.
- Test file: 1 MiB random, verified by md5sum.
- Scenario exit codes captured, never fatal (S1 must fail gracefully).
- Results CSV header: `scenario,profile,pass,duration_s,bytes,retransmits,md5_ok` in `results/`.
- vsftpd passive port range 60000-60100; HTTP port 8000; FTP port-forward variant uses host port 2020→20.

## Review Focus

- Stale state: leftover netns/processes from a crashed run must not block next setup — `teardown.sh` (and setup's pre-clean) must be idempotent; verify by running setup twice in a row (Task 2).
- S1 failure mode must be timeout/425-421, not an immediate client-side syntax error — verify error text captured in results (Task 6).
- Modern-kernel helper semantics: auto helper assignment is deprecated; S3 must set `CT --helper ftp` explicitly or S3 fails silently — verify helper match counter `iptables -t raw -L -v` > 0 (Task 6).
- Impairment stacking: netem+tbf must not replace each other — verify with `tc qdisc show` showing both handles (Task 4).
- Non-root or missing-binary invocation must print one combined error, not a stack of individual failures — verify by running with PATH stripped (Task 1).

---

### Task 1: `bin/lib.sh` — dependency check, constants, topology helpers

**Files:**
- Create: `bin/lib.sh`

**Interfaces:**
- Produces (sourced by all other scripts): `check_deps`, `require_root`, `ensure_dirs`, constants (`NETNS_CLIENT=client NETNS_ROUTER=router NETNS_SERVER=server`, IPs above, `RESULTS_DIR=results PCAPS_DIR=pcaps TEST_FILE_SIZE=1M`), `pre_clean` (idempotent teardown: delete netns if exists, kill vsftpd/http.server in ns), `cleanup` (trap alias of pre_clean).
- `check_deps`: binaries `ip iptables tc vsftpd lftp python3 tcpdump nstat md5sum curl awk`; accumulates missing list, prints one error, exits 1.

- [ ] **Step 1: Implement** `bin/lib.sh` per signatures above. Idempotency: every delete guarded by existence check.
- [ ] **Step 2: Verify dep check** — run with stripped PATH (`env PATH=/usr/bin check_deps`-style harness or temporarily rename a binary expectation): one combined error listing missing binaries, exit 1. Run as normal user with all present: silent pass (root check separate).
- [ ] **Step 3: Commit** `feat: add lib.sh with dep check and topology helpers`

### Task 2: `bin/setup.sh` / `bin/teardown.sh` — topology comes up

**Files:**
- Create: `bin/setup.sh`, `bin/teardown.sh`

**Interfaces:**
- Consumes: all lib.sh helpers.
- Produces: live topology — netns created, veth pairs `c0↔cr0` (client/router), `sr0↔s0` (server/router), IPs up, router `ip_forward=1` + MASQUERADE, loopback up in all ns.
- `bin/teardown.sh`: sourced-style call to `pre_clean` + explicit message.

- [ ] **Step 1: Implement** both scripts (`set -euo pipefail`, source lib, `require_root`, `check_deps`, `pre_clean` first for idempotency).
- [ ] **Step 2: Verify** — `sudo bin/setup.sh` twice in a row (second run must succeed). Then: `sudo ip netns exec client ping -c1 10.0.2.2` succeeds (proves forwarding+NAT path). `bin/teardown.sh` then `ip netns list` shows no lab ns.
- [ ] **Step 3: Commit** `feat: setup/teardown for 3-ns NAT topology`

### Task 3: Services — vsftpd + HTTP server in `server` ns

**Files:**
- Modify: `bin/setup.sh` (append service start)
- Create: `bin/vsftpd.conf` (template: `listen=YES`, `listen_address=10.0.2.2`, passive range 60000-60100, `pasv_address=10.0.2.2`, anonymous FTP root `/srv/ftp`, `port_enable=YES`, `pasv_enable=YES`)

**Interfaces:**
- Produces: vsftpd running in server ns (anonymous up/download from `/srv/ftp`), `python3 -m http.server 8000` daemonized in server ns. Setup prints service status line.

- [ ] **Step 1: Implement** — start vsftpd via `ip netns exec server vsftpd /etc/vsftpd.conf`-style invocation using the repo conf; place test file in FTP root; start http.server with `nohup`/`&` inside ns serving the same file directory.
- [ ] **Step 2: Verify** — after setup: `ip netns exec client curl -s ftp://10.0.2.2/<file> -o /tmp/t1` (passive default) succeeds; `ip netns exec client curl -s http://10.0.2.2:8000/<file> -o /tmp/t2` succeeds; md5 matches.
- [ ] **Step 3: Commit** `feat: ftp+http services in server namespace`

### Task 4: `bin/impair.sh` — netem + tbf stacking

**Files:**
- Create: `bin/impair.sh`

**Interfaces:**
- Produces: `apply_impair <iface...> <delay_ms> <loss_pct> <rate>` — per iface: `netem delay/loss` root qdisc, `tbf rate` as parent child (netem attached under tbf handle) so both stack; `clear_impair <iface...>` replaces with default qdisc. CLI: `impair.sh clear|<delay_ms> <loss_pct> <rate>`.
- Consumed by `run.sh` via `apply_impair cr0 sr0 ...` (router interfaces only).

- [ ] **Step 1: Implement** with `tc qdisc replace dev IF root handle 1: tbf rate R latency 50ms burst 32kbit` then `tc qdisc add dev IF parent 1: handle 30: netem delay D loss L`.
- [ ] **Step 2: Verify** — apply `50 2 10mbit`; `tc qdisc show` on both router ifaces shows tbf AND netem; clear shows none.
- [ ] **Step 3: Commit** `feat: tc impairment helper (netem+tbf stacking)`

### Task 5: `bin/run.sh` — driver, measurement, S5+S2

**Files:**
- Create: `bin/run.sh`

**Interfaces:**
- Produces: `run_measure <name> -- <cmd...>` — wraps a transfer command: duration (date +%s%N diff), exit code captured (`set +e` locally), client `nstat` retransmit diff, md5 verify, appends CSV row, prints one-line summary. CLI: `run.sh --scenario S1..S5|all [--delay 0] [--loss 0] [--rate 0=off] [--pcap] [--repeat N]`; default creates topology if absent.
- Scenario functions: `sc_S2` = `lftp -e 'set ftp:passive-mode on; get <file>; bye' 10.0.2.2`; `sc_S5` = curl HTTP GET.
- S2/S5 must PASS with impairment off.

- [ ] **Step 1: Implement** driver + S2 + S5 (S1/S3/S4 stubs returning 77 for now).
- [ ] **Step 2: Verify** — `sudo bin/run.sh --scenario all` (stubs pass silently): CSV exists with header + S2,S5 rows, `pass=y`, md5_ok=y, duration>0.
- [ ] **Step 3: Verify impairment run** — `--scenario S2 --delay 50 --loss 2 --rate 10mbit`: pass=y, duration increases.
- [ ] **Step 4: Commit** `feat: run driver with S2/S5 + CSV metrics`

### Task 6: Scenarios S1, S3, S4

**Files:**
- Modify: `bin/run.sh` (replace stubs)

**Interfaces:**
- `sc_S1`: active transfer `lftp -e 'set ftp:passive-mode off; get <file>; bye'` — expected FAIL; wrapper records pass=n without aborting.
- `sc_S3`: before transfer, router: `modprobe nf_conntrack_ftp` + `iptables -t raw -A PREROUTING -p tcp --dport 21 -d 10.0.2.2 -j CT --helper ftp`; cleanup rule after scenario. Same active client cmd as S1.
- `sc_S4`: client-side port-forward variant. Router rule: `iptables -t nat -A PREROUTING -i sr0 -p tcp -d 10.0.2.1 --dport 2020 -j DNAT --to-destination 10.0.1.2:2020` (plus conntrack state from the control connection makes the return path work). Client commands: `set ftp:passive-mode off; set ftp:port-ip 10.0.2.1; set ftp:port-range 2020-2020` so the client announces the router's server-side IP:port as its data endpoint. Remove rule after scenario. Comment explains the reasoning in code.
- `--pcap` flag: `tcpdump -i any -w pcaps/<scenario>.pcap` started before transfer, stopped after.

- [ ] **Step 1: Implement** three scenario functions.
- [ ] **Step 2: Verify full matrix** — `sudo bin/run.sh --scenario all`: S1 pass=n (error text contains timeout/425), S2–S5 pass=y, all md5_ok=y. Helper check: during S3, `iptables -t raw -L PREROUTING -v` helper matches >0.
- [ ] **Step 3: Verify pcap** — `--scenario S1 --pcap`: `tshark -r pcaps/S1.pcap` opens; contains PORT command.
- [ ] **Step 4: Commit** `feat: S1/S3/S4 scenarios (active fail, conntrack helper, port forward)`

### Task 7: README + report skeleton

**Files:**
- Modify: `README.md` (usage, deps table, scenario table, example commands)
- Create: `docs/report.md` (methodology, topology diagram, how-to-reproduce, results section filled from actual `results/` CSV + pcap observations, conclusions)

- [ ] **Step 1: Expand README** (deps list incl. `iptables` nft-backend note, quickstart 3 commands, scenario/impairment tables).
- [ ] **Step 2: Run full matrix + one impairment profile, copy real numbers into report**; analyze S1 pcap (PORT with private IP, failed SYN) for report's packet-level section.
- [ ] **Step 3: Commit** `docs: README usage + report with measured results`
