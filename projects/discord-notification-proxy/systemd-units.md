# systemd units and drop-ins

Units for the [Discord notification proxy](README.md). Keep the source copies in `/opt/discord-notify/system/` (root:root, mode `644`), and install them with [`install-units.sh`](#install-unitssh), which copies each one to its place under `/etc`. Edit the source copy, then run the installer again.

## Services

### `discord-xvfb.service`

Virtual display `:99` through [`xvfb-start`](display-helpers.md#xvfb-start). Enabled at boot.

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

### `discord-dbus.service`

Private session bus at `/opt/discord-notify/run/bus`, shared by Discord and the forwarder. Enabled at boot.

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

### `discord.service`

The official Discord app. `SuccessExitStatus=TRAP`: Electron exits with SIGTRAP after systemd's SIGTERM, and a normal stop would otherwise show as failed. `Restart=always` still restarts it after any unexpected exit. Enabled at boot.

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

### `discord-forwarder.service`

The [forwarder](discord-forwarder.md). Starts after ntfy but doesn't depend on it, because it retries through ntfy outages. Enabled at boot.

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

### `discord-presence.service`

The [presence watcher](discord-presence.md). Won't start until the bot token file exists. Enabled at boot.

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

### `discord-watchdog.service`

The [watchdog](discord-watchdog.md). Enabled at boot.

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

### `discord-deb-update.service`

The [updater](discord-deb-update.md), pulled in by `discord.service` so it runs before every Discord start.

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

### `discord-deb-update.timer`

Daily updater run, with up to 1 h random delay. Enabled at boot.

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

### `discord-vnc.service`

On demand only, for the one-time Discord login over an SSH tunnel. Listens on `127.0.0.1:5900` and won't start until the VNC password file exists. `SuccessExitStatus=2`: x11vnc exits 2 on SIGTERM.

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

## Drop-ins

### `ntfy-override.conf`

Installed as `/etc/systemd/system/ntfy.service.d/override.conf`. Points the ntfy package's unit at the configuration in `/opt`, and runs ntfy as `_ntfy`, which owns `/opt/discord-notify/ntfy`. The upstream package's unit would otherwise run it as `ntfy`.

```ini
[Service]
User=_ntfy
Group=_ntfy
ExecStart=
ExecStart=/usr/bin/ntfy serve --no-log-dates --config /opt/discord-notify/ntfy/server.yml
```

### `journald-size.conf`

Installed as `/etc/systemd/journald.conf.d/size.conf`. Caps the journal on a 16 GB disk.

```ini
# Caps the systemd journal at 100 MB on disk (persistent) and in RAM (volatile fallback).
[Journal]
SystemMaxUse=100M
RuntimeMaxUse=100M
```

### `needrestart-discord-notify.conf`

Installed as `/etc/needrestart/conf.d/discord-notify.conf`. Lets needrestart restart outdated services after unattended upgrades, except Xvfb and the session bus. Unverified: that the exclusions take effect, until a real library update happens.

```perl
# needrestart settings for the Discord DM proxy.
# Restart outdated services automatically (unattended-upgrades runs non-interactively).
$nrconf{restart} = 'a';
# Never restart Xvfb or the session bus: that restarts Discord on a fresh Xvfb, where startup can hang.
$nrconf{override_rc}{qr(^discord-xvfb\.service$)} = 0;
$nrconf{override_rc}{qr(^discord-dbus\.service$)} = 0;
```

### `sysctl-swappiness.conf`

Installed as `/etc/sysctl.d/90-discord-notify-swappiness.conf`.

```bash
# Use the 1 GB /swapfile only under real memory pressure.
vm.swappiness = 10
```

## `install-units.sh`

Install it as `/opt/discord-notify/system/install-units.sh` (root:root, mode `755`). It copies the units and drop-ins, applies `vm.swappiness`, reloads systemd and enables the services. `discord-vnc` stays on demand.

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
