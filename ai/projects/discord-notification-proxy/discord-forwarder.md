# Discord forwarder

Script for the [Discord notification proxy](README.md). Install it as `/opt/discord-notify/bin/discord-forwarder` (root:root, mode `755`). It runs as the `discord` user from [`discord-forwarder.service`](systemd-units.md#discord-forwarderservice), reads its settings from [`discord-notify.conf`](discord-notify.conf.example) and the ntfy token through systemd `LoadCredential=`, and contains no site-specific values.

What it does:

| Step | Behaviour |
|---|---|
| Receive | Owns `org.freedesktop.Notifications` on the private session bus, so every `Notify` call from Discord reaches it |
| Decide | Reads `run/presence.json` from [`discord-presence`](discord-presence.md). Missing data, or data older than `PRESENCE_MAX_AGE`, means send (fail open) |
| Calls | A body matching `<name> started a call.` becomes **"@<name> is calling"**, and is sent even when the only online desktop may be the VM itself |
| Publish | JSON to ntfy over loopback: title = sender, text = message, or less per `CONTENT` |
| Retry | In-memory queue (at most 50), backoff 5 s to 60 s, gives up after `RETRY_FOR` seconds |
| Log | Only `queued` / `skipped` / `forwarded` / retry lines with the reason, never message text |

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
