# Discord watchdog

Script for the [Discord notification proxy](README.md). Install it as `/opt/discord-notify/bin/discord-watchdog` (root:root, mode `755`). It runs as root from [`discord-watchdog.service`](systemd-units.md#discord-watchdogservice) and contains no site-specific values.

It restarts `discord.service` in two cases seen in testing, at most once per 120 s:

- A renderer of the current Discord process crashed (`render-process-gone {` in the journal). The main process keeps running with a blank window, so systemd alone wouldn't restart it. Lines containing `Sentry` are ignored, because a new process's crash report mentions the previous crash.
- 90 s after Discord started, the journal shows neither `READY`/`RESUMED` nor the login screen (the occasional hang on the "Starting…" splash).

```bash
#!/bin/bash
# Restarts discord.service when Discord is running but not working:
#  - a renderer of the current Discord process crashed (window goes blank, main process keeps running), or
#  - 90 s after start it has neither connected (READY/RESUMED) nor shown the login screen.
# Checks every 15 s. At most one restart per 120 s.
set -u
STALL=90
last=0
restart() {
  now=$(date +%s)
  if (( now - last >= 120 )); then
    echo "restarting discord.service: $1"
    systemctl --no-block restart discord.service
    last=$now
  else
    echo "restart skipped (last restart under 120 s ago): $1"
  fi
}

startup_check() {
  while sleep 15; do
    [ "$(systemctl is-active discord.service)" = active ] || continue
    since=$(systemctl show -p ActiveEnterTimestamp --value discord.service)
    [ -n "$since" ] || continue
    age=$(( $(date +%s) - $(date -d "$since" +%s) ))
    (( age >= STALL )) || continue
    journalctl -u discord.service --since "$since" --no-pager -o cat \
      | grep -qE '\[GatewaySocket\] \[(READY|RESUMED)\]|useAuthWebsocket' && continue
    restart "no READY or login screen ${age}s after start"
  done
}
startup_check &

# Lines look like: "<date> <host> discord[PID]: ... render-process-gone ..."
journalctl -u discord.service -f -n 0 -o short --no-hostname | while IFS= read -r line; do
  case "$line" in
    *Sentry*) ;;  # crash reports mention earlier crashes; only the live event counts
    *"render-process-gone {"*)
      pid=$(printf '%s' "$line" | sed -nE 's/^.*discord\[([0-9]+)\]:.*/\1/p')
      main=$(systemctl show -p MainPID --value discord.service)
      if [ "$(systemctl is-active discord.service)" != active ] || [ -z "$pid" ] || [ "$pid" != "$main" ]; then
        echo "ignored renderer exit from pid ${pid:-?} (main $main, service $(systemctl is-active discord.service))"
        continue
      fi
      restart "renderer gone: ${line#*: }"
      ;;
  esac
done
```
