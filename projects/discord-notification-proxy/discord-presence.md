# Discord presence watcher

Script for the [Discord notification proxy](README.md). Install it as `/opt/discord-notify/bin/discord-presence` (root:root, mode `755`). It runs as the `discord` user from [`discord-presence.service`](systemd-units.md#discord-presenceservice), reads the user and server IDs from [`presence.conf`](presence.conf.example) and the bot token through systemd `LoadCredential=`, and contains no site-specific values.

It connects as an official bot account with the **Presence Intent** and **Server Members Intent**, tracks one user's `client_status` (`mobile`, `desktop`, `web`) in a private server, and writes the decision to `/opt/discord-notify/run/presence.json` for the [forwarder](discord-forwarder.md). It never sends anything to Discord.

| Condition | Decision |
|---|---|
| Bot disconnected | send (fail open) |
| `mobile` or `web` online | skip |
| `desktop` online, VM display idle for 11 min or more | skip (another desktop) |
| `desktop` online, VM display recently active | skip (may be the VM; calls are still sent) |
| Otherwise | send |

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
