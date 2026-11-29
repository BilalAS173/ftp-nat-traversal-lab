#!/usr/bin/env python3
"""Canonical FTP client for the lab, implemented with raw TCP sockets.

Supports passive (PASV) and active (PORT) data channels, RETR, STOR, LIST,
bounded timeouts, and optional MD5 verification of downloaded files.

Usage:
  ftp_client.py HOST REMOTE LOCAL [--mode passive|active] [options]
  ftp_client.py HOST get REMOTE LOCAL [options]
  ftp_client.py HOST put LOCAL REMOTE [options]
  ftp_client.py HOST ls [options]
"""

import argparse
import hashlib
import socket
import sys


class FTPError(Exception):
    pass


class FTPClient:
    def __init__(self, host, port=21, timeout=15, mode="passive",
                 port_bind=None, port_announce=None):
        self.timeout = timeout
        self.mode = mode
        self.port_bind = port_bind
        self.port_announce = port_announce
        self.sock = socket.create_connection((host, port), timeout=timeout)
        self.reader = self.sock.makefile("rb")
        code, text = self._read_reply()
        if code != 220:
            raise FTPError("unexpected greeting: " + text)

    # ---- control channel ----

    def _read_line(self):
        raw = self.reader.readline()
        if not raw:
            raise FTPError("control connection closed by server")
        return raw.decode("utf-8", errors="replace").rstrip("\r\n")

    def _read_reply(self):
        first = self._read_line()
        code = int(first[:3])
        lines = [first]
        if first[3:4] == "-":
            while True:
                line = self._read_line()
                lines.append(line)
                if line[:3] == first[:3] and line[3:4] == " ":
                    break
        return code, "\n".join(lines)

    def command(self, cmd, *expected):
        self.sock.sendall((cmd + "\r\n").encode("utf-8"))
        code, text = self._read_reply()
        if expected and code not in expected:
            raise FTPError(cmd.split()[0] + " failed: " + text)
        return code, text

    def login(self, user, password):
        code, _ = self.command("USER " + user, 230, 331)
        if code == 331:
            self.command("PASS " + password, 230)

    def quit(self):
        try:
            self.command("QUIT", 221)
        finally:
            self.reader.close()
            self.sock.close()

    # ---- data channel ----

    def _open_passive(self):
        _, text = self.command("PASV", 227)
        start = text.index("(") + 1
        end = text.index(")", start)
        h1, h2, h3, h4, p1, p2 = (int(x) for x in text[start:end].split(","))
        ip = ".".join(str(n) for n in (h1, h2, h3, h4))
        port = p1 * 256 + p2
        return socket.create_connection((ip, port), timeout=self.timeout)

    def _open_active(self):
        sock = socket.socket(socket.AF_INET)
        try:
            sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
            sock.bind(self.port_bind or ("", 0))
            sock.listen(1)
            sock.settimeout(self.timeout)
            bound_ip, bound_port = sock.getsockname()
            announced = self.port_announce
            if not announced:
                announced = bound_ip if bound_ip != "0.0.0.0" else self.sock.getsockname()[0]
            host = announced.split(".")
            if len(host) != 4:
                raise FTPError("invalid PORT address: " + announced)
            arg = ",".join(host) + "," + str(bound_port // 256) + "," + str(bound_port % 256)
            self.command("PORT " + arg, 200)
            return sock
        except Exception:
            sock.close()
            raise

    def _open_data(self):
        if self.mode == "passive":
            return self._open_passive()
        return self._open_active()

    def _accept_active(self, listener):
        conn, _ = listener.accept()
        listener.close()
        return conn

    def _finish_transfer(self):
        code, text = self._read_reply()
        if code not in (226, 250):
            raise FTPError("transfer failed: " + text)

    # ---- transfers ----

    def retr(self, remote, local):
        data = self._open_data()
        digest = hashlib.md5()
        try:
            self.command("RETR " + remote, 125, 150)
            if self.mode == "active":
                data = self._accept_active(data)
            with data, open(local, "wb") as output:
                while True:
                    chunk = data.recv(65536)
                    if not chunk:
                        break
                    output.write(chunk)
                    digest.update(chunk)
        except Exception:
            data.close()
            raise
        self._finish_transfer()
        return digest.hexdigest()

    def stor(self, local, remote):
        with open(local, "rb") as source:
            data = self._open_data()
            try:
                self.command("STOR " + remote, 125, 150)
                if self.mode == "active":
                    data = self._accept_active(data)
                while True:
                    chunk = source.read(65536)
                    if not chunk:
                        break
                    data.sendall(chunk)
            finally:
                data.close()
        self._finish_transfer()

    def list(self):
        data = self._open_data()
        chunks = []
        try:
            self.command("LIST", 125, 150)
            if self.mode == "active":
                data = self._accept_active(data)
            with data:
                while True:
                    chunk = data.recv(65536)
                    if not chunk:
                        break
                    chunks.append(chunk)
        except Exception:
            data.close()
            raise
        self._finish_transfer()
        return b"".join(chunks).decode("utf-8", errors="replace")


def endpoint(text):
    ip, sep, port = text.rpartition(":")
    if not sep or not ip or not port.isdigit():
        raise argparse.ArgumentTypeError("expected IP:PORT")
    return ip, int(port)


def parse_args(argv=None):
    parser = argparse.ArgumentParser(description="Raw-socket FTP client")
    parser.add_argument("pos", nargs="*")
    parser.add_argument("--port", type=int, default=21)
    parser.add_argument("--user", default="anonymous")
    parser.add_argument("--password", default="anonymous@")
    parser.add_argument("--mode", choices=["passive", "active"], default="passive")
    parser.add_argument("--port-bind", type=endpoint, default=None)
    parser.add_argument("--port-announce", default=None)
    parser.add_argument("--timeout", type=float, default=15)
    parser.add_argument("--checksum", default=None)
    parser.add_argument("--action", choices=["get", "put", "ls"], default=None)
    args = parser.parse_args(argv)

    if not args.pos:
        parser.error("missing host")
    host = args.pos[0]
    rest = args.pos[1:]

    if args.action:
        action = args.action
    elif len(rest) == 2:
        action = "get"
    elif len(rest) == 3 and rest[0] == "get":
        action = "get"
        rest = rest[1:]
    elif len(rest) == 3 and rest[0] == "put":
        action = "put"
        rest = rest[1:]
    elif len(rest) == 1 and rest[0] == "ls":
        action = "ls"
        rest = []
    else:
        parser.error("expected REMOTE LOCAL, get REMOTE LOCAL, put LOCAL REMOTE, or ls")

    if action == "get" and len(rest) == 2:
        args.remote, args.local = rest
    elif action == "put" and len(rest) == 2:
        args.local, args.remote = rest
    elif action == "ls" and not rest:
        args.remote = args.local = None
    else:
        parser.error("wrong argument count for action " + action)

    args.host = host
    args.action = action
    return args


def main(argv=None):
    args = parse_args(argv)
    ftp = FTPClient(args.host, args.port, args.timeout, args.mode,
                    args.port_bind, args.port_announce)
    try:
        ftp.login(args.user, args.password)
        if args.action == "get":
            digest = ftp.retr(args.remote, args.local)
            if args.checksum and digest.lower() != args.checksum.lower():
                raise FTPError("checksum mismatch: " + digest)
        elif args.action == "put":
            ftp.stor(args.local, args.remote)
        else:
            print(ftp.list(), end="")
    finally:
        ftp.quit()
    return 0


if __name__ == "__main__":
    sys.exit(main())
