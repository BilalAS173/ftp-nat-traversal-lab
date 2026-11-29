#!/usr/bin/env bash
# start_ftpserver.sh — start the configured FTP backend in the server namespace.
source "${BASH_SOURCE[0]%/*}/lib.sh"
require_root

backend=$(select_ftp_backend)
case $backend in
  vsftpd)
    exec vsftpd "$LAB_ROOT/vsftpd.conf"
    ;;
  python)
    exec python3 "$LAB_ROOT/bin/ftpserver.py" \
      --host "$SERVER_IP_PLAIN" --port 21 --root "$FTP_ROOT"
    ;;
  *)
    echo "ERROR: unknown FTP backend: $backend" >&2
    exit 1
    ;;
esac
