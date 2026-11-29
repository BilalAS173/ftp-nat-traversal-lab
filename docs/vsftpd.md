# FTP server backend

The lab uses one FTP server interface with two backends. `bin/start_ftpserver.sh`
selects the backend through `select_ftp_backend` in `bin/lib.sh`.

## vsftpd backend

Set `FTP_BACKEND=vsftpd` on a host with vsftpd installed. The repository
configuration is `vsftpd.conf`: local users enabled, anonymous login disabled,
write enabled, passive ports 50000–50010.

Before starting the lab, create the local FTP user and the shared test root on
that host, for example:

```bash
sudo useradd -m labftp
sudo passwd labftp
sudo mkdir -p /srv/ftp
sudo chown labftp:labftp /srv/ftp
```

Set `local_root=/srv/ftp` and `pasv_address` to the server's public address in
`vsftpd.conf` when using a real or nested network namespace. Then run the lab
with `FTP_BACKEND=vsftpd bin/setup.sh` and pass the user credentials to
`bin/ftp_client.py --user labftp --password ...`.

## Python fallback

The rootless sandbox has no vsftpd and no sudo. With `FTP_BACKEND=auto` or
`FTP_BACKEND=python`, the lab starts `bin/ftpserver.py`, the stdlib server that
already supports anonymous login, RETR, STOR, PASV, and PORT. All automated
tests use this backend. The client is identical in both cases.
