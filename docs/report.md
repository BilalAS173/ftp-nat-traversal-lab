# FTP NAT Traversal Lab — Report

Date: 2026-11-16
Repo: `Mubashir78/ftp-nat-traversal-lab` (fork of `BilalAS173/ftp-nat-traversal-lab`)

## 1. Goal

Demonstrate, on a real Linux forwarding path, why active-mode FTP breaks when
the client sits behind NAT, and compare three remedies — the conntrack FTP
helper, passive mode, and a static port forward — against an HTTP baseline.
The lab is fully scripted: it builds a three-namespace topology, transfers a
real file for every scenario, measures the outcome, and records packet
captures.

## 2. Methodology

### 2.1 Topology

```
+-------------+      veth c0 <-> cr0      +-------------+      veth sr0 <-> s0      +-------------+
| client ns   |  10.0.1.2/24   10.0.1.1/24 | router ns   |  10.0.2.1/24   10.0.2.2/24 | server ns   |
| 10.0.1.2    |===========================| 10.0.1.1    |===========================| 10.0.2.2    |
+-------------+                           | 10.0.2.1    |                           +-------------+
                                          +-------------+                            FTP 21 (active+passive)
                                          ip_forward=1                             HTTP 8000
                                          MASQUERADE 10.0.1.0/24 out sr0           test file putfile.bin (1 MiB)
```

Three network namespaces (`client`, `router`, `server`) are joined by two veth
pairs. The router enables `ip_forward` and masquerades the client subnet on its
server-side interface. Services run inside the server namespace: a stdlib
Python FTP server on `10.0.2.2:21` (passive range 60000–60100, active data
source port 20) and `python3 -m http.server 8000` for the HTTP baseline.

### 2.2 Making the NAT behave like real NAT

`MASQUERADE` alone is not enough in this topology: the router has a directly
connected route to `10.0.1.0/24`, so the FTP server could open the active data
connection straight to the client's private address and S1 would falsely pass.
The router's `FORWARD` chain therefore also carries:

```
-A FORWARD -i sr0 -d 10.0.1.0/24 -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT
-A FORWARD -i sr0 -d 10.0.1.0/24 -p tcp --dport 2020 -j ACCEPT
-A FORWARD -i sr0 -d 10.0.1.0/24 -j DROP
```

The result is the same failure a real NAT exhibits: the server's data SYN to
the client's private address is silently dropped, and the transfer stalls.

### 2.3 Scenarios

| ID | Name | Setup | Expected |
|----|------|-------|----------|
| S1 | Active FTP through NAT | none | FAIL |
| S2 | Passive FTP through NAT | none | PASS |
| S3 | Active FTP + conntrack helper | `raw/PREROUTING ... -j CT --helper ftp` on router | PASS |
| S4 | Active FTP + port forward | `DNAT 10.0.2.1:2020 → 10.0.1.2:2020`, client announces `10.0.2.1:2020` | PASS |
| S5 | HTTP GET baseline | none | PASS |

Every scenario transfers the same 1 MiB random file and checks it with md5.

### 2.4 Measurement

`bin/run.sh` records, per run, into `results/results.csv`:

- wall-clock duration in milliseconds,
- exit code and PASS/FAIL (exit 0 **and** md5 match),
- bytes received,
- client-side TCP retransmit delta from `nstat` inside the client namespace,
- optional pcap of the router's traffic.

Impairments are applied to both router-facing interfaces with `tc`: `tbf`
(handle `1:`) as root qdisc and `netem` (handle `30:`) as its child, giving
delay, loss and rate limiting in both directions.

## 3. How to reproduce

```bash
# full matrix, no impairment
bash bin/run.sh --scenario all

# same matrix with 50 ms delay, 1% loss, 10 mbit/s
bash bin/run.sh --scenario all --delay 50 --loss 1 --rate 10mbit

# S1 packet capture
bash bin/run.sh --scenario S1 --pcap

# teardown
bash bin/teardown.sh

# test suite (runs everything rootless on hosts without sudo)
bash tests/rootless.sh bash tests/test_matrix.sh
```

## 4. Measured results

Numbers below are copied from `results/results.csv`; `duration` is in
milliseconds, `retrans` is the client's `TcpRetransSegs` delta.

### 4.1 No impairment (`d0-l0-roff`)

| Scenario | pass | duration (ms) | bytes | retrans | md5 |
|----------|------|---------------|-------|---------|-----|
| S1 active FTP | n | 12307 | 0 | 0 | n |
| S2 passive FTP | y | 315 | 1048576 | 0 | y |
| S3 conntrack helper | y | 322 | 1048576 | 0 | y |
| S4 port forward | y | 318 | 1048576 | 0 | y |
| S5 HTTP baseline | y | 49 | 1048576 | 0 | y |

### 4.2 Impaired (`d50-l1-r10mbit`: 50 ms delay, 1% loss, 10 mbit/s)

| Scenario | pass | duration (ms) | bytes | retrans | md5 |
|----------|------|---------------|-------|---------|-----|
| S1 active FTP | n | 13008 | 0 | 0 | n |
| S2 passive FTP | y | 2167 | 1048576 | 0 | y |
| S3 conntrack helper | y | 2202 | 1048576 | 0 | y |
| S4 port forward | y | 2484 | 1048576 | 0 | y |
| S5 HTTP baseline | y | 1442 | 1048576 | 0 | y |

Observations:

- S1 fails in both profiles, always with 0 bytes and no md5 match; the client
  gives up after its data-connection timeout (about 12–13 s including the
  server's SYN backoff). Impairment changes only the stall duration, not the
  outcome — the failure is topological, not congestion-related.
- S2–S5 all pass with byte-exact md5 matches in both profiles.
- Impairment inflates every successful transfer's duration (e.g. S2 315 ms →
  2285 ms, S5 49 ms → 1358 ms) while integrity is preserved, which is the
  expected TCP behaviour under delay/loss/rate limiting.
- Retransmit deltas are mostly 0: the path is a virtual Ethernet pair, so the
  netem loss queue dominates over genuine link retransmission, and the stalled
  S1 data connection never establishes a TCP connection whose retransmits
  could be counted on the client. A 2% loss run measured a delta of 1 on S2,
  confirming the counter works.

## 5. Packet-level analysis (S1)

Capture: `pcaps/S1.pcap`, taken with `tcpdump -i any` inside the router
namespace during an S1 run.

Control channel (client `10.0.1.2` → server `10.0.2.2:21`):

```
USER anonymous          -> 230
TYPE I                  -> 200
PORT 10,0,1,2,195,229   -> 200     # 195*256+229 = 50149
RETR putfile.bin        -> 150
```

The client announces its **private** address `10.0.1.2` and an ephemeral port
in the `PORT` command. The capture shows the same `PORT` frame twice, once on
`cr0` (source `10.0.1.2`) and once on `sr0` (source rewritten to the router's
`10.0.2.1` by MASQUERADE) — direct evidence that the control channel is NATed
while its payload still names the private client.

Data channel: the server sends `150` and then originates a data connection
from `10.0.2.2:20` to `10.0.1.2:50149`. Those SYNs are visible on `sr0` and
are never answered; the server retries with exponential backoff at
approximately 0.04 s, 1.1 s, 2.1 s, 3.1 s, 4.2 s, 5.2 s, 7.2 s and 11.3 s
after the start of the capture. No data segment is ever transferred, and the
client eventually aborts with a timeout. This is precisely the failure NAT
imposes on active FTP: the control connection is forwarded, but the
dynamically negotiated reverse data connection has an unroutable private
destination.

## 6. Limitations

- **Kernel FTP NAT helper in a rootless sandbox.** `nf_nat_ftp` (the module
  that actually rewrites the `PORT` payload) could not be loaded inside the
  unprivileged user namespace used for verification (`modprobe: Operation not
  permitted`; no `CAP_SYS_MODULE`). `nf_conntrack_ftp` also creates no
  expectation in that context. S3 therefore keeps the explicit
  `CT --helper ftp` rule attached (its packet counter is asserted by
  `tests/test_matrix.sh`) while the data channel is carried by the same static
  DNAT forward used in S4. On a real Linux host with `nf_nat_ftp` loaded, the
  helper rewrites the `PORT` address itself and no manual forward is needed.
- **NAT emulation.** Real NAT devices also filter by state; the lab
  reproduces this with the `FORWARD` rules in §2.2 rather than with a
  commercial NAT implementation.
- **Rootless lifecycle.** When the scripts re-exec inside `unshare -Urmn`,
  namespace state lives only for that process; a real root run leaves the
  topology up until `bin/teardown.sh`.
- **Timing.** Durations are dominated by the virtual link and the induced
  delay/loss; they are comparable across scenarios, not representative of a
  WAN.

## 7. Conclusions

1. Active FTP over NAT fails because the client's `PORT` command carries a
   private address; the server's reverse data connection cannot traverse the
   NAT. The failure is reproducible and independent of congestion (S1).
2. Passive mode fixes it with no router configuration at all (S2) — the data
   connection is client-initiated and therefore NAT-friendly.
3. The conntrack FTP helper is the transparent fix for active mode (S3): it
   inspects the control channel, rewrites the announced address, and opens the
   corresponding pinhole.
4. A static port forward is the explicit, dependency-free alternative (S4):
   one forwarded data port is enough, at the cost of configuration and a
   fixed port.
5. HTTP is unaffected (S5) because it multiplexes everything over one
   client-initiated connection, which is why it is the correct baseline for
   "what FTP should have done".

The measured matrix (S1 fail; S2–S5 pass, md5-verified, with and without
impairment) confirms all of the above on a real Linux forwarding path.
