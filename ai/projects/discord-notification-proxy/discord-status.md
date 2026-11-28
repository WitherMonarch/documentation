# Status script

Script for the [Discord notification proxy](README.md). Install it as `/opt/discord-notify/bin/discord-status` (root:root, mode `755`) and replace `<ntfy-hostname>` with your ntfy tunnel hostname. Run it with `sudo`, because it reads the system journal.

It prints each service's state, the current Discord run's gateway state, last `READY`/`RESUMED`, login state, renderer crashes, restarts and memory (current and peak), the updater's last result and next run, ntfy health locally and through the tunnel, and RAM, disk and journal use.

```bash
#!/bin/bash
# Prints a health summary of the Discord DM proxy. Run with sudo (reads the system journal).
O=/opt/discord-notify
b() { printf '\n== %s\n' "$1"; }

b Services
for u in discord-xvfb discord-dbus discord discord-vnc ntfy cloudflared; do
  printf '  %-14s %-9s since %s\n' "$u" "$(systemctl is-active $u)" \
    "$(t=$(systemctl show -p StateChangeTimestamp --value $u); echo ${t:--})"
done
since=$(systemctl show -p ActiveEnterTimestamp --value discord)

b "Discord connection (this run)"
if [ -n "$since" ]; then
  state=$(journalctl -u discord --since "$since" -o short-iso --no-pager 2>/dev/null \
    | grep -E 'Setting connection state to|\.connect\(\) called' | tail -1 \
    | sed -E 's/^([^ ]+) .*(Setting connection state to|new state is) ([A-Z_]+).*/\3  (at \1)/')
  echo "  gateway state:   ${state:-unknown}"
  last=$(journalctl -u discord --since "$since" -o short-iso --no-pager | grep -E '\[GatewaySocket\] \[(READY|RESUMED)\]' | tail -1 | awk '{print $1}')
  echo "  last READY/RESUMED: ${last:--}"
  echo "  logged in:       $(journalctl -u discord --since "$since" --no-pager | grep -q 'useAuthWebsocket' && echo 'NO (login screen shown)' || echo 'yes (no login screen this run)')"
  echo "  renderer crashes: $(journalctl -u discord --since "$since" --no-pager | grep -c 'render-process-gone')"
  echo "  service restarts: $(systemctl show -p NRestarts --value discord)"
  echo "  memory:          $(( $(systemctl show -p MemoryCurrent --value discord) / 1048576 )) MiB (peak $(( $(systemctl show -p MemoryPeak --value discord 2>/dev/null || echo 0) / 1048576 )) MiB)"
fi

b Updater
echo "  installed .deb:  $(dpkg-query -W -f='${Version}' discord)"
echo "  last run:        $(journalctl -u discord-deb-update -n 20 --no-pager -o cat | grep 'discord-deb-update:' | tail -1)"
echo "  next check:      $(systemctl show -p NextElapseUSecRealtime --value discord-deb-update.timer)"

b ntfy
echo "  local health:    $(curl -s --max-time 5 http://127.0.0.1:2586/v1/health || echo unreachable)"
echo "  tunnel health:   $(curl -s --max-time 10 https://<ntfy-hostname>/v1/health || echo unreachable)"

b System
free -h | awk 'NR<=2{print "  "$0}'
df -h / | awk 'NR==2{print "  disk: "$3" used, "$4" free ("$5")"}'
echo "  $(journalctl --disk-usage)"
```
