# FTP NAT Traversal Lab

A Linux network-namespace lab that shows why active-mode FTP fails through NAT, and compares FTP with an HTTP baseline under added delay, packet loss, and bandwidth limits.

Course project for CS3001 Computer Networks, Fall 2026, FAST School of Computing, National University of Computer and Emerging Sciences, Karachi.

**Team:** Muhammad Umer Farooq (24K-0514), Bilal Ahmed Shariff (24K-0701), Mubashir Ahmed (23K-0881)

## Overview

The project builds a routed Linux network in namespaces and runs FTP and HTTP transfers across it. It covers:

- Routing and NAT through two routers (F1, F2)
- Delay, loss, and a 20 Mbit/s bandwidth cap with `tc netem` and `tc tbf` (F3)
- A custom Python FTP client supporting active and passive modes (F4)
- A Python FTP server (F5)
- An HTTP/1.1 baseline serving the same files (F6)
- Conntrack FTP helper on/off tests and a static DNAT workaround (F7)
- A server behind NAT, using DNAT for the control port and passive range (F8)
- An automated matrix of 162 runs with statistical summaries (F9)

The full method, results, and limitations are in the technical report under `docs/`. Annotated Wireshark screenshots are also in `docs/`. Measurement results are summarised in `TODO.md`.

## Repository layout

```
.
├── setup/              topology and NAT setup scripts
├── bin/                measurement and server scripts (measure.py, ftpserver.py)
├── ftp_client.py       raw-socket FTP client (active and passive)
├── http_client.py      HTTP baseline client with SHA-256 verification
├── vsftpd.conf         vsftpd settings used for passive-mode bring-up
├── checksums.txt       SHA-256 of the test files used for the HTTP run
├── ftproot/            files served by the Python FTP server
├── pcaps/              packet traces for DNAT and helper tests
├── results/            raw results.csv and statistical summaries
├── rules/              nftables rules (including R1 NAT for the swapped topology)
├── tests/              test scripts
├── docs/               technical report, annotated Wireshark screenshots
├── Project_Proposal_v2.pdf
├── TODO.md             measurement summary
├── LICENSE
└── README.md
```

## Requirements

- Ubuntu 24.04 (or similar) with root access
- A kernel with netfilter, conntrack, and traffic control modules: `nf_conntrack_ftp`, `sch_netem`, `sch_tbf`
- Packages: `iproute2 nftables conntrack traceroute tcpdump tshark python3 vsftpd kmod`
- Python 3 (standard library only)

```
sudo apt update
sudo apt install -y iproute2 nftables conntrack traceroute tcpdump tshark python3 vsftpd kmod linux-modules-extra-$(uname -r)
sudo modprobe nf_conntrack_ftp sch_netem sch_tbf
```

If `modprobe` reports a missing module, install `linux-modules-extra-$(uname -r)` for the running kernel and try again.

## Network topology

There are two topologies in this repository. Check which one a script uses before running it.

**Primary routed topology (four namespaces).** Used for routing, NAT, impairment, and DNAT demonstrations. Created by `setup/setup.sh`.

| Node | Interface | Address | Subnet |
|---|---|---|---|
| client | veth-c | 192.168.1.10/24 | A (client LAN) |
| r1 | r1-a / r1-b | 192.168.1.1/24 / 10.0.12.1/30 | A / B (NAT egress) |
| r2 | r2-b / r2-c | 10.0.12.2/30 / 203.0.113.1/24 | B / C |
| server | veth-s | 203.0.113.10/24 | C (server LAN) |

The 203.0.113.0/24 range is a documentation network standing in for the public side.

**Measurement topology (three namespaces).** Used by `bin/measure.py` for the 162-run matrix, with 10.0.1.0/24 and 10.0.2.0/24 addressing. It was not migrated to the four-namespace layout.

Create the primary topology:

```
sudo bash setup/setup.sh
```

Run this again after every reboot, since namespaces do not persist. Verify routing:

```
sudo ip netns exec client ping -c 3 203.0.113.10
sudo ip netns exec client traceroute 203.0.113.10
```

## Running the FTP tests

### Server

Create the test user, a local Linux account:

```
sudo useradd -m ftptest
sudo passwd ftptest
```

Start the Python FTP server in the server namespace:

```
sudo ip netns exec server python3 bin/ftpserver.py --help
```

Run it with the options shown by `--help`. The verified tests served files from `ftproot/`.

The `vsftpd.conf` in this repository was used for the passive-mode bring-up with vsftpd. vsftpd reads `/etc/vsftpd.conf` and rejects a config file not owned by root:

```
sudo cp vsftpd.conf /etc/vsftpd.conf
sudo chown root:root /etc/vsftpd.conf
sudo mkdir -p /var/run/vsftpd/empty
sudo ip netns exec server vsftpd /etc/vsftpd.conf
```

### Client

Run from the client namespace against the server address:

```
sudo ip netns exec client python3 ftp_client.py 203.0.113.10 --user ftptest --password YOUR_PASSWORD ls
sudo ip netns exec client python3 ftp_client.py 203.0.113.10 --user ftptest --password YOUR_PASSWORD put f10 f10
sudo ip netns exec client python3 ftp_client.py 203.0.113.10 --user ftptest --password YOUR_PASSWORD get f10 downloaded_f10
sha256sum f10 downloaded_f10
```

Passive mode is the default. Add `--active` to use `PORT`. In the primary topology, active mode fails through NAT as expected.

## HTTP baseline

Create the test files. They are generated per device and are not committed:

```
mkdir -p ~/ftp-test && cd ~/ftp-test
head -c 1M /dev/urandom > f1
head -c 10M /dev/urandom > f10
head -c 100M /dev/urandom > f100
sha256sum f1 f10 f100 > checksums.txt
```

Serve them from the server namespace on TCP port 8000:

```
sudo ip netns exec server python3 -m http.server 8000 --directory ~/ftp-test
```

Fetch and verify with the client:

```
python3 http_client.py
```

`http_client.py` fetches from `127.0.0.1:8000` and reads `checksums.txt` from the current directory. For transfers across the namespace topology, change `BASE_URL` to `http://203.0.113.10:8000/` and run it from the client namespace.

## Running the experiments

The full matrix is run by `bin/measure.py`:

```
sudo python3 bin/measure.py --help
```

Use the options shown by `--help` to select scenarios, conditions, sizes, and repetitions. Raw rows go to `results/results.csv`.

The matrix is six scenarios × three conditions × three file sizes × three repetitions, giving 162 rows and 54 scenario-condition-size combinations:

- **Scenarios:** HTTP baseline; FTP passive; active helper off; active helper on; active with forwarding; passive upload
- **Conditions:** C1 (0 ms, 0% loss); C2 (20 ms, 0% loss); C3 (50 ms, 1% loss); all with a 20 Mbit/s cap
- **File sizes:** 1 MB, 10 MB, 100 MB

The matrix has already been run and audited. Do not rerun it unless a new campaign is needed, since that would overwrite `results/`.

## Results summary

Full tables and the statistical audit are in the report (Section 4) and `TODO.md`.

- **Dataset:** 162 unique rows, no duplicates, 54 combinations with 3 runs each. Means and sample standard deviations were checked against the raw data.
- **Pass/fail:** 128 pass, 34 fail. The 27 `ftp_active_off` failures are the expected negative control, since the client advertises a private address. Seven non-control runs timed out at C3 with 100 MB files. These are kept in the dataset and counted as failures.
- **Impairments:** C1 100/100 pings succeeded. C2 100/100 with about 22.2 ms average RTT. C3 199/200 with about 51.5 ms average RTT and 0.5% observed loss.
- **Rate cap:** a 100 MB upload through the rate-limited link completed in 53.13 s, about 15.84 Mbit/s, below the 20 Mbit/s ceiling.

## Packet captures

| File | Shows |
|---|---|
| `pcaps/dnat_public.pcapng` | Public-side control and passive data connections to R1 |
| `pcaps/dnat_private.pcapng` | Private-side view after DNAT to 192.168.1.10 |
| `pcaps/real_helper_on_client.pcapng` / `_server.pcapng` | Helper-on PORT payload at two observation points |
| `pcaps/real_helper_off_client.pcapng` / `_server.pcapng` | Helper-off comparison |

Annotated screenshots are in `docs/`.

## Known limitations

- **Server software:** the proposal specified vsftpd. The reported results use the project's Python server.
- **Conntrack helper:** the on/off behaviour is shown, but the captures do not isolate automatic kernel `nf_nat_ftp` rewriting from the static DNAT workaround.
- **Captures:** dedicated pcapng files for every one of the 162 runs were not retained, so TCP SYN counts cannot be independently reproduced for every cell.
- **Throughput units:** the script field is named `throughput_mbps`, but the audited calculation is in MB/s or MiB/s.
- **Conntrack timeline:** only a post-transfer entry count was recorded, not a before/during/after timeline.
- **Topology:** the matrix used the three-namespace topology, not the primary four-namespace one.
- **Environment:** all results come from one machine. Absolute timings include namespace and emulation overhead.

## Team contributions

- **Muhammad Umer Farooq:** topology, routing, NAT gateway and conntrack inspection, `tc` impairments (F1, F2, F3).
- **Bilal Ahmed Shariff:** FTP client, server configuration, HTTP baseline (F4, F6, passive-mode bring-up).
- **Mubashir Ahmed:** helper toggle, DNAT forwarding, measurement automation and statistics (F7, F8, F9).

All members took part in testing, packet-capture analysis, the report, and the demo.

## AI-use disclosure

AI tools (Claude) were used to help plan the proposal and to organise and draft parts of the report and this README. The team carried out the implementation, configuration, test runs, packet capture, and result generation, and is responsible for verifying the content against the project files.

## License

MIT. See [LICENSE](LICENSE).
