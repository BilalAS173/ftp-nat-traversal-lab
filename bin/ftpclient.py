#!/usr/bin/env python3
"""FTP client for the lab. stdlib ftplib wrapper.

Modes:
  passive : PASV data connection (default)
  active  : PORT data connection; with --port-bind/--port-announce the client
            listens on a fixed data port and announces a chosen IP — this is
            how scenario S4 simulates a working port-forward.

Usage:
  ftpclient.py HOST REMOTE_FILE LOCAL_FILE [--mode passive|active]
               [--port-bind IP:PORT] [--port-announce IP] [--timeout T]

Exit 0 on successful transfer, nonzero otherwise.
"""
import argparse
import socket
import sys
from ftplib import FTP


class LabFTP(FTP):
    port_bind = None       # (ip, port) to listen on, or None for ephemeral
    port_announce = None   # IP string to put in the PORT command

    def makeport(self):
        sock = socket.socket(socket.AF_INET)
        if self.port_bind:
            sock.bind(self.port_bind)
        else:
            sock.bind(("", 0))
        sock.listen(1)
        sock.settimeout(self.timeout)   # bounded accept: dropped data SYN must fail fast
        bound_ip, bound_port = sock.getsockname()
        if self.port_announce:
            ip = self.port_announce
        elif bound_ip and bound_ip != "0.0.0.0":
            ip = bound_ip
        else:
            # announce the address of the control connection's local end
            ip = self.sock.getsockname()[0]
        self.sendport(ip, bound_port)
        return sock


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("host")
    ap.add_argument("remote")
    ap.add_argument("local")
    ap.add_argument("--mode", choices=["passive", "active"], default="passive")
    ap.add_argument("--port-bind", default=None, help="IP:PORT the client listens on (active mode)")
    ap.add_argument("--port-announce", default=None, help="IP announced in PORT (active mode)")
    ap.add_argument("--timeout", type=int, default=15)
    args = ap.parse_args()

    ftp = LabFTP(timeout=args.timeout)
    ftp.connect(args.host, 21)
    ftp.login()
    try:
        if args.mode == "passive":
            ftp.set_pasv(True)
        else:
            ftp.set_pasv(False)
            if args.port_bind:
                ip, _, port = args.port_bind.partition(":")
                ftp.port_bind = (ip, int(port))
            ftp.port_announce = args.port_announce
        with open(args.local, "wb") as f:
            ftp.retrbinary(f"RETR {args.remote}", f.write, blocksize=8192)
    finally:
        try:
            ftp.quit()
        except Exception:
            pass
    return 0


if __name__ == "__main__":
    sys.exit(main())
