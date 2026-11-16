# FTP NAT Traversal Lab — Design Spec

Date: 2026-11-16
Status: Approved

## Goal

A reproducible Linux network-namespace lab that demonstrates why active FTP
fails through NAT, and compares three fixes (conntrack FTP helper, passive
mode, static port forwarding) against an HTTP baseline, optionally under
`tc netem/tbf` impairments. Deliverables: working Bash lab + written report.

## Constraints

- Portable to any generic Linux (Arch/Debian/Fedora); scripts check
  dependencies and fail with a clear message. No package auto-install.
- Bash only; `sudo`/root required (netns, iptables, tc).
- All state namespaced and torn down on exit (trap-based cleanup).

## Topology

```
+--------+        veth        +---------+         veth        +---------+
| client |====================| router  |=====================| server  |
| (ns)   | 10.0.1.2   10.0.1.1| (ns)    | 10.0.2.1    10.0.2.2| (ns)    |
+--------+                    +---------+                     +---------+
                          ip_forward=1
                          MASQUERADE on 10.0.2.0/24
```

- Namespaces: `client`, `router`, `server` (created via `ip netns`).
- veth pairs: `c0`↔`cr0` (client side), `sr0`↔`s0` (server side).
- Router NAT: `iptables -t nat -A POSTROUTING -s 10.0.1.0/24 -o sr0 -j MASQUERADE`.
- Services in `server` ns: vsftpd (FTP 21/20 + passive range), python3 http.server (HTTP 8000).
- Client tool: `lftp` (supports both active PORT and passive PASV modes).

## Scenarios

| ID | Name | Setup variant | Expected result |
|----|------|---------------|-----------------|
| S1 | Active FTP through NAT | none | FAIL — client sends PORT with private IP; server's data connection to 10.0.1.2 unroutable/timeout |
| S2 | Passive FTP through NAT | none | PASS |
| S3 | Active FTP + conntrack helper | `iptables -t raw -A PREROUTING -p tcp --dport 21 -j CT --helper ftp` on router; module `nf_conntrack_ftp` | PASS |
| S4 | Active FTP + port forward | DNAT tcp dport 2020 → 10.0.1.2:20 on router | PASS |
| S5 | HTTP GET baseline | none | PASS |

Each scenario runs a real file transfer (generated random file, default 1 MiB)
and verifies integrity by md5 checksum.

## Impairments

Applied by `bin/impair.sh` on the router's facing interfaces using `tc`:

- `netem`: delay (e.g. 50ms), loss (e.g. 2%)
- `tbf`: rate limit (e.g. 10mbit)

Parameterized on `run.sh` command line; `--impair off` is default. Applied to
both router interfaces so impairments hit both directions.

## Metrics (per run)

Collected into `results/<scenario>_<profile>.csv` and echoed:

- scenario id, impairment profile
- transfer exit code, PASS/FAIL
- transfer duration (s), bytes transferred
- md5 checksum match (y/n)
- TCP retransmits on client (via `nstat` diff)
- optional pcap: `tcpdump` on router saved to `pcaps/` (flag `--pcap`)

## File tree

```
bin/lib.sh      # common helpers: ns/veth setup, cleanup trap, dep check, run-and-measure
bin/setup.sh    # build topology + services
bin/teardown.sh # destroy namespaces, kill services
bin/run.sh      # driver: --scenario S1..S5|all --delay --loss --rate --pcap --repeat
bin/impair.sh   # apply/clear tc netem+tbf
results/        # CSV output
pcaps/          # packet captures
docs/report.md  # written report: methodology, results, pcap analysis, conclusions
docs/specs/     # this spec
```

## Error handling

- `set -euo pipefail` everywhere; cleanup trap guarantees teardown.
- Dep check lists every missing binary at once.
- Scenario functions tolerate expected failure (S1) — exit code captured, not fatal.

## Testing

- `run.sh --scenario all --impair off` passes S2–S5 and fails S1 with timeout.
- Spot-check one impairment run (e.g. S2 with 2% loss) changes metrics.
- pcaps openable in Wireshark; S1 pcap shows PORT command and failed data SYN.
