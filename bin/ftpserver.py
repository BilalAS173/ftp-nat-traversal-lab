#!/usr/bin/env python3
"""Minimal RFC959 FTP server (stdlib only) for the FTP NAT traversal lab.

Supports anonymous login, binary RETR/STOR, active (PORT) and passive (PASV/
EPSV) data modes. Passive data ports restricted to 60000-60100 so the lab's
NAT rules can reason about them. Active connections originate from port 20.

Usage: ftpserver.py [--host 10.0.2.2] [--port 21] [--root DIR]
"""
import argparse
import os
import socket
import threading

REPLY_READY = "220 lab FTP ready"
PASV_MIN, PASV_MAX = 60000, 60100
ACTIVE_SRC_PORT = 20


class ControlSession(threading.Thread):
    def __init__(self, conn, addr, root, host, pasv_min=None, pasv_max=None, pasv_address=None):
        super().__init__(daemon=True)
        self.conn, self.addr, self.root, self.host = conn, addr, root, host
        self.pasv_min = PASV_MIN if pasv_min is None else pasv_min
        self.pasv_max = PASV_MAX if pasv_max is None else pasv_max
        self.pasv_address = host if pasv_address is None else pasv_address
        self.binmode = False
        self.data = None          # (family, listener|target) for next transfer
        self.pasv_lock = threading.Lock()
        self.next_pasv = self.pasv_min

    def send(self, line):
        self.conn.sendall((line + "\r\n").encode())

    def path(self, arg):
        name = os.path.basename(arg.strip() or "/") if arg else ""
        return os.path.join(self.root, name)

    # ---- data channel setup -------------------------------------------------
    def pasv_port(self):
        with self.pasv_lock:
            port = self.next_pasv
            self.next_pasv = self.pasv_min + (self.next_pasv - self.pasv_min + 1) % (self.pasv_max - self.pasv_min + 1)
        return port

    def open_passive(self):
        port = self.pasv_port()
        lst = socket.socket(socket.AF_INET)
        lst.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        lst.bind((self.host, port))
        lst.listen(1)
        self.data = ("listen", lst, port)
        ip = self.pasv_address.split(".")
        self.send(f"227 Entering Passive Mode ({ip[0]},{ip[1]},{ip[2]},{ip[3]},{port // 256},{port % 256})")

    def open_epsv(self, arg):
        port = self.pasv_port()
        lst = socket.socket(socket.AF_INET)
        lst.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        lst.bind((self.host, port))
        lst.listen(1)
        self.data = ("listen", lst, port)
        self.send(f"229 Entering Extended Passive Mode (|||{port}|)")

    def open_port(self, arg):
        nums = [int(x) for x in arg.strip().split(",")]
        if len(nums) != 6:
            self.send("501 Bad PORT syntax")
            return
        ip = ".".join(str(n) for n in nums[:4])
        port = nums[4] * 256 + nums[5]
        self.data = ("target", (ip, port))
        self.send("200 PORT command ok")

    def open_eprt(self, arg):
        parts = arg.strip().strip("|")
        try:
            _, ip, port = parts.split("|")
            self.data = ("target", (ip, int(port)))
            self.send("200 EPRT command ok")
        except (ValueError, IndexError):
            self.send("501 Bad EPRT syntax")

    def accept_data(self):
        """Resolve the prepared data channel to a connected socket."""
        kind = self.data[0]
        if kind == "listen":
            lst = self.data[1]
            sock, _ = lst.accept()
            lst.close()
            return sock
        sock = socket.socket(socket.AF_INET)
        try:
            sock.bind((self.host, ACTIVE_SRC_PORT))
        except OSError:
            pass  # fall back to ephemeral source port
        sock.connect(self.data[1])
        return sock

    # ---- command loop --------------------------------------------------------
    def run(self):
        self.send(REPLY_READY)
        buf = b""
        try:
            while True:
                chunk = self.conn.recv(4096)
                if not chunk:
                    break
                buf += chunk
                while b"\r\n" in buf:
                    line, buf = buf.split(b"\r\n", 1)
                    if not self.dispatch(line.decode("utf-8", "replace")):
                        return
        finally:
            self.conn.close()

    def dispatch(self, line):
        cmd, _, arg = line.partition(" ")
        cmd = cmd.upper()
        if cmd == "USER" or cmd == "PASS":
            self.send("230 Anonymous login ok")
        elif cmd == "SYST":
            self.send("215 UNIX Type: L8")
        elif cmd == "FEAT":
            self.send("211-Features:\r\n PASV\r\n EPSV\r\n SIZE\r\n211 End")
        elif cmd == "PWD":
            self.send('257 "/" is the current directory')
        elif cmd == "CWD" or cmd == "CDUP":
            self.send("250 Requested action completed")
        elif cmd == "TYPE":
            self.binmode = arg.upper().startswith("I")
            self.send("200 Type set")
        elif cmd == "NOOP":
            self.send("200 NOOP ok")
        elif cmd == "QUIT":
            self.send("221 Goodbye")
            return False
        elif cmd == "PASV":
            self.open_passive()
        elif cmd == "EPSV":
            self.open_epsv(arg)
        elif cmd == "PORT":
            self.open_port(arg)
        elif cmd == "EPRT":
            self.open_eprt(arg)
        elif cmd == "RETR":
            self.retr(arg)
        elif cmd == "STOR":
            self.stor(arg)
        elif cmd == "LIST" or cmd == "NLST":
            self.listing(arg)
        elif cmd == "SIZE":
            p = self.path(arg)
            self.send(f"213 {os.path.getsize(p)}" if os.path.isfile(p) else "550 Not found")
        else:
            self.send(f"502 {cmd} not implemented")
        return True

    def retr(self, arg):
        p = self.path(arg)
        if not os.path.isfile(p):
            self.send("550 File not found")
            self.data = None
            return
        self.send("150 Opening data connection")
        try:
            sock = self.accept_data()
            with sock, open(p, "rb") as f:
                sock.sendall(f.read())
            self.send("226 Transfer complete")
        except OSError:
            self.send("425 Data connection failed")
        finally:
            self.data = None

    def stor(self, arg):
        p = self.path(arg)
        self.send("150 Ready to receive data")
        try:
            sock = self.accept_data()
            with sock, open(p, "wb") as f:
                while True:
                    chunk = sock.recv(65536)
                    if not chunk:
                        break
                    f.write(chunk)
            self.send("226 Transfer complete")
        except OSError:
            self.send("425 Data connection failed")
        finally:
            self.data = None

    def listing(self, arg):
        self.send("150 Here comes the listing")
        try:
            sock = self.accept_data()
            with sock:
                names = "".join(f"{n}\r\n" for n in os.listdir(self.root))
                sock.sendall(names.encode())
            self.send("226 Transfer complete")
        except OSError:
            self.send("425 Data connection failed")
        finally:
            self.data = None


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--host", default="10.0.2.2")
    ap.add_argument("--port", type=int, default=21)
    ap.add_argument("--root", default=".")
    ap.add_argument("--pasv-min", type=int, default=PASV_MIN)
    ap.add_argument("--pasv-max", type=int, default=PASV_MAX)
    ap.add_argument("--pasv-address", default=None,
                    help="Address advertised in PASV replies; defaults to --host")
    args = ap.parse_args()

    srv = socket.socket(socket.AF_INET)
    srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    srv.bind((args.host, args.port))
    srv.listen(8)
    print(f"ftp-server: listening {args.host}:{args.port} root={args.root}", flush=True)
    while True:
        conn, addr = srv.accept()
        ControlSession(conn, addr, args.root, args.host,
                       args.pasv_min, args.pasv_max, args.pasv_address).start()


if __name__ == "__main__":
    main()
