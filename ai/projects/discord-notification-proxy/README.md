# Discord notification proxy for phones without Google services

**Version: v1.1.** Upgrading from an earlier version: see [Upgrading an existing install](upgrade.md).

## Purpose

On a phone without Google Play services, such as GrapheneOS without sandboxed Play services, the Discord Android app gets no push notifications. Discord delivers its mobile push notifications through Firebase Cloud Messaging, which needs Google Play services. The app can read and send messages while it's open, but DMs and calls arriving while it's in the background or closed go unnoticed.

This project fills that gap without Google services on the phone and without an unofficial Discord client:

- The **official Discord desktop app** runs headless on a small VM, logged in as the user. It receives DMs like any desktop client and raises desktop notifications.
- A small **forwarder** on the VM receives those notifications and pushes them to a **self-hosted ntfy** server.
- The **ntfy app** on the phone (from F-Droid, no Google services) shows them. Tapping an alert opens Discord on the phone to read and reply.
- A **Discord bot**, in a private server with only the user, reports which of the user's devices are online. Alerts are skipped while the user is active on another device, so the phone doesn't buzz for messages the user is already reading. When the user comes online, the alerts already on the phone are removed.

Examples on this page use colours instead of real user names: `@red` is the account the proxy runs for, and `@green` is someone sending it a DM.

## How it works

- The official Discord desktop app runs on a virtual display on the VM, logged in as the user, and raises a standard Linux desktop notification over D-Bus for each DM or call: title = sender, text = message.
- No desktop environment is installed. The [forwarder](discord-forwarder.md) is the notification server on Discord's private session bus, so it receives every notification.
- The forwarder checks the latest decision from the [presence watcher](discord-presence.md): **skip** if the user is online on mobile, web or desktop, **send** otherwise, or when the presence data is missing or more than 3 minutes old (fail open).
- If it sends, it publishes to ntfy on `127.0.0.1` with its token. An incoming call ("green started a call.") becomes **"@green is calling"**. Every alert carries a click link, `https://discord.com/channels/@me`, so a tap opens Discord at the DM list.
- When the user comes online on another device, the forwarder looks up the alerts in ntfy's cache and deletes them (or marks them read), so they disappear from the phone. This needs ntfy 2.16.0 or newer on both the server and the Android app.
- ntfy is reachable from the internet only through a Cloudflare Tunnel, with authentication required. The ntfy app on the phone keeps a WebSocket subscription and shows the alert, on Wi-Fi and on mobile data.

Related pages:

- [Topology and message flow](topology.md)
- [Setup](setup.md): every command to build, verify and run it
- [Upgrading an existing install](upgrade.md)
- [Forwarder](discord-forwarder.md)
- [Presence watcher](discord-presence.md)
- [Watchdog](discord-watchdog.md)
- [.deb updater](discord-deb-update.md)
- [Status script](discord-status.md)
- [Display helpers](display-helpers.md)
- [systemd units and drop-ins](systemd-units.md)
- Example configuration: [`discord-notify.conf`](discord-notify.conf.example), [`presence.conf`](presence.conf.example), [`server.yml`](server.yml.example)

## Design

- **Official clients only.** The VM runs the unmodified Discord desktop app with the user's normal login. Presence comes from an official bot account in a private server. The user token is never read, copied or used, and nothing sends fake input to Discord.
- **The presence rule.** Discord tells bots one status per platform type (`mobile`, `desktop`, `web`), not per session, and the VM itself counts as `desktop`. An alert is skipped whenever any platform is `online`. That includes the VM's own first ~10 minutes after Discord starts, before Discord switches it to Idle. Calls are the exception: they are still sent during that window.
- **Idle by itself.** The virtual display never gets input, so Discord on the VM goes Idle 10 minutes after it starts (measured: 10 min 9 s after connecting). Notification sounds must be turned off in the VM's Discord settings: with sounds on, every notification reset the display's idle timer and kept the VM Online.
- **No message text on disk.** The forwarder keeps unsent alerts in memory only, retries for up to 10 minutes if ntfy is unreachable, and logs only "forwarded" or "skipped (reason)".
- **Keeps itself running.** Every service starts at boot without a desktop login. The Discord login survives reboots, and the `.deb` and the app update themselves. A [watchdog](discord-watchdog.md) covers two failure modes seen in testing: a renderer crash that leaves a blank window, and an occasional hang on the splash screen.
- **Everything custom in `/opt/discord-notify`**: scripts, configuration, the Discord profile (the `discord` user's home), ntfy's data and source copies of every file installed outside `/opt`. No file depends on a personal account.

| Component | Configuration |
|---|---|
| VM | Debian 13 (trixie) generic cloud image, 1 vCPU, 2 GB RAM, 16 GB disk, 1 GB swap file |
| Display | Xvfb `:99`, `1024x768x16`, `-noreset`, no TCP, no window manager |
| Discord | Official desktop `.deb` (1.0.171 when tested), `--disable-gpu` |
| Memory | Discord peaks at about 1.5 GB while starting, then settles at about 450–700 MB |
| Notifications | ntfy 2.38.3 from ntfy's official apt repository (2.16.0 or newer needed), on `127.0.0.1:2586`, topic `discord-dm`, deny-all by default, 24 h cache |
| Remote access | Cloudflare Tunnel (`cloudflared`) |
| Presence | discord.py 2.5.0 bot with Presence and Server Members intents, no permissions |
| Phone | ntfy app 1.25.2 from F-Droid (1.22.2 or newer needed; tested on GrapheneOS) |
| Implementation | Python 3 (dbus-next, aiohttp, discord.py), Bash, systemd |

## Services

| Component | Runs as | Role |
|---|---|---|
| `discord-xvfb` | `discord` | Xvfb virtual display `:99`, with a random X cookie and `-noreset` |
| `discord-dbus` | `discord` | Private D-Bus session bus shared by Discord and the forwarder |
| `discord` | `discord` | Official Discord desktop app; restarts on any unexpected exit |
| `discord-forwarder` | `discord` | Notification server: presence check, then publish to ntfy; removes alerts from the phone when the user comes online |
| `discord-presence` | `discord` | Discord bot (bot token only) that tracks the user's per-platform status |
| `discord-watchdog` | root | Restarts Discord after a renderer crash, or when it hasn't connected 90 s after starting |
| `discord-deb-update` (+ timer) | root | Installs the newest official Discord `.deb` at boot (before Discord) and daily |
| `discord-vnc` | `discord` | On demand only: x11vnc on `127.0.0.1`, used over an SSH tunnel to log in once |
| `ntfy` | `_ntfy` | ntfy server (official apt repository), listening on `127.0.0.1`, deny-all by default |
| `cloudflared` | root | Cloudflare Tunnel that publishes ntfy over HTTPS |

## Setup

Build it with [Setup](setup.md): VM and base system, packages and Discord, ntfy, Cloudflare Tunnel, the phone, the presence bot, the scripts and units, and a one-time Discord login over VNC through an SSH tunnel. The scripts and units are on their own pages (see Related pages), and the configuration files have examples.

## Usage

| Task | Command |
|---|---|
| Health summary | `sudo /opt/discord-notify/bin/discord-status` |
| Alerts sent and skipped | `journalctl -u discord-forwarder -f` |
| The user's device status | `journalctl -u discord-presence -f` |
| Less alert text | `CONTENT=sender` or `CONTENT=generic` in `discord-notify.conf`, then `systemctl restart discord-forwarder` |
| Forward everything | `PRESENCE_RULE=off` in the same file, then restart the forwarder |
| Keep alerts in the ntfy app when coming online | `CLEAR_ON_ONLINE=clear` (or `off`) in the same file, then restart the forwarder |

More in [Setup: day-to-day operation](setup.md#12-day-to-day-operation) and [troubleshooting](setup.md#13-troubleshooting).

## Security considerations

- **Account risk.** Discord [forbids automating user accounts](https://support.discord.com/hc/en-us/articles/115002192352-Automated-User-Accounts-Self-Bots). This setup runs the official client unmodified and uses a separate bot for presence, but running a logged-in client around the clock is the user's own risk.
- **Public ntfy endpoint.** ntfy listens on loopback only and is reachable from the internet only through the tunnel. Anonymous access is denied. The phone has a read-only account for one topic. The forwarder's token has read-write on that topic only: it reads the cache to remove alerts, so a leaked token could also read cached alert text.
- **Cloudflare can read the alert text in transit**, because it terminates TLS for the tunnel. Use `CONTENT=sender` or `CONTENT=generic` if that matters.
- **Secrets** (the ntfy token and the bot token) are in root-only files (mode `600`) and reach the services only through systemd `LoadCredential=`. Setup reads them without echo and passes the ntfy token to curl on stdin, so it never appears on screen or in the process list.
- **Local access to the display.** Xvfb has no TCP listener and a random X cookie readable only by `discord`. x11vnc runs only on demand, on `127.0.0.1`, with a password, and is reached through an SSH tunnel.
- **Updates.** The updater downloads the `.deb` only from Discord's official link over HTTPS and checks the package fields before installing. The package isn't signed, so that is a sanity check, not a signature verification. Debian security updates come from unattended-upgrades. ntfy comes from its own repository, whose key fingerprint is checked at setup. unattended-upgrades doesn't upgrade it, so ntfy updates are manual.
- **The bot** is private (Public Bot off), has no permissions, and is in a server with only the user.

## Known limitations

- **Every Discord notification is treated as a DM.** Server mentions and group DMs are forwarded too, if the account's Discord notification settings let them notify. Telling them apart is planned: a server notification's title has the form `green (#channel, category)`, while a DM's title is just the sender's name.
- **Alerts in the first ~10 minutes after a Discord start are skipped**, except calls (see the presence rule). That includes reboots, Discord updates and watchdog restarts.
- **Invisible status hides every platform from the bot**, so with Invisible every DM is forwarded.
- **"Online" doesn't prove the user is looking at that device.** Mobile can also stay online briefly after leaving the Discord app. Coming online also removes the alerts from the phone, even if the user hasn't read them.
- **A tap opens the DM list, not the conversation.** The notification doesn't say which chat it came from.
- **Only alerts still in ntfy's cache can be removed** (24 h by default). Older ones stay until swiped away. With Invisible status, alerts are never removed.

## Sources

- [Discord: Automated user accounts (self-bots)](https://support.discord.com/hc/en-us/articles/115002192352-Automated-User-Accounts-Self-Bots)
- [Discord developer docs: Client Status object](https://docs.discord.com/developers/events/gateway-events#client-status-object)
- [Desktop Notifications Specification (freedesktop.org)](https://specifications.freedesktop.org/notification/latest/)
- [ntfy documentation](https://docs.ntfy.sh/)
- [Cloudflare Tunnel documentation](https://developers.cloudflare.com/cloudflare-one/networks/connectors/cloudflare-tunnel/)
- [discord.py documentation](https://discordpy.readthedocs.io/)
