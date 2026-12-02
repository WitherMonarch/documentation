# Setup: replicating the Discord notification proxy

**Status: partially tested.** Every command here was run on a Debian 13 VM, except the steps marked **Unverified**, but while the project was being built, not top to bottom in one pass. Steps done in web dashboards (Proxmox, Cloudflare, Discord Developer Portal) are described from what was used. Their menu names may have changed.

Already running an earlier version of this setup? See [Upgrading an existing install](upgrade.md).

Something similar should also work, for example another Debian-based distribution or a different reverse proxy instead of Cloudflare Tunnel. It hasn't been tested.

## Placeholders

| Placeholder | Meaning |
|---|---|
| `<vm-address>` | LAN address of the VM (DHCP is fine; nothing on the VM depends on it) |
| `<vm-user>` | your SSH user on the VM, with sudo |
| `<ntfy-hostname>` | public hostname of the ntfy tunnel, e.g. `ntfy.example.com` |
| `<your-user-id>` | your Discord user ID |
| `<private-server-id>` | ID of the private Discord server that holds the bot |

Get Discord IDs by turning on **Settings → Advanced → Developer Mode**, then right-click → **Copy User ID** / **Copy Server ID**.

The ntfy topic is `discord-dm` throughout. The forwarder's ntfy account is called `forwarder` and the phone's is called `phone`. You can rename any of them, as long as the configuration matches.

Unless noted, run the commands on the VM as root (`sudo -i`).

## Contents

1. [VM](#1-vm)
2. [Base system](#2-base-system)
3. [Directories and service user](#3-directories-and-service-user)
4. [Packages and Discord](#4-packages-and-discord)
5. [ntfy](#5-ntfy)
6. [Cloudflare Tunnel](#6-cloudflare-tunnel)
7. [Phone](#7-phone)
8. [Discord bot for presence](#8-discord-bot-for-presence)
9. [Scripts, configuration and units](#9-scripts-configuration-and-units)
10. [Log in to Discord once](#10-log-in-to-discord-once)
11. [Verify](#11-verify)
12. [Day-to-day operation](#12-day-to-day-operation)
13. [Troubleshooting](#13-troubleshooting)

## 1. VM

**Unverified as written.** The tested VM was created by hand.

- Create a Debian 13 **generic** cloud-image VM with 1 vCPU, 2 GB RAM and 16 GB disk, plus your SSH key and user through cloud-init. See [Cloud images with cloud-init on Proxmox](../../../guides/proxmox/cloud-image.md).
- Use the generic image, not `genericcloud`. The generic kernel is the one tested here.
- If you rename the VM in Proxmox later, cloud-init may treat the next boot as a new instance. Its SSH host keys then change, and SSH clients warn about it. Discord isn't affected.

From your PC:

```
ssh <vm-user>@<vm-address>
sudo -i
```

## 2. Base system

```
apt-get update && apt-get -y upgrade

# 1 GB swap file: Discord peaks at about 1.5 GB while starting
fallocate -l 1G /swapfile
chmod 600 /swapfile
mkswap /swapfile
swapon /swapfile
cp /etc/fstab /etc/fstab.orig
echo '/swapfile none swap sw 0 0' >> /etc/fstab
```

The journal cap (100 MB) and `vm.swappiness = 10` are installed in step 9.

## 3. Directories and service user

Everything custom lives in `/opt/discord-notify`. The `discord` system user's home, which holds the Discord login, app and cache, is in there too, so no file depends on a personal account.

```
install -d -o root -g root -m 755 /opt/discord-notify /opt/discord-notify/bin /opt/discord-notify/system /opt/discord-notify/debs
useradd --system --home-dir /opt/discord-notify/home --no-create-home --shell /usr/sbin/nologin --user-group discord
install -d -o discord -g discord -m 700 /opt/discord-notify/home /opt/discord-notify/run /opt/discord-notify/vnc
install -d -o root -g discord -m 750 /opt/discord-notify/etc
```

## 4. Packages and Discord

```
apt-get install -y --no-install-recommends \
    xvfb x11vnc xauth dbus-daemon fonts-dejavu-core libpulse0 x11-apps xprintidle \
    python3-discord python3-dbus-next needrestart logrotate curl

# Official Discord .deb: the download link redirects to the current version
curl -fL -o /opt/discord-notify/debs/discord.deb.part 'https://discord.com/api/download?platform=linux&format=deb'
dpkg-deb -f /opt/discord-notify/debs/discord.deb.part Package Version Maintainer    # expect: discord, <version>, Discord Maintainer Team
# versioned name, so discord-deb-update's cleanup (keeps the two newest discord-*.deb) covers it
V=$(dpkg-deb -f /opt/discord-notify/debs/discord.deb.part Version)
mv /opt/discord-notify/debs/discord.deb.part "/opt/discord-notify/debs/discord-$V.deb"
apt-get install -y --no-install-recommends "/opt/discord-notify/debs/discord-$V.deb"
```

- **`libpulse0` is required.** Without it, Discord shows "your Discord installation is corrupt" after login.
- The `.deb` is only a launcher (about 5 MB). On first start it downloads the Discord app into `/opt/discord-notify/home/.config/discord` (about 640 MB) and updates it there afterwards.
- `discord-deb-update` (step 9) installs newer `.deb` versions automatically.

## 5. ntfy

Debian 13's own `ntfy` package is 2.11, too old for removing alerts from the phone (that needs 2.16.0 or newer). Install ntfy from its official apt repository instead.

**Partially tested.** The repository, key and package were set up on the tested VM as an [upgrade](upgrade.md) from the Debian package, not as a fresh install. The `_ntfy` user below is the one the Debian package created there.

Check the repository key before trusting it. Its fingerprint must be `55BA 774A 6F5E E674 31E4 B6B7 CFDB 962D 4F1E C4AF`, as published in the [ntfy install docs](https://docs.ntfy.sh/install/). The Debian cloud image has no `gpg`, so check the file on a machine that has it, or install `gpg` first.

```
install -d -m 755 /etc/apt/keyrings
curl -fsSL -o /etc/apt/keyrings/ntfy.gpg https://archive.ntfy.sh/apt/keyring.gpg
gpg --show-keys --with-fingerprint /etc/apt/keyrings/ntfy.gpg     # 55BA 774A 6F5E E674 31E4  B6B7 CFDB 962D 4F1E C4AF
echo 'deb [arch=amd64 signed-by=/etc/apt/keyrings/ntfy.gpg] https://archive.ntfy.sh/apt stable main' > /etc/apt/sources.list.d/ntfy.list
apt-get update
apt-cache policy ntfy     # candidate from archive.ntfy.sh, 2.16.0 or newer
```

`unattended-upgrades` only installs updates from Debian's own origins, so ntfy from this repository is never upgraded automatically. Upgrade it by hand (`apt-get install ntfy`) when you want a new version.

Mask the service **before** installing the package, so it never starts with the open default configuration. ntfy runs as `_ntfy` (set in the drop-in below), so create that user:

```
systemctl mask ntfy.service
apt-get install -y --no-install-recommends ntfy
id _ntfy || useradd --system --no-create-home --home-dir /nonexistent --shell /usr/sbin/nologin --user-group _ntfy
install -d -o _ntfy -g _ntfy -m 750 /opt/discord-notify/ntfy
```

The package also creates an `ntfy` user, which stays unused.

Create `/opt/discord-notify/ntfy/server.yml` (root:_ntfy, 640) with the contents of [`server.yml.example`](server.yml.example). Leave `base-url` for step 6.

```
install -o root -g _ntfy -m 640 /dev/stdin /opt/discord-notify/ntfy/server.yml <<'EOF'
(paste server.yml.example)
EOF
```

Point the packaged unit at that file, run it as `_ntfy`, and start it:

```
cat > /opt/discord-notify/system/ntfy-override.conf <<'EOF'
[Service]
User=_ntfy
Group=_ntfy
ExecStart=
ExecStart=/usr/bin/ntfy serve --no-log-dates --config /opt/discord-notify/ntfy/server.yml
EOF
install -d -m 755 /etc/systemd/system/ntfy.service.d
install -m 644 /opt/discord-notify/system/ntfy-override.conf /etc/systemd/system/ntfy.service.d/override.conf
systemctl unmask ntfy.service
systemctl daemon-reload
systemctl enable --now ntfy.service

systemctl show ntfy -p User                                                 # User=_ntfy
curl -s http://127.0.0.1:2586/v1/health                                    # {"healthy":true,...}
curl -s -o /dev/null -w '%{http_code}\n' -d test http://127.0.0.1:2586/probe  # 403: anonymous access is denied
```

Create the two accounts. Each `user add` prompts for a password. Always pass `--config`, because the default path `/etc/ntfy/server.yml` isn't used.

```
C=/opt/discord-notify/ntfy/server.yml
ntfy user   --config $C add phone
ntfy access --config $C phone discord-dm read-only

# forwarder: random password that is never stored; only its token is used.
# read-write: it publishes alerts, and reads the cache to remove them when you come online
NTFY_PASSWORD="$(head -c 32 /dev/urandom | base64 | tr -dc A-Za-z0-9 | head -c 32)" ntfy user --config $C add forwarder
ntfy access --config $C forwarder discord-dm read-write

# token straight into a root-only file, never shown on screen
TOK=$(ntfy token --config $C add forwarder 2>&1 | grep -o 'tk_[A-Za-z0-9]*' | head -1)
printf 'NTFY_TOKEN=%s\n' "$TOK" | install -o root -g root -m 600 /dev/stdin /opt/discord-notify/etc/ntfy-credentials
unset TOK
ntfy access --config $C
```

Test publishing with the token. The header is passed on stdin, so the token never appears in the process list:

```
hdr() { . /opt/discord-notify/etc/ntfy-credentials; printf 'Authorization: Bearer %s\n' "$NTFY_TOKEN"; }
hdr | curl -s -o /dev/null -w '%{http_code}\n' -H @- -H 'Title: Test' -d 'setup test' http://127.0.0.1:2586/discord-dm   # 200
hdr | curl -s -o /dev/null -w '%{http_code}\n' -H @- -d x http://127.0.0.1:2586/other-topic                               # 403
hdr | curl -s -o /dev/null -w '%{http_code}\n' -H @- 'http://127.0.0.1:2586/discord-dm/json?poll=1'                        # 200 (read access)
```

## 6. Cloudflare Tunnel

**Unverified as written.** On the tested VM, the tunnel was set up by hand. Check the commands against Cloudflare's current documentation.

1. In the Cloudflare Zero Trust dashboard, create a tunnel (**Networks → Tunnels**, connector type cloudflared).
2. Install `cloudflared` on the VM from Cloudflare's apt repository. The tested VM uses the repository line below.

   ```
   install -d -m 755 /usr/share/keyrings
   curl -fsSL https://pkg.cloudflare.com/cloudflare-main.gpg -o /usr/share/keyrings/cloudflare-main.gpg
   echo 'deb [signed-by=/usr/share/keyrings/cloudflare-main.gpg] https://pkg.cloudflare.com/cloudflared any main' > /etc/apt/sources.list.d/cloudflared.list
   apt-get update && apt-get install -y cloudflared
   ```

3. Register the connector with the install command the dashboard shows (`cloudflared service install <tunnel-token>`). The tunnel token ends up in cloudflared's systemd unit, so don't paste that unit anywhere.
4. In the tunnel, add a public hostname `<ntfy-hostname>` with service **HTTP** → `127.0.0.1:2586`.

Then set the public URL in ntfy:

```
sed -i 's|^# base-url:.*|base-url: "https://<ntfy-hostname>"|' /opt/discord-notify/ntfy/server.yml
grep '^base-url' /opt/discord-notify/ntfy/server.yml
systemctl restart ntfy

curl -s https://<ntfy-hostname>/v1/health                                     # {"healthy":true}
curl -s -o /dev/null -w '%{http_code}\n' -d x https://<ntfy-hostname>/discord-dm  # 403
```

Cloudflare terminates TLS, so it can read alert text in transit. If that matters, set `CONTENT=sender` or `CONTENT=generic` in step 9.

## 7. Phone

Tested on GrapheneOS with ntfy from F-Droid. Removing alerts from the phone needs the ntfy app **1.22.2 or newer** (Settings → About).

1. Install **F-Droid** from `https://f-droid.org` (only from the official site), then install **ntfy** from F-Droid.
2. Allow notifications.
3. **Settings → Manage users → add:** server `https://<ntfy-hostname>`, user `phone`, and its password.
4. **+ (subscribe):** topic `discord-dm`, **Use another server** `https://<ntfy-hostname>`.
5. If the app suggests switching to WebSockets, accept. It worked through the tunnel.
6. Test from the VM with the `hdr | curl …` command in step 5. Delivery worked:
   - locked and unlocked;
   - on Wi-Fi and on LTE;
   - with the default battery setting. Set **Unrestricted** only if alerts go missing after long idle periods.
7. **Tap to open Discord:** Android **Settings → Apps → (your Discord app) → Open by default**: turn on **Open supported links** and add `discord.com`. Without it, tapping an alert opens `https://discord.com/channels/@me` in the browser. This was needed for a Discord client signed differently from the official one; the official app may already claim these links.

## 8. Discord bot for presence

The bot only reads your per-platform status (`mobile` / `desktop` / `web`) in a server where you are the only other member. It needs no permissions.

1. Go to `https://discord.com/developers/applications` and create a **New Application**.
2. **Installation:** set **Install Link** to **None**. Otherwise you can't turn off Public Bot.
3. **Bot:**
   - Turn off **Public Bot**.
   - Turn on **Presence Intent** and **Server Members Intent**.
   - **Reset Token** and copy it. The client secret and public key aren't needed.
4. In Discord, create a private server with only yourself.
5. **OAuth2 → URL Generator:**
   - Scope: `bot`.
   - Integration type: **Guild Install**.
   - Bot permissions: **none**.
   - Open the URL in a browser and add the bot to the private server.
6. On the VM, store the token without it showing on screen, and set the IDs:

```
bash -c 'umask 077; read -r -s -p "Bot token: " t; echo; printf "DISCORD_BOT_TOKEN=%s\n" "$t" > /opt/discord-notify/etc/bot-token; unset t'
chown root:root /opt/discord-notify/etc/bot-token; chmod 600 /opt/discord-notify/etc/bot-token

install -o root -g discord -m 640 /dev/stdin /opt/discord-notify/etc/presence.conf <<'EOF'
WATCH_USER_ID=<your-user-id>
GUILD_ID=<private-server-id>
EOF
```

## 9. Scripts, configuration and units

Create every file listed below with the contents from its page, using this pattern:

```
install -o <owner> -g <group> -m <mode> /dev/stdin <path> <<'EOF'
(paste the file from its page)
EOF
```

| Path | Owner:group | Mode | Contents |
|---|---|---|---|
| `/opt/discord-notify/bin/xvfb-start` | root:root | 755 | [Display helpers](display-helpers.md) |
| `/opt/discord-notify/bin/wait-display` | root:root | 755 | [Display helpers](display-helpers.md) |
| `/opt/discord-notify/bin/discord-forwarder` | root:root | 755 | [Forwarder](discord-forwarder.md) |
| `/opt/discord-notify/bin/discord-presence` | root:root | 755 | [Presence watcher](discord-presence.md) |
| `/opt/discord-notify/bin/discord-watchdog` | root:root | 755 | [Watchdog](discord-watchdog.md) |
| `/opt/discord-notify/bin/discord-deb-update` | root:root | 755 | [.deb updater](discord-deb-update.md) |
| `/opt/discord-notify/bin/discord-status` | root:root | 755 | [Status script](discord-status.md) |
| `/opt/discord-notify/etc/discord-notify.conf` | root:discord | 640 | [`discord-notify.conf.example`](discord-notify.conf.example) |
| `/opt/discord-notify/system/*.service`, `*.timer`, `*.conf` | root:root | 644 | [systemd units and drop-ins](systemd-units.md) |
| `/opt/discord-notify/system/install-units.sh` | root:root | 755 | [systemd units and drop-ins](systemd-units.md#install-unitssh) |

In `discord-status`, replace `<ntfy-hostname>` with yours.

Install and enable everything. `install-units.sh` copies the units and the ntfy, journald, needrestart and sysctl drop-ins, applies `vm.swappiness`, reloads systemd and enables the services. `discord-vnc` stays on demand.

```
/opt/discord-notify/system/install-units.sh
systemctl restart systemd-journald
systemctl start discord-xvfb discord-dbus discord-forwarder discord-presence discord-deb-update.timer
systemctl start discord discord-watchdog
journalctl -u discord-presence -n 5 --no-pager    # "connected as bot ..." and a [ready] line
journalctl -u discord-forwarder -n 3 --no-pager   # "forwarder ready: topic=discord-dm content=full presence_rule=on clear_on_online=delete"
```

Discord now waits at its login screen.

What the pieces do:

- `discord-deb-update` runs before every Discord start and once a day. It installs a newer official `.deb` if there is one, and waits up to 10 minutes for apt's lock.
- `unattended-upgrades` (enabled on the Debian cloud image) installs Debian security updates in the early morning: Debian's `apt-daily-upgrade.timer` fires at 06:00 plus a random delay of up to 1 hour, so between about 06:00 and 07:00. needrestart then restarts services using outdated libraries automatically, but never `discord-xvfb` or `discord-dbus`.

## 10. Log in to Discord once

On the VM, set a VNC password (it prompts) and start VNC:

```
sudo -u discord x11vnc -storepasswd /opt/discord-notify/vnc/passwd
systemctl start discord-vnc
```

On your PC, in two terminals:

```
ssh -4 -N -L 5900:127.0.0.1:5900 <vm-user>@<vm-address>      # terminal 1, leave running
sudo apt install tigervnc-viewer                              # once (Mint/Ubuntu)
vncviewer -ViewOnly=0 127.0.0.1::5900                         # terminal 2: two colons = port
```

- If `ssh` says it **cannot listen to port 5900**, something on your PC already uses it. Use `-L 5901:127.0.0.1:5900` and `vncviewer 127.0.0.1::5901`.
- TigerVNC can remember **view only** from an earlier session. If clicks don't register, start it with `-ViewOnly=0`, or press F8 → Options → Input.
- Use `-ViewOnly` when you only want to look: input wakes the VM's Discord from Idle.

In Discord on the VM:

1. Log in with the QR code from the phone, or with email and password.
2. **User Settings → Notifications:**
   - Keep **Enable Desktop Notifications** on.
   - Turn **off every notification sound**. With sounds on, each notification resets the VM's idle timer, so the VM never goes Idle and every alert is skipped. These settings are per device, so your phone and PC keep theirs.
3. Leave the window on the **Friends** tab. Discord doesn't notify for the conversation that is open.

Close the viewer, stop the tunnel with Ctrl+C, then on the VM:

```
systemctl stop discord-vnc
```

## 11. Verify

```
/opt/discord-notify/bin/discord-status
```

Expect:

- every service `active`, except `discord-vnc` (`inactive`, on demand), and "all required services active";
- gateway `SESSION_ESTABLISHED`, logged in;
- updater "up to date";
- ntfy healthy locally and through the tunnel.

**Presence.** Close Discord on your PC and phone, then watch:

```
journalctl -u discord-presence -f -o short-precise
```

About **10 minutes** after Discord started (or after the last VNC input), `desktop=idle` appears with "would send". Measured: 10 min 9 s after Discord connected.

**Forwarding, end to end, without Discord.** This puts a fake notification on the bus the same way Discord does:

```
cat > /tmp/ntest.py <<'EOF'
import asyncio
from dbus_next.aio import MessageBus
from dbus_next import Message
async def m():
    bus = await MessageBus(bus_address="unix:path=/opt/discord-notify/run/bus").connect()
    await bus.call(Message(destination="org.freedesktop.Notifications", path="/org/freedesktop/Notifications",
        interface="org.freedesktop.Notifications", member="Notify", signature="susssasa{sv}i",
        body=["test", 0, "", "Pipeline test", "Forwarder test (not a real DM)", [], {}, -1]))
asyncio.run(m())
EOF
sudo -u discord python3 /tmp/ntest.py; rm -f /tmp/ntest.py
journalctl -u discord-forwarder -n 3 --no-pager    # "queued, send (...)" then "forwarded", or "skipped, skip (...)"
```

**Real DMs.** From a second Discord account:

| Situation | Expected result |
|---|---|
| Your PC and phone Discord closed, VM Idle | DM arrives: title = sender, text = message |
| Discord open on your PC | DM is skipped (`skip (desktop online, VM idle so another desktop)`) |
| A call, PC and phone Discord closed | "@sender is calling" |
| Tap an alert | Discord opens at the DM list |
| Alerts on the phone, then open Discord on the phone | Within about 10 s of Discord showing you online, the alerts disappear; the forwarder logs `user online: deleted N of N open alert(s)` |

**Reboot.**

```
systemctl reboot
# after it is back:
journalctl -b -o short-precise -u discord-deb-update -u discord | grep -E 'Started|Finished|discord-deb-update:|\[READY\]'
```

The updater should finish before Discord starts, and Discord should be `READY` within seconds, still logged in. Alerts in the first ~10 minutes after boot are skipped, except calls.

## 12. Day-to-day operation

| Task | Command |
|---|---|
| Health summary | `sudo /opt/discord-notify/bin/discord-status` |
| Alerts sent and skipped | `journalctl -u discord-forwarder -f` (no message text is logged) |
| Your device status | `journalctl -u discord-presence -f` |
| Restart Discord | `systemctl restart discord` (Online again for ~10 min, alerts skipped meanwhile) |
| Change alert content | edit `CONTENT=full\|sender\|generic` in `/opt/discord-notify/etc/discord-notify.conf`, then `systemctl restart discord-forwarder` |
| Forward everything (no presence check) | `PRESENCE_RULE=off` in the same file, then restart the forwarder |
| What happens to alerts when you come online | `CLEAR_ON_ONLINE=delete` (default: gone from the phone and the ntfy app), `clear` (gone from the shade, kept in the app as read) or `off` in the same file, then restart the forwarder |
| How long ntfy keeps alerts | `cache-duration` in `/opt/discord-notify/ntfy/server.yml`: `12h`, `24h` (default) or `48h`, then `systemctl restart ntfy`. Longer gives an offline phone more time to catch up and lets older alerts be removed, but keeps alert text on the VM's disk longer |
| Look at the screen | step 10 with `vncviewer -ViewOnly 127.0.0.1::5900` |
| Screenshot without VNC | `sudo -u discord env DISPLAY=:99 XAUTHORITY=/opt/discord-notify/run/Xauthority xwd -root -silent > /tmp/screen.xwd` |
| Idle time of the VM's display | `sudo -u discord env DISPLAY=:99 XAUTHORITY=/opt/discord-notify/run/Xauthority xprintidle` (ms) |
| Change the phone's ntfy password | `ntfy user --config /opt/discord-notify/ntfy/server.yml change-pass phone` |
| Reinstall units after editing a source copy | `/opt/discord-notify/system/install-units.sh` |

## 13. Troubleshooting

| Symptom | Cause and fix |
|---|---|
| "Your Discord installation is corrupt" | `libpulse0` missing: `apt-get install libpulse0 && systemctl restart discord` |
| Stuck on the "Starting…" splash, nothing in the log after `[FAST CONNECT]` | A fresh Xvfb without `-noreset` (check `xvfb-start`). The watchdog restarts Discord after 90 s. |
| Blank or white window, `render-process-gone` in the log | Renderer crash, seen right after some starts. The watchdog restarts Discord within seconds. |
| VM never goes Idle; every alert says "desktop online, may be the VM" | Notification sounds are on in the VM's Discord (step 10), or something sends input to Xvfb. Check with `xprintidle`. |
| Alerts skipped with "desktop online, VM idle so another desktop" | Discord is open on another computer. That's the intended behaviour. |
| `discord-presence` reports everything `offline` | Presence Intent or Server Members Intent is off, or the IDs in `presence.conf` are wrong. |
| Nothing reaches the phone, `forwarder` log says "forwarded" | Check the phone's subscription server URL and `phone` login. Run the `hdr \| curl` test in step 5. |
| `publish failed (...), retrying` | ntfy down: `systemctl status ntfy`. The forwarder keeps retrying for 10 minutes. |
| Tapping an alert opens the browser | Phone: **Open by default** → add `discord.com` for the Discord app (step 7). |
| Tapping an alert says "No activity found to handle" | The click link uses `discord://`. Use the `https://discord.com/channels/@me` form in the forwarder. |
| Tapping an alert opens ntfy instead | The forwarder wasn't restarted after an update: `grep -n CLICK_URL /opt/discord-notify/bin/discord-forwarder`, then `systemctl restart discord-forwarder`. |
| Alerts stay on the phone after opening Discord | Check the forwarder log for `user online: …`. No line: presence didn't see you online (Invisible, or `CLEAR_ON_ONLINE=off`). `poll HTTP 403`: the `forwarder` account needs read-write on the topic. Alerts gone from ntfy but not the phone: the ntfy app is older than 1.22.2, or ntfy is older than 2.16.0. |
| `rate-limited by ntfy (HTTP 429), continuing later` | Many alerts at once (often the first start). The forwarder continues every minute while you're online. |
| SSH warns that the host key changed after a Proxmox change | cloud-init regenerated keys after a VM rename. Verify the fingerprint on the VM console (`ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub`), then update `known_hosts`. |
| Discord's sign-up captcha loops (for a test account) | Browser privacy settings or extensions, a VPN, or a flagged IP. Try a normal window, another network, or the app. |

## Sources

- [ntfy documentation](https://docs.ntfy.sh/)
- [ntfy: updating and deleting notifications](https://docs.ntfy.sh/publish/#updating-deleting-notifications)
- [ntfy: installation (official apt repository)](https://docs.ntfy.sh/install/)
- [ntfy: polling and cached messages](https://docs.ntfy.sh/subscribe/api/#poll-for-messages)
- [Cloudflare Tunnel documentation](https://developers.cloudflare.com/cloudflare-one/networks/connectors/cloudflare-tunnel/)
- [Discord developer docs: Client Status object](https://docs.discord.com/developers/events/gateway-events#client-status-object)
- [discord.py documentation](https://discordpy.readthedocs.io/)
- [Desktop Notifications Specification](https://specifications.freedesktop.org/notification/latest/)
- [Debian cloud images](https://cloud.debian.org/images/cloud/)
- [F-Droid](https://f-droid.org)
