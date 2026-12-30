# Watchdog

Docker starts a container again when its process ends, but not when its health check fails. This looks once a minute
and restarts the backend, a website or the proxy when Docker has marked it `unhealthy`: at most once in 30 minutes
for each. PostgreSQL and Redis are only reported. While one of them is sick, stopped or has failed its last check, and
for two minutes after that, nothing is restarted. Messages go to the Telegram bot of `../nightly-dump`: what
happened, what to do, and when everything works again.

```sh
sudo install -m 0750 hellodoctor-watchdog.sh /usr/local/bin/
sudo install -m 0644 hellodoctor-watchdog.service hellodoctor-watchdog.timer /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now hellodoctor-watchdog.timer
journalctl -u hellodoctor-watchdog.service -n 20     # nothing but "Finished" is the good case
```

Before stopping a part on purpose for longer, stop the timer: `sudo systemctl stop hellodoctor-watchdog.timer`.
`../restore-rehearsal` tries the script on real containers in GitHub.
