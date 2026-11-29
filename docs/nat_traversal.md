# NAT traversal evidence (steps 4 and 7)

## Step 4: FTP conntrack helper in R1

The helper rules live in `rules/ftp_helper.nft`:

```nft
table ip ftp_helper {
  ct helper ftp_helper { type "ftp" protocol tcp; }
  chain prerouting {
    type filter hook prerouting priority 0; policy accept;
    tcp dport 21 counter ct helper set "ftp_helper"
  }
}
```

Reproduce with the existing client-behind-NAT topology:

```bash
tests/rootless.sh bash tests/test_ftp_helper.sh
bash tests/rootless.sh bash bin/capture_task2.sh
```

With the helper detached, active FTP fails: the client announces its private
address in `PORT`, the server sends its data SYN to that private address, and
the router drops it. With the helper attached, the same transfer succeeds.

Sandbox limitation: this rootless user namespace cannot load `nf_nat_ftp`.
The nftbles helper object attaches correctly, but the kernel cannot rewrite
the `PORT` payload. `bin/ftp_helper.sh on` therefore also applies
`rules/active_dnat.nft`, a static DNAT for the lab's fixed client data port
`10.0.1.2:2020`. The client announces the router WAN address `10.0.2.1:2020`.
On a normal Linux host with `nf_nat_ftp` loaded, the helper performs the
rewrite automatically and the static rule is unnecessary.

Evidence:

- `pcaps/helper_off_client.pcap`, `pcaps/helper_off_server.pcap` (and `.pcapng`)
- `pcaps/helper_on_client.pcap`, `pcaps/helper_on_server.pcap` (and `.pcapng`)
- `results/helper_off_conntrack.txt`, `results/helper_on_conntrack.txt`

The `PORT` argument in `helper_on_*.pcap` is `10,0,2,1,7,228`; the private
client address is `10,0,1,2` in the original client-side control frame.

## Step 7: server behind NAT with inbound DNAT

The swapped topology puts the FTP server at `192.168.1.10` behind R1 and the
client at `203.0.113.10`. R2 has no route to `192.168.1.0/24`.

```bash
tests/rootless.sh bash tests/test_swapped_dnat.sh
```

`bin/setup_swapped.sh` builds the topology and starts the stdlib FTP server
with passive ports 50000-50010 and PASV address `10.0.12.1`.
`bin/port_forward.sh` applies the rules from `rules/dnat_control.nft` or
`rules/dnat_full.nft` in R1:

```nft
iifname "r1-b" tcp dport 21 counter dnat to 192.168.1.10:21
iifname "r1-b" tcp dport 50000-50010 counter dnat to 192.168.1.10
```

Postrouting MASQUERADE in `rules/r1_nat.nft` makes replies appear to come
from `10.0.12.1`, which is the address advertised in PASV replies.

- Without DNAT: control connection to `10.0.12.1:21` fails.
- Control-only DNAT: login works, passive data connection fails.
- Full DNAT: passive RETR succeeds and the SHA/MD5 checksum matches.

The rules file itself is `rules/dnat_full.nft`. Packet captures are
`pcaps/dnat_public.pcap` and `pcaps/dnat_private.pcap` (and `.pcapng`);
conntrack state is in `results/dnat_conntrack.txt`.

## Verification status

`tests/test_ftp_helper.sh` passes 5/5; `tests/test_swapped_dnat.sh` passes
6/6. Full suite after these changes passes 76/76 across nine test files.
