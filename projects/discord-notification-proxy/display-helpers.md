# Display helpers

Scripts for the [Discord notification proxy](README.md). Both contain no site-specific values.

## `xvfb-start`

Install it as `/opt/discord-notify/bin/xvfb-start` (root:root, mode `755`). [`discord-xvfb.service`](systemd-units.md#discord-xvfbservice) runs it as `discord`. It writes a fresh random X cookie, so only the `discord` user can connect, then starts Xvfb without TCP. **`-noreset` is required:** without it, Xvfb resets when its last client disconnects, and Discord's launcher then hangs on the splash screen.

```bash
#!/bin/sh
# Starts Xvfb on :99 with a fresh MIT-MAGIC-COOKIE so only the discord user can connect.
set -eu
RUN=/opt/discord-notify/run
umask 077
rm -f "$RUN/Xauthority"
xauth -q -f "$RUN/Xauthority" add :99 . "$(od -An -N16 -tx1 /dev/urandom | tr -d ' \n')"
exec /usr/bin/Xvfb :99 -screen 0 1024x768x16 -nolisten tcp -noreset -auth "$RUN/Xauthority"
```

## `wait-display`

Install it as `/opt/discord-notify/bin/wait-display` (root:root, mode `755`). [`discord.service`](systemd-units.md#discordservice) runs it before Discord. It waits for the X and session-bus sockets, then 3 s more.

```bash
#!/bin/sh
# Waits up to 15 s for the Xvfb socket and the session bus socket, then 3 s more so Xvfb
# is fully up before Discord connects (an immediate start can hang on the splash screen).
i=0
while [ $i -lt 75 ]; do
  if [ -S /tmp/.X11-unix/X99 ] && [ -S /opt/discord-notify/run/bus ]; then
    sleep 3
    exit 0
  fi
  sleep 0.2; i=$((i+1))
done
echo "display :99 or session bus not ready" >&2
exit 1
```
