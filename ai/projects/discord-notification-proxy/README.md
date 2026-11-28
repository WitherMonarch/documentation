# Discord notification proxy for phones without Google services

Tested with: Debian 13 (trixie) cloud image, kernel 6.12.118, Discord desktop 1.0.171 (official `.deb`), ntfy 2.11.0 (Debian package), discord.py 2.5.0, dbus-next 0.2.3, cloudflared 2026.11.2, and the ntfy Android app from F-Droid on GrapheneOS. Partially tested: built and tested piece by piece on one VM, not replicated from scratch in one pass. See [Setup](setup.md).

## Purpose

On a phone without Google Play services, such as GrapheneOS without sandboxed Play services, the Discord Android app gets no push notifications. Discord delivers its mobile push notifications through Firebase Cloud Messaging, which needs Google Play services. The app can read and send messages while it's open, but DMs and calls arriving while it's in the background or closed go unnoticed.

This project fills that gap without Google services on the phone and without an unofficial Discord client:

- The **official Discord desktop app** runs headless on a small VM, logged in as the user. It receives DMs like any desktop client and raises desktop notifications.
- A small **forwarder** on the VM receives those notifications and pushes them to a **self-hosted ntfy** server.
- The **ntfy app** on the phone (from F-Droid, no Google services) shows them. The user then opens Discord on the phone to read and reply.
- A **Discord bot**, in a private server with only the user, reports which of the user's devices are online. Alerts are skipped while the user is active on another device, so the phone doesn't buzz for messages the user is already reading.

Examples on this page use colours instead of real user names: `@red` is the account the proxy runs for, and `@green` is someone sending it a DM.

## Architecture

```mermaid
flowchart LR
    subgraph discord_cloud["Discord"]
        GW["Discord gateway"]
    end

    green(["@green sends a DM or calls"]) --> GW

    subgraph vm["VM (Debian 13, headless)"]
        direction TB
        XVFB["Xvfb :99<br/>virtual display, no input"]
        APP["Official Discord desktop app<br/>logged in as @red"]
        BUS["Private D-Bus session bus"]
        FWD["discord-forwarder<br/>notification server"]
        BOT["discord-presence<br/>bot watcher"]
        PJSON[("presence.json")]
        NTFY["ntfy server<br/>127.0.0.1 only"]
        CF["cloudflared"]
        APP --- XVFB
        APP -- "Notify(title, text)" --> BUS --> FWD
        BOT --> PJSON
        FWD -- "check presence" --> PJSON
        FWD -- "publish (token)" --> NTFY
        NTFY --- CF
    end

    GW -- "DM / call event" --> APP
    GW -- "@red's client_status<br/>(mobile / desktop / web)" --> BOT
    CF -- "outbound tunnel" --> EDGE["Cloudflare edge<br/>HTTPS, public ntfy hostname"]
    EDGE -- "WebSocket subscription" --> PHONE["ntfy app on the phone<br/>(GrapheneOS)"]
    PHONE -. "user opens Discord on the phone" .-> GW
```

What happens when `@green` sends `@red` a DM:

1. Discord delivers the message to every client of `@red`, including the desktop app on the VM.
2. The desktop app raises a standard Linux desktop notification over D-Bus (`org.freedesktop.Notifications.Notify`): the title is the sender's name, and the text is the message.
3. No desktop environment is installed, so `discord-forwarder` is the notification server on the VM's session bus and receives the call.
4. The forwarder reads the latest presence decision from `presence.json`:
   - **skip** if `@red` is online on mobile, web or desktop;
   - **send** otherwise, or when the presence data is missing or more than 3 minutes old (fail open).
5. If it sends, it publishes to ntfy on `127.0.0.1` with a write-only token: title = sender, text = message. An incoming call ("green started a call.") becomes **"@green is calling"**.
6. ntfy is reachable from the internet only through a Cloudflare Tunnel, with authentication required. The ntfy app on the phone keeps a WebSocket subscription to the topic and shows the alert, also on mobile data.

## Components

| Component | Runs as | Role |
| --- | --- | --- |
| `discord-xvfb` | `discord` | Xvfb virtual display `:99`, with a random X cookie and `-noreset` |
| `discord-dbus` | `discord` | Private D-Bus session bus shared by Discord and the forwarder |
| `discord` | `discord` | Official Discord desktop app; restarts on any unexpected exit |
| `discord-forwarder` | `discord` | Notification server: presence check, then publish to ntfy |
| `discord-presence` | `discord` | Discord bot (bot token only) that tracks the user's per-platform status |
| `discord-watchdog` | root | Restarts Discord after a renderer crash, or when it hasn't connected 90 s after starting |
| `discord-deb-update` (+ timer) | root | Installs the newest official Discord `.deb` at boot (before Discord) and daily |
| `discord-vnc` | `discord` | On demand only: x11vnc on `127.0.0.1`, used over an SSH tunnel to log in once |
| `ntfy` | `_ntfy` | ntfy server (Debian package), listening on `127.0.0.1`, deny-all by default |
| `cloudflared` | root | Cloudflare Tunnel that publishes ntfy over HTTPS |

Everything custom lives in `/opt/discord-notify`: scripts, configuration, the Discord profile (the `discord` user's home), ntfy's data and source copies of every file installed outside `/opt`. Full listings are in [Components](components.md).

## Design

- **Official clients only.** The VM runs the unmodified Discord desktop app with the user's normal login. Presence comes from an official bot account in a private server. The user token is never read, copied or used, and nothing sends fake input to Discord.
- **The presence rule.** Discord tells bots one status per platform type (`mobile`, `desktop`, `web`), not per session, and the VM itself counts as `desktop`. An alert is skipped whenever any platform is `online`. That includes the VM's own first ~10 minutes after Discord starts, before Discord switches it to Idle. Calls are the exception: they are still sent during that window.
- **Idle by itself.** The virtual display never gets input, so Discord on the VM goes Idle 10 minutes after it starts (measured: 10 min 9 s after connecting). Notification sounds must be turned off in the VM's Discord settings: with sounds on, every notification reset the display's idle timer and kept the VM Online.
- **No message text on disk.** The forwarder keeps unsent alerts in memory only, retries for up to 10 minutes if ntfy is unreachable, and logs only "forwarded" or "skipped (reason)".
- **Keeps itself running.** Discord, the bot and the forwarder start at boot without a desktop login. The Discord login survives reboots, and the `.deb` and the app update themselves without user action. A watchdog covers two failure modes seen in testing: a renderer crash that leaves a blank window, and an occasional hang on the splash screen.
- **Small footprint.** 1 vCPU and 2 GB RAM (Discord peaks at about 1.5 GB while starting, then settles at about 450–700 MB), a 1 GB swap file, a 16 GB disk, and the journal capped at 100 MB.

## Limitations

- **Every Discord notification is treated as a DM.** Server mentions and group DMs are forwarded too, if the account's Discord notification settings let them notify. Telling them apart is planned: a server notification's title has the form `green (#channel, category)`, while a DM's title is just the sender's name.
- **Alerts in the first ~10 minutes after a Discord start are skipped**, except calls (see the presence rule). That includes reboots, Discord updates and watchdog restarts.
- **Invisible status hides every platform from the bot**, so with Invisible every DM is forwarded.
- **"Online" doesn't prove the user is looking at that device.** Mobile can also stay online briefly after leaving the Discord app.
- **Cloudflare can read the alert text in transit**, because it terminates TLS for the tunnel. Set `CONTENT=sender` or `CONTENT=generic` in the forwarder's configuration to send less.
- **Account risk.** Discord forbids automating user accounts. This setup runs the official client unmodified and uses a separate bot for presence, but running a logged-in client around the clock is the user's own risk.

## Related pages

- [Setup](setup.md): every command to build it, verify it, run it day to day and remove it
- [Components](components.md): every script, unit and configuration file

## Sources

- [Discord: Automated user accounts (self-bots)](https://support.discord.com/hc/en-us/articles/115002192352-Automated-User-Accounts-Self-Bots)
- [Discord developer docs: Client Status object](https://docs.discord.com/developers/events/gateway-events#client-status-object)
- [Desktop Notifications Specification (freedesktop.org)](https://specifications.freedesktop.org/notification/latest/)
- [ntfy documentation](https://docs.ntfy.sh/)
- [Cloudflare Tunnel documentation](https://developers.cloudflare.com/cloudflare-one/networks/connectors/cloudflare-tunnel/)
- [discord.py documentation](https://discordpy.readthedocs.io/)
