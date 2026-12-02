# Discord notification proxy: topology

How the [Discord notification proxy](README.md) is laid out on the VM, and how a DM reaches the phone.

## VM filesystem

```text
/opt/discord-notify/
├── bin/                     Scripts (root, 755)
│   ├── discord-forwarder        Notification server, presence check, publish to ntfy, remove alerts
│   ├── discord-presence         Bot watcher, writes run/presence.json
│   ├── discord-watchdog         Restarts Discord after a renderer crash or a stalled start
│   ├── discord-deb-update       Installs a newer official .deb
│   ├── discord-status           Health summary
│   ├── xvfb-start               Xvfb with a fresh X cookie
│   └── wait-display             Waits for the X and bus sockets
├── etc/                     Configuration (root:discord, 750)
│   ├── discord-notify.conf      Forwarder settings
│   ├── presence.conf            User and server IDs
│   ├── ntfy-credentials         Forwarder's ntfy token (root, 600)
│   └── bot-token                Discord bot token (root, 600)
├── system/                  Source copies of units and drop-ins, install-units.sh (root, 755)
├── ntfy/                    server.yml, user.db, cache.db (_ntfy, 750)
├── run/                     Xauthority, session bus socket, presence.json (discord, 700)
├── vnc/                     x11vnc password file (discord, 700)
├── home/                    Home of the discord user: Discord login, app and cache (discord, 700)
└── debs/                    Official Discord .deb files, the two newest kept (root, 755)
```

| Path | Role |
|---|---|
| `etc/ntfy-credentials`, `etc/bot-token` | Secrets. Stay on the VM only, read by systemd `LoadCredential=`. |
| `run/presence.json` | The latest presence decision, rewritten at every change and every 60 s |
| `home/` | The Discord login. Deleting it logs the VM out of Discord. |
| `system/` | Edit units here, then run `install-units.sh` |

## Network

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
        FWD -- "publish, delete (token)" --> NTFY
        NTFY --- CF
    end

    GW -- "DM / call event" --> APP
    GW -- "@red's client_status<br/>(mobile / desktop / web)" --> BOT
    CF -- "outbound tunnel" --> EDGE["Cloudflare edge<br/>HTTPS, public ntfy hostname"]
    EDGE -- "WebSocket subscription" --> PHONE["ntfy app on the phone<br/>(GrapheneOS)"]
    PHONE -. "tap: opens Discord on the phone" .-> GW
```

| Connection | Direction | Address |
|---|---|---|
| Discord app and bot to Discord | outbound | HTTPS and WebSocket, port 443 |
| cloudflared to Cloudflare's edge | outbound | port 7844 |
| cloudflared and the forwarder to ntfy | local | `127.0.0.1:2586` |
| Discord and the forwarder to the session bus | local | `unix:path=/opt/discord-notify/run/bus` |
| Discord to Xvfb | local | display `:99`, Unix socket only |
| x11vnc (on demand) | local | `127.0.0.1:5900`, through an SSH tunnel |
| Administration | inbound | SSH |

No port other than SSH needs to be open to the VM. The phone reaches ntfy through Cloudflare.

## Message flow

```mermaid
sequenceDiagram
    actor Green as @green
    participant GW as Discord gateway
    participant Bot as discord-presence
    participant App as Discord app (VM)
    participant Fwd as discord-forwarder
    participant Ntfy as ntfy
    participant Phone as ntfy app (phone)
    GW-->>Bot: client_status of @red (mobile / desktop / web)
    Bot->>Bot: write presence.json (skip or send)
    Green->>GW: DM or call to @red
    GW->>App: message event
    App->>Fwd: D-Bus Notify(title = sender, text = message)
    Fwd->>Fwd: read presence.json
    alt skip (another device online)
        Fwd->>Fwd: log "skipped (reason)"
    else send
        Fwd->>Ntfy: POST topic discord-dm (token)
        Ntfy-->>Fwd: 200
        Ntfy->>Phone: WebSocket through Cloudflare Tunnel
    end
    Note over Bot,Phone: later, @red opens Discord on the phone (tap or by hand)
    GW-->>Bot: @red is online on mobile
    Bot->>Bot: write presence.json (skip)
    Fwd->>Fwd: read presence.json: user came online
    Fwd->>Ntfy: read cached alerts, DELETE each open one
    Ntfy->>Phone: message_delete (alert removed)
```
