# Discord forwarder

Script for the [Discord notification proxy](README.md). Install it as `/opt/discord-notify/bin/discord-forwarder` (root:root, mode `755`). It runs as the `discord` user from [`discord-forwarder.service`](systemd-units.md#discord-forwarderservice), reads its settings from [`discord-notify.conf`](discord-notify.conf.example) and the ntfy token through systemd `LoadCredential=`, and contains no site-specific values.

What it does:

| Step | Behaviour |
|---|---|
| Receive | Owns `org.freedesktop.Notifications` on the private session bus, so every `Notify` call from Discord reaches it |
| Decide | Reads `run/presence.json` from [`discord-presence`](discord-presence.md). Missing data, or data older than `PRESENCE_MAX_AGE`, means send (fail open) |
| Calls | A body matching `<name> started a call.` becomes **"@<name> is calling"**, and is sent even when the only online desktop may be the VM itself |
| Publish | JSON to ntfy over loopback: title = sender, text = message, or less per `CONTENT`. Every alert carries the click link `https://discord.com/channels/@me`, so tapping it opens Discord at the DM list |
| Clean up | When the user comes online on another device, deletes (or clears) the alerts still on the phone, per `CLEAR_ON_ONLINE` |
| Retry | In-memory queue (at most 50), backoff 5 s to 60 s, gives up after `RETRY_FOR` seconds |
| Log | Only `queued` / `skipped` / `forwarded` / retry lines with the reason, and a count of deleted alerts, never message text |

## Tap to open Discord

The click link opens Discord's DM list, not a specific chat: Discord's desktop notification doesn't say which conversation it came from. On the phone, Discord must be allowed to open `discord.com` links, or the tap opens the browser (see [Setup: Phone](setup.md#7-phone)). Links with the `discord://` scheme didn't work with the tested Android client ("No activity found to handle").

## Removing alerts when the user comes online

Android doesn't let one app dismiss another app's notifications, so the forwarder does it through ntfy. It needs ntfy server **2.16.0 or newer** and the ntfy Android app **1.22.2 or newer**, which added updating and deleting notifications.

- Every 5 s it reads `presence.json`. When the user goes from not online to online (mobile, web or another desktop, but not "desktop online, may be the VM" after a Discord start), it reads the topic's cached messages (`GET /<topic>/json?poll=1&since=all`) and removes every alert not already removed.
- `CLEAR_ON_ONLINE=delete` (default) sends `DELETE /<topic>/<id>`: the alert disappears from the notification shade and from the ntfy app's list. `clear` sends `PUT /<topic>/<id>/clear`: it disappears from the shade and stays in the app, marked as read. `off` leaves alerts alone.
- It works whether the user opens Discord by tapping an alert or by hand, and with `PRESENCE_RULE=off` too.
- Nothing is kept in memory, so a restart loses nothing. Only alerts still in ntfy's cache can be removed, so `cache-duration` in [`server.yml`](server.yml.example) is also how far back it reaches (12h, 24h or 48h; default 24h).
- The forwarder's ntfy account needs **read-write** on the topic to read the cache.
- ntfy rate-limits bursts of requests. If it answers HTTP 429, the forwarder stops and continues a minute later, as long as the user is still online. A few alerts at a time never get near the limit; a first start with a full cache can take a few minutes.

```python
#!/usr/bin/python3
"""Discord DM forwarder: freedesktop notification server on the shared session bus.

Owns org.freedesktop.Notifications on unix:path=/opt/discord-notify/run/bus. Every Notify call
from Discord becomes an ntfy message (title = sender, text = message, per CONTENT), unless the
presence rule says another device of the user is online. Incoming calls become
"@<name> is calling" and are sent even when the only "online" desktop may be the VM itself
(its first ~10 minutes after a Discord start). When the user comes online on another device,
it deletes (or clears) the alerts still on the phone, found in ntfy's message cache
(CLEAR_ON_ONLINE). Nothing is written to disk; the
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
CLEAR_ON_ONLINE = C.get("CLEAR_ON_ONLINE", "delete")  # delete | clear | off
CLICK_URL = "https://discord.com/channels/@me"
TOKEN = kv(CRED)["NTFY_TOKEN"]

queue: asyncio.Queue = asyncio.Queue(maxsize=50)
# Discord's incoming-call notification body, e.g. "green started a call."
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


def user_online():
    """True when presence says another device of the user is online (not the VM after a start).

    Independent of PRESENCE_RULE, so clearing also works when every alert is forwarded."""
    try:
        with open(PRESENCE) as f:
            st = json.load(f)
    except Exception:
        return False
    if time.time() - st.get("updated", 0) > PRESENCE_MAX_AGE:
        return False
    d = st.get("decision", "")
    return d.startswith("skip") and not d.startswith("skip (desktop online, may be the VM")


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
                    payload = {"topic": TOPIC, "title": title, "message": text, "tags": ["speech_balloon"], "click": CLICK_URL}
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


async def open_alerts(http, headers):
    """Sequence IDs of cached alerts on the topic not yet deleted (or cleared, in clear mode)."""
    async with http.get(f"{NTFY_URL}/{TOPIC}/json", params={"poll": "1", "since": "all"}, headers=headers) as r:
        if r.status != 200:
            raise RuntimeError(f"poll HTTP {r.status}")
        if r.headers.get("X-Messages-Truncated") == "1":
            print("cache poll truncated by ntfy, older alerts not seen", flush=True)
        text = await r.text()
    pending = {}
    for line in text.splitlines():
        if not line.strip():
            continue
        ev = json.loads(line)
        sid = ev.get("sequence_id") or ev.get("id")
        kind = ev.get("event")
        if kind == "message":
            pending[sid] = True
        elif kind == "message_delete" or (kind == "message_clear" and CLEAR_ON_ONLINE == "clear"):
            pending.pop(sid, None)
    return list(pending)


async def clearer():
    """On each change from 'user not online' to 'user online', delete or clear the open alerts."""
    if CLEAR_ON_ONLINE not in ("delete", "clear"):
        return
    done = {"delete": "deleted", "clear": "cleared"}[CLEAR_ON_ONLINE]
    headers = {"Authorization": f"Bearer {TOKEN}"}
    was_online, retry_at = False, 0.0
    async with aiohttp.ClientSession(timeout=aiohttp.ClientTimeout(total=15)) as http:
        while True:
            if not user_online():
                was_online = False
            elif not was_online and time.time() >= retry_at:
                try:
                    ids = await open_alerts(http, headers)
                    ok = 0
                    for sid in ids:
                        if CLEAR_ON_ONLINE == "delete":
                            req = http.delete(f"{NTFY_URL}/{TOPIC}/{sid}", headers=headers)
                        else:
                            req = http.put(f"{NTFY_URL}/{TOPIC}/{sid}/clear", headers=headers)
                        async with req as r:
                            if r.status == 200:
                                ok += 1
                            elif r.status == 429:
                                print(f"{CLEAR_ON_ONLINE}: rate-limited by ntfy (HTTP 429), continuing later", flush=True)
                                break
                            else:
                                print(f"{CLEAR_ON_ONLINE} {sid}: HTTP {r.status}", flush=True)
                    print(f"user online: {done} {ok} of {len(ids)} open alert(s)", flush=True)
                    if ok == len(ids):
                        was_online = True
                    else:
                        retry_at = time.time() + 60
                except Exception as e:
                    print(f"user online: {CLEAR_ON_ONLINE} failed ({type(e).__name__}: {e}), retrying in 60s", flush=True)
                    retry_at = time.time() + 60
            await asyncio.sleep(5)


async def main():
    bus = await MessageBus(bus_address=BUS).connect()
    bus.export("/org/freedesktop/Notifications", Notifications())
    reply = await bus.request_name("org.freedesktop.Notifications")
    if reply != RequestNameReply.PRIMARY_OWNER:
        raise SystemExit(f"could not own org.freedesktop.Notifications: {reply}")
    print(f"forwarder ready: topic={TOPIC} content={CONTENT} presence_rule={'on' if PRESENCE_RULE else 'off'} "
          f"clear_on_online={CLEAR_ON_ONLINE}", flush=True)
    loop = asyncio.get_running_loop()
    loop.create_task(sender())
    loop.create_task(clearer())
    await bus.wait_for_disconnect()


asyncio.run(main())
```
