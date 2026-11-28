# Components

Every file of the Discord notification proxy, as running on the tested VM (2026-11-27), with private values replaced by placeholders. Scripts live in `/opt/discord-notify/bin`, configuration in `/opt/discord-notify/etc`, and units and drop-ins in `/opt/discord-notify/system`. `install-units.sh` copies the units and drop-ins into place.

See the [README](README.md) for how the pieces fit together and [Setup](setup.md) for the build order.

## Configuration

### `/opt/discord-notify/etc/discord-notify.conf`

```ini
# Discord DM forwarder settings. Restart discord-forwarder after editing.
NTFY_URL=http://127.0.0.1:2586
NTFY_TOPIC=discord-dm
# full = title is the sender, text is the message; sender = "New Discord DM from <sender>"; generic = "New Discord DM"
CONTENT=full
# on = skip while another device is online (decision from discord-presence); off = forward everything
PRESENCE_RULE=on
# presence.json older than this many seconds counts as unknown, and the DM is sent
PRESENCE_MAX_AGE=180
# keep retrying a failed publish for this many seconds
RETRY_FOR=600
```

### `/opt/discord-notify/etc/presence.conf`

```ini
# Presence watcher settings. Fill in both IDs (Discord Developer Mode -> Copy ID).
WATCH_USER_ID=<your-user-id>
GUILD_ID=<private-server-id>
```

Also in `/opt/discord-notify/etc`, created during setup and never published:

- `ntfy-credentials` (root, 600): `NTFY_TOKEN=<forwarder token>`
- `bot-token` (root, 600): `DISCORD_BOT_TOKEN=<bot token>`

Both reach the services only through systemd `LoadCredential=`.

## ntfy

### `/opt/discord-notify/ntfy/server.yml`

```yaml
# ntfy server config for the Discord DM proxy.
# Loaded through the systemd drop-in /etc/systemd/system/ntfy.service.d/override.conf.

# Loopback only: cloudflared and the forwarder on this VM are the only clients.
listen-http: "127.0.0.1:2586"

# Set to the Cloudflare Tunnel URL once the tunnel exists, e.g. https://ntfy.example.com
base-url: "https://<ntfy-hostname>"

behind-proxy: true

auth-file: "/opt/discord-notify/ntfy/user.db"
auth-default-access: "deny-all"

cache-file: "/opt/discord-notify/ntfy/cache.db"
cache-duration: "12h"

# No attachment-cache-dir: attachments are disabled.

web-root: "disable"
```

### `/etc/systemd/system/ntfy.service.d/override.conf (source: /opt/discord-notify/system/ntfy-override.conf)`

```ini
[Service]
ExecStart=
ExecStart=/usr/bin/ntfy serve --no-log-dates --config /opt/discord-notify/ntfy/server.yml
```

## Forwarder and presence

### `/opt/discord-notify/bin/discord-forwarder`

```python
#!/usr/bin/python3
"""Discord DM forwarder: freedesktop notification server on the shared session bus.

Owns org.freedesktop.Notifications on unix:path=/opt/discord-notify/run/bus. Every Notify call
from Discord becomes an ntfy message (title = sender, text = message, per CONTENT), unless the
presence rule says another device of the user is online. Incoming calls become
"@<name> is calling" and are sent even when the only "online" desktop may be the VM itself
(its first ~10 minutes after a Discord start). Nothing is written to disk; the
journal gets only "forwarded" / "skipped (reason)" / retry lines, never message text.
"""
import asyncio, json, os, re, time
import aiohttp
from dbus_next.aio import MessageBus
from dbus_next.service import ServiceInterface, method, signal
from dbus_next import RequestNameReply

BUS = "unix:path=/opt/discord-notify/run/bus"
CONF = "/opt/discord-notify/etc/discord-notify.conf"
PRESENCE = "/opt/discord-notify/run/presence.json"
CRED = os.path.join(os.environ.get("CREDENTIALS_DIRECTORY", "/nonexistent"), "ntfy")


def kv(path):
    out = {}
    with open(path) as f:
        for line in f:
            line = line.strip()
            if line and not line.startswith("#") and "=" in line:
                k, v = line.split("=", 1)
                out[k.strip()] = v.strip()
    return out


C = kv(CONF)
NTFY_URL = C.get("NTFY_URL", "http://127.0.0.1:2586").rstrip("/")
TOPIC = C.get("NTFY_TOPIC", "discord-dm")
CONTENT = C.get("CONTENT", "full")              # full | sender | generic
PRESENCE_RULE = C.get("PRESENCE_RULE", "on") == "on"
PRESENCE_MAX_AGE = int(C.get("PRESENCE_MAX_AGE", "180"))
RETRY_FOR = int(C.get("RETRY_FOR", "600"))
TOKEN = kv(CRED)["NTFY_TOKEN"]

queue: asyncio.Queue = asyncio.Queue(maxsize=50)
# Discord's incoming-call notification body, e.g. "red started a call."
CALL_RE = re.compile(r"^(.+) started a call\.$")


def presence_decision():
    if not PRESENCE_RULE:
        return "send (presence rule off)"
    try:
        with open(PRESENCE) as f:
            st = json.load(f)
    except Exception:
        return "send (no presence data)"
    if time.time() - st.get("updated", 0) > PRESENCE_MAX_AGE:
        return "send (presence data stale)"
    return st.get("decision", "send (no decision)")


def build(summary, body):
    if CONTENT == "generic":
        return "New Discord DM", "New Discord DM"
    if CONTENT == "sender":
        return "Discord", f"New Discord DM from {summary}"
    return summary or "Discord", body or "(no text)"


class Notifications(ServiceInterface):
    def __init__(self):
        super().__init__("org.freedesktop.Notifications")
        self.next_id = 1

    @method()
    def GetCapabilities(self) -> "as":
        return ["body", "actions"]

    @method()
    def Notify(self, app_name: "s", replaces_id: "u", app_icon: "s", summary: "s", body: "s",
               actions: "as", hints: "a{sv}", expire_timeout: "i") -> "u":
        nid = replaces_id or self.next_id
        if not replaces_id:
            self.next_id += 1
        call = CALL_RE.match(body or "")
        decision = presence_decision()
        if call and decision.startswith("skip (desktop online, may be the VM"):
            decision = "send (call while the VM may still be online after a start)"
        if decision.startswith("skip"):
            print(f"notification {nid}: skipped, {decision}", flush=True)
            return nid
        if call:
            title, text = f"@{call.group(1)} is calling", "Incoming Discord call"
        else:
            title, text = build(summary, body)
        try:
            queue.put_nowait((nid, title, text, time.time()))
            print(f"notification {nid}: queued, {decision}", flush=True)
        except asyncio.QueueFull:
            print(f"notification {nid}: dropped, queue full", flush=True)
        return nid

    @method()
    def CloseNotification(self, id: "u"):
        self.NotificationClosed(id, 3)

    @method()
    def GetServerInformation(self) -> "ssss":
        return ["discord-notify-forwarder", "discord-notify", "1.0", "1.2"]

    @signal()
    def NotificationClosed(self, id: "u", reason: "u") -> "uu":
        return [id, reason]

    @signal()
    def ActionInvoked(self, id: "u", action_key: "s") -> "us":
        return [id, action_key]


async def sender():
    headers = {"Authorization": f"Bearer {TOKEN}"}
    async with aiohttp.ClientSession(timeout=aiohttp.ClientTimeout(total=15)) as http:
        while True:
            nid, title, text, t0 = await queue.get()
            delay = 5
            while True:
                try:
                    payload = {"topic": TOPIC, "title": title, "message": text, "tags": ["speech_balloon"]}
                    async with http.post(NTFY_URL, json=payload, headers=headers) as r:
                        if r.status == 200:
                            print(f"notification {nid}: forwarded", flush=True)
                            break
                        err = f"HTTP {r.status}"
                except Exception as e:
                    err = type(e).__name__
                if time.time() - t0 > RETRY_FOR:
                    print(f"notification {nid}: given up after {RETRY_FOR}s ({err})", flush=True)
                    break
                print(f"notification {nid}: publish failed ({err}), retrying in {delay}s", flush=True)
                await asyncio.sleep(delay)
                delay = min(delay * 2, 60)


async def main():
    bus = await MessageBus(bus_address=BUS).connect()
    bus.export("/org/freedesktop/Notifications", Notifications())
    reply = await bus.request_name("org.freedesktop.Notifications")
    if reply != RequestNameReply.PRIMARY_OWNER:
        raise SystemExit(f"could not own org.freedesktop.Notifications: {reply}")
    print(f"forwarder ready: topic={TOPIC} content={CONTENT} presence_rule={'on' if PRESENCE_RULE else 'off'}", flush=True)
    asyncio.get_running_loop().create_task(sender())
    await bus.wait_for_disconnect()


asyncio.run(main())
```

### `/opt/discord-notify/bin/discord-presence`

```python
#!/usr/bin/python3
"""Discord presence watcher (official bot account, bot token only).

Tracks one user's per-platform status (client_status: mobile/desktop/web) in a private
server shared with the bot, and writes what the alert rule decides to STATE_FILE, which the forwarder reads:
skip if mobile, web or desktop is online (desktop counts even when it may be the VM itself,
by user decision). VM idle time is still logged to tell the two desktop cases apart. It logs every change.
It never sends anything and never touches the X display beyond reading its idle time.
"""
import asyncio, json, os, subprocess, sys, time
import discord

CRED = os.path.join(os.environ.get("CREDENTIALS_DIRECTORY", "/nonexistent"), "bot-token")
CONF = "/opt/discord-notify/etc/presence.conf"
STATE_FILE = "/opt/discord-notify/run/presence.json"
VM_IDLE_MS = 11 * 60 * 1000


def load_conf():
    conf = {}
    with open(CONF) as f:
        for line in f:
            line = line.strip()
            if line and not line.startswith("#") and "=" in line:
                k, v = line.split("=", 1)
                conf[k.strip()] = v.strip()
    return int(conf["WATCH_USER_ID"]), int(conf["GUILD_ID"])


def read_token():
    with open(CRED) as f:
        for line in f:
            line = line.strip()
            if line.startswith("DISCORD_BOT_TOKEN="):
                return line.split("=", 1)[1]
    sys.exit("bot-token credential has no DISCORD_BOT_TOKEN= line")


def x_idle_ms():
    try:
        out = subprocess.run(["xprintidle"], capture_output=True, text=True, timeout=5)
        return int(out.stdout.strip())
    except Exception:
        return None


def decide(st):
    if not st.get("connected"):
        return "send (bot disconnected)"
    if st["mobile"] == "online":
        return "skip (mobile online)"
    if st["web"] == "online":
        return "skip (web online)"
    if st["desktop"] == "online":
        idle = st.get("vm_x_idle_ms")
        if idle is not None and idle >= VM_IDLE_MS:
            return "skip (desktop online, VM idle so another desktop)"
        return "skip (desktop online, may be the VM; user prefers skipping)"
    return "send (no other device online)"


USER_ID, GUILD_ID = load_conf()
intents = discord.Intents.none()
intents.guilds = True
intents.members = True
intents.presences = True
client = discord.Client(intents=intents)
state = {"connected": False, "mobile": "unknown", "desktop": "unknown", "web": "unknown"}
last_logged = None


def snapshot(member):
    state.update(
        connected=True,
        mobile=str(member.mobile_status),
        desktop=str(member.desktop_status),
        web=str(member.web_status),
        overall=str(member.status),
    )


def publish(reason):
    global last_logged
    state["vm_x_idle_ms"] = x_idle_ms()
    state["updated"] = int(time.time())
    state["decision"] = decide(state)
    tmp = STATE_FILE + ".tmp"
    with open(tmp, "w") as f:
        json.dump(state, f)
    os.replace(tmp, STATE_FILE)
    key = (state["connected"], state["mobile"], state["desktop"], state["web"], state["decision"])
    if key != last_logged:
        idle = state["vm_x_idle_ms"]
        print(f"[{reason}] mobile={state['mobile']} desktop={state['desktop']} web={state['web']} "
              f"vm_idle={'?' if idle is None else idle // 1000}s -> would {state['decision']}", flush=True)
        last_logged = key


async def refresh(reason):
    guild = client.get_guild(GUILD_ID)
    member = guild.get_member(USER_ID) if guild else None
    if member is None and guild is not None:
        try:
            member = await guild.fetch_member(USER_ID)
        except discord.HTTPException:
            member = None
    if member is None:
        state.update(connected=False)
        print(f"[{reason}] user {USER_ID} not found in guild {GUILD_ID}", flush=True)
    else:
        snapshot(member)
    publish(reason)


@client.event
async def on_ready():
    print(f"connected as bot {client.user} ({client.user.id}); guilds: {[g.id for g in client.guilds]}", flush=True)
    await refresh("ready")


@client.event
async def on_presence_update(before, after):
    if after.id == USER_ID and after.guild.id == GUILD_ID:
        snapshot(after)
        publish("presence")


@client.event
async def on_disconnect():
    state.update(connected=False)
    publish("disconnect")


@client.event
async def on_resumed():
    await refresh("resumed")


async def ticker():
    await client.wait_until_ready()
    while not client.is_closed():
        await asyncio.sleep(60)
        publish("tick")


async def main():
    async with client:
        client.loop.create_task(ticker())
        await client.start(read_token())


asyncio.run(main())
```

## Display, Discord and health

### `/opt/discord-notify/bin/xvfb-start`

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

### `/opt/discord-notify/bin/wait-display`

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

### `/opt/discord-notify/bin/discord-watchdog`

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

### `/opt/discord-notify/bin/discord-deb-update`

```bash
#!/bin/bash
# Installs the latest official Discord .deb if it is newer than the installed one.
# DISCORD_UPDATE_FAKE_INSTALLED=<version> overrides the installed version (testing only).
set -u
DEBS=/opt/discord-notify/debs
URL='https://discord.com/api/download?platform=linux&format=deb'
log() { echo "discord-deb-update: $*"; }

final=$(curl -sSIL -o /dev/null -w '%{url_effective}' --max-time 60 "$URL") || { log "cannot reach discord.com"; exit 1; }
latest=$(printf '%s' "$final" | sed -nE 's#^https://[a-z0-9.]+\.discordapp\.net/.*/linux/x64/([0-9]+(\.[0-9]+)+)/Discord\.deb$#\1#p')
[ -n "$latest" ] || { log "unexpected download URL: $final"; exit 1; }

installed=$(dpkg-query -W -f='${Version}' discord 2>/dev/null || echo 0)
installed=${DISCORD_UPDATE_FAKE_INSTALLED:-$installed}
if dpkg --compare-versions "$latest" le "$installed"; then
  log "up to date (installed $installed, latest $latest)"
  exit 0
fi
log "updating $installed -> $latest"

deb="$DEBS/discord-$latest.deb"
part="$deb.part"
curl -sSfL --max-time 600 -o "$part" "$final" || { rm -f "$part"; log "download failed"; exit 1; }
f() { dpkg-deb -f "$part" "$1" 2>/dev/null; }
if [ "$(f Package)" != discord ] || [ "$(f Architecture)" != amd64 ] \
   || [ "$(f Version)" != "$latest" ] || ! f Maintainer | grep -q '<noreply@discord.com>'; then
  rm -f "$part"; log "package fields did not match, not installing"; exit 1
fi
mv -f "$part" "$deb"
DEBIAN_FRONTEND=noninteractive apt-get -o DPkg::Lock::Timeout=600 install -y --reinstall --no-install-recommends "$deb" || { log "install failed"; exit 1; }
ls -1t "$DEBS"/discord-*.deb 2>/dev/null | tail -n +3 | xargs -r rm -f
if systemctl is-active --quiet discord.service; then
  systemctl --no-block restart discord.service
fi
log "installed $latest"
```

### `/opt/discord-notify/bin/discord-status`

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

## systemd units

### `/opt/discord-notify/system/discord-xvfb.service`

```ini
[Unit]
Description=Xvfb virtual display :99 for Discord

[Service]
User=discord
Group=discord
ExecStart=/opt/discord-notify/bin/xvfb-start
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
```

### `/opt/discord-notify/system/discord-dbus.service`

```ini
[Unit]
Description=D-Bus session bus for Discord and the forwarder

[Service]
User=discord
Group=discord
ExecStartPre=/bin/rm -f /opt/discord-notify/run/bus
ExecStart=/usr/bin/dbus-daemon --session --address=unix:path=/opt/discord-notify/run/bus --nofork --nopidfile
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
```

### `/opt/discord-notify/system/discord.service`

```ini
[Unit]
Description=Discord (official client) on Xvfb
Requires=discord-xvfb.service discord-dbus.service
Wants=network-online.target discord-deb-update.service
After=discord-xvfb.service discord-dbus.service network-online.target discord-deb-update.service

[Service]
User=discord
Group=discord
WorkingDirectory=/opt/discord-notify/home
Environment=HOME=/opt/discord-notify/home
Environment=DISPLAY=:99
Environment=XAUTHORITY=/opt/discord-notify/run/Xauthority
Environment=DBUS_SESSION_BUS_ADDRESS=unix:path=/opt/discord-notify/run/bus
Environment=XDG_RUNTIME_DIR=/opt/discord-notify/run
ExecStartPre=/opt/discord-notify/bin/wait-display
ExecStart=/usr/bin/discord --disable-gpu
SuccessExitStatus=TRAP
Restart=always
RestartSec=10

[Install]
WantedBy=multi-user.target
```

### `/opt/discord-notify/system/discord-forwarder.service`

```ini
[Unit]
Description=Discord DM forwarder (notification server -> ntfy)
Requires=discord-dbus.service
After=discord-dbus.service ntfy.service
Before=discord.service

[Service]
User=discord
Group=discord
LoadCredential=ntfy:/opt/discord-notify/etc/ntfy-credentials
ExecStart=/opt/discord-notify/bin/discord-forwarder
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
```

### `/opt/discord-notify/system/discord-presence.service`

```ini
[Unit]
Description=Discord presence watcher (bot account) for the forwarder
Wants=network-online.target
After=network-online.target discord-xvfb.service
ConditionPathExists=/opt/discord-notify/etc/bot-token

[Service]
User=discord
Group=discord
Environment=DISPLAY=:99
Environment=XAUTHORITY=/opt/discord-notify/run/Xauthority
LoadCredential=bot-token:/opt/discord-notify/etc/bot-token
ExecStart=/opt/discord-notify/bin/discord-presence
Restart=always
RestartSec=30

[Install]
WantedBy=multi-user.target
```

### `/opt/discord-notify/system/discord-watchdog.service`

```ini
[Unit]
Description=Restart Discord when its renderer crashes
After=discord.service

[Service]
ExecStart=/opt/discord-notify/bin/discord-watchdog
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
```

### `/opt/discord-notify/system/discord-deb-update.service`

```ini
[Unit]
Description=Install the latest official Discord .deb if newer
Wants=network-online.target
After=network-online.target
Before=discord.service

[Service]
Type=oneshot
ExecStart=/opt/discord-notify/bin/discord-deb-update
TimeoutStartSec=900
```

### `/opt/discord-notify/system/discord-deb-update.timer`

```ini
[Unit]
Description=Daily check for a new Discord .deb

[Timer]
OnCalendar=daily
RandomizedDelaySec=1h
Persistent=true

[Install]
WantedBy=timers.target
```

### `/opt/discord-notify/system/discord-vnc.service`

```ini
[Unit]
Description=On-demand x11vnc for Discord login (localhost only, use an SSH tunnel)
Requires=discord-xvfb.service
After=discord-xvfb.service
ConditionPathExists=/opt/discord-notify/vnc/passwd

[Service]
User=discord
Group=discord
ExecStart=/usr/bin/x11vnc -display :99 -auth /opt/discord-notify/run/Xauthority -localhost -rfbport 5900 -rfbauth /opt/discord-notify/vnc/passwd -forever -shared -noxdamage
SuccessExitStatus=2
Restart=on-failure
```

## System drop-ins

### `/etc/systemd/journald.conf.d/size.conf (source: /opt/discord-notify/system/journald-size.conf)`

```ini
# Caps the systemd journal at 100 MB on disk (persistent) and in RAM (volatile fallback).
[Journal]
SystemMaxUse=100M
RuntimeMaxUse=100M
```

### `/etc/needrestart/conf.d/discord-notify.conf (source: /opt/discord-notify/system/needrestart-discord-notify.conf)`

```perl
# needrestart settings for the Discord DM proxy.
# Restart outdated services automatically (unattended-upgrades runs non-interactively).
$nrconf{restart} = 'a';
# Never restart Xvfb or the session bus: that restarts Discord on a fresh Xvfb, where startup can hang.
$nrconf{override_rc}{qr(^discord-xvfb\.service$)} = 0;
$nrconf{override_rc}{qr(^discord-dbus\.service$)} = 0;
```

### `/etc/sysctl.d/90-discord-notify-swappiness.conf (source: /opt/discord-notify/system/sysctl-swappiness.conf)`

```bash
# Use the 1 GB /swapfile only under real memory pressure.
vm.swappiness = 10
```

## Installer

### `/opt/discord-notify/system/install-units.sh`

```bash
#!/bin/sh
# Installs the systemd units and drop-ins kept in /opt/discord-notify/system into /etc/systemd/system.
set -eu
S=/opt/discord-notify/system
for u in discord-xvfb.service discord-dbus.service discord.service discord-vnc.service \
         discord-deb-update.service discord-deb-update.timer discord-watchdog.service discord-presence.service discord-forwarder.service; do
  install -m 644 "$S/$u" /etc/systemd/system/$u
done
install -d -m 755 /etc/systemd/system/ntfy.service.d
install -m 644 "$S/ntfy-override.conf" /etc/systemd/system/ntfy.service.d/override.conf
install -d -m 755 /etc/systemd/journald.conf.d
install -m 644 "$S/journald-size.conf" /etc/systemd/journald.conf.d/size.conf
install -d -m 755 /etc/needrestart/conf.d
install -m 644 "$S/needrestart-discord-notify.conf" /etc/needrestart/conf.d/discord-notify.conf
install -m 644 "$S/sysctl-swappiness.conf" /etc/sysctl.d/90-discord-notify-swappiness.conf
sysctl -q -p /etc/sysctl.d/90-discord-notify-swappiness.conf
systemctl daemon-reload
systemctl enable discord-xvfb.service discord-dbus.service discord.service discord-deb-update.timer discord-watchdog.service discord-presence.service discord-forwarder.service ntfy.service
```
