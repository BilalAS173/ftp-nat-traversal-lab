# TODO — FTP NAT traversal lab

Tasks from Mubashir, updated from the assignment table images on 2026-11-29. Mark done only with test evidence. Anime persona stays out of code and docs.

Workflow discipline: one feature per branch, push to upstream, then delete the local branch. Do not bundle unrelated features. `docs/workflow.md` is the binding rule. The full measurement job still depends on the checked-out `feature/ftp-nat-lab` tree, so branch cleanup waits until that job ends.

## Direction decision

Converge the two implementations. Use the upstream four-namespace topology and addressing as canonical: `client` 192.168.1.10, `r1`, `r2`, `server` 203.0.113.10. R2 has no route back to the client LAN, so NAT failure is real. Keep this branch's rootless bootstrap, cleanup, scenario driver, CSV metrics, tests, and report as the automation layer, adapted to four namespaces.

One canonical Python FTP client lives in `bin/ftp_client.py`; `bin/ftpclient.py` is a compatibility wrapper. The FTP server interface supports real vsftpd via `vsftpd.conf` and the stdlib server as an explicit rootless fallback.

- [x] (1) Write Python FTP client and set up vsftpd — completed in sandbox, 2026-11-29
  - Canonical raw-socket client supports PASV, PORT, RETR, STOR, LIST, bounded timeouts, fixed active port bind/announce, and optional MD5 verification. Legacy wrapper preserved so existing scenario commands still work.
  - `vsftpd.conf` added from upstream; `select_ftp_backend` and `bin/start_ftpserver.sh` select vsftpd when installed, otherwise the stdlib fallback. `docs/vsftpd.md` records local-user setup and `pasv_address` requirements.
  - Evidence: `tests/test_ftp_client.sh` 6/6 green; full suite 65/65 green. Real vsftpd launch remains unverified here because the sandbox has no vsftpd and no sudo.
  - Assignment support: step 6 requires 1 MB, 10 MB, and 100 MB random test files with SHA-256 checksums plus an HTTP baseline client; reuse the same files for FTP and HTTP.

- [x] (2) Set up port forwarding for the server behind NAT — completed in sandbox, 2026-11-29; nft helper attached, static DNAT fallback documented, swapped-role DNAT verified
  - Step 4: in R1 create an nftables `ct helper` object of type ftp and a prerouting rule for TCP port 21 that sets the helper. Produce two pcapng captures from R1-a and R1-b. Run active transfer with helper off (must fail) and on (must work), then compare the PORT value: private client IP on the client side, NAT address on the server side.
  - Step 7: swap roles. FTP server runs at 192.168.1.10 behind R1; client runs at 203.0.113.10. Add DNAT rules on R1 for port 21 and passive range 50000–50010 pointing at the server. Set `pasv_address=10.0.12.1` in vsftpd.
  - Test passive mode with and without the passive-range rule. Expected: works with the range forwarded, fails without it. Save the DNAT rules file, the two captures, and reproduction commands.
  - Keep the existing client-behind-NAT active-failure scenario as a control. Completion check: helper-off fails, helper-on succeeds with rewritten PORT, forwarded passive succeeds, unforwarded passive fails, counters and conntrack entries recorded.

- [ ] (3) Write and test the measurement script; run 100 MB experiments overnight; build mean and standard deviation tables — script and smoke test green, full 162-run job started 2026-11-29 (PID in `results/overnight.pid`); mark complete after job ends and final tables are rebuilt
  - Step 9 exact matrix: 6 scenarios x 3 conditions x 3 sizes x 3 runs = 162 runs. Use `measure.py` (Python) and write every run to `results.csv`.
  - Conditions C1/C2/C3 come from step 8: `run_condition.sh C1|C2|C3`, using `tc qdisc change`, tcpdump on r1-a and r1-b, and `conntrack -L` before, during, and after a transfer.
  - For each run record success/failure, setup time, transfer time, throughput, TCP connection count from the pcapng with `tshark`, and conntrack entries. Verify checksums and keep raw rows appendable/resumable.
  - First run one 100 MB transfer at C3 to measure real duration, then launch the full set with the 100 MB runs overnight. Disable pcap retention where it would exhaust disk, but keep enough pcapng for the required connection counts.
  - Compute mean and sample standard deviation per cell over the 3 runs. Write `results/summary.csv`, `docs/results_tables.md`, and the per-cell standard-deviation tables. Completion check: 162 raw rows, mean and std tables match raw data, report explains outcomes.
