# Upgrading an existing install

How to bring an existing [Discord notification proxy](README.md) up to date. Each section upgrades from one version to the next; apply them in order. The current version is in the [README](README.md).

## From v1.0 to v1.1: tap to open Discord, alerts removed when you come online

**Status: partially tested.** These steps were done on the original VM (Debian 13, ntfy 2.11.0 from Debian upgraded to 2.38.3), but run as scripts rather than by pasting these exact commands. The key fingerprint was checked on another machine. The rollback is unverified.

What changes:

- **Tap to open Discord.** Every alert carries the click link `https://discord.com/channels/@me`, so tapping it opens Discord at the DM list.
- **Alerts are removed from the phone when you come online.** When the presence watcher sees you online on your phone, the web or another computer, the forwarder deletes the alerts still on the phone. Set `CLEAR_ON_ONLINE` to `delete` (default), `clear` or `off`. See [Forwarder](discord-forwarder.md#removing-alerts-when-the-user-comes-online).
- **ntfy comes from ntfy's official apt repository.** Removing alerts needs ntfy 2.16.0 or newer, and Debian 13 ships 2.11.
- **The forwarder's ntfy account becomes read-write**, so it can read the cache.
- **ntfy keeps alerts for 24 hours** instead of 12 (choose 12h, 24h or 48h).

Run everything on the VM as root (`sudo -i`).

### 1. Back up

**Take a VM backup or snapshot first.** The ntfy upgrade migrates its databases, and an older ntfy can't read them afterwards. The file backups in step 3 cover ntfy itself, but a VM backup is the simplest way back.

### 2. Phone

1. In the ntfy app, check **Settings → About**: it must be **1.22.2 or newer**. Update it from F-Droid if not.
2. Android **Settings → Apps → (your Discord app) → Open by default**: turn on **Open supported links** and add `discord.com`. Without it, a tap opens the link in the browser.

### 3. Upgrade ntfy

Add ntfy's repository. Check the key's fingerprint before trusting it: it must be `55BA 774A 6F5E E674 31E4 B6B7 CFDB 962D 4F1E C4AF`, as published in the [ntfy install docs](https://docs.ntfy.sh/install/). The Debian cloud image has no `gpg`, so check the file on a machine that has it, or install `gpg` first.

```
install -d -m 755 /etc/apt/keyrings
curl -fsSL -o /etc/apt/keyrings/ntfy.gpg https://archive.ntfy.sh/apt/keyring.gpg
gpg --show-keys --with-fingerprint /etc/apt/keyrings/ntfy.gpg     # 55BA 774A 6F5E E674 31E4  B6B7 CFDB 962D 4F1E C4AF
echo 'deb [arch=amd64 signed-by=/etc/apt/keyrings/ntfy.gpg] https://archive.ntfy.sh/apt stable main' > /etc/apt/sources.list.d/ntfy.list
apt-get update
apt-cache policy ntfy     # candidate from archive.ntfy.sh, 2.16.0 or newer
```

The upstream package runs ntfy as a new `ntfy` user, which can't read the existing files in `/opt/discord-notify/ntfy` (owned by `_ntfy`). Stop ntfy, back up its files, and keep it on `_ntfy` with the drop-in:

```
systemctl stop ntfy
B=/root/ntfy-upgrade-backup
mkdir -p $B
cp -a /opt/discord-notify/ntfy $B/opt-ntfy
cp -a /etc/ntfy $B/etc-ntfy
cp -a /etc/systemd/system/ntfy.service.d $B/ntfy.service.d

cat > /opt/discord-notify/system/ntfy-override.conf <<'EOF'
[Service]
User=_ntfy
Group=_ntfy
ExecStart=
ExecStart=/usr/bin/ntfy serve --no-log-dates --config /opt/discord-notify/ntfy/server.yml
EOF
install -m 644 /opt/discord-notify/system/ntfy-override.conf /etc/systemd/system/ntfy.service.d/override.conf
```

Install the new package, keeping the existing `/etc/ntfy` files (they aren't used), then start it:

```
DEBIAN_FRONTEND=noninteractive apt-get install -y -o Dpkg::Options::=--force-confold ntfy
systemctl daemon-reload
systemctl show ntfy -p User                # User=_ntfy
ntfy --version
systemctl start ntfy
journalctl -u ntfy -n 15 --no-pager        # "Migrating ... database schema" lines, then "Listening on 127.0.0.1:2586"
curl -s http://127.0.0.1:2586/v1/health    # {"healthy":true,...}
```

- The package also creates an unused `ntfy` user.
- needrestart may restart other services during the install (the tested run restarted `discord-presence`).
- `unattended-upgrades` only installs updates from Debian's own origins, so it never upgrades ntfy from this repository. Upgrade by hand (`apt-get install ntfy`) when you want a new version.

### 4. ntfy permissions and cache

```
C=/opt/discord-notify/ntfy/server.yml
ntfy access --config $C forwarder discord-dm read-write
ntfy access --config $C forwarder          # read-write access to topic discord-dm
```

Edit `cache-duration` in `/opt/discord-notify/ntfy/server.yml` as in [`server.yml.example`](server.yml.example): `"12h"`, `"24h"` (default) or `"48h"`. A longer cache gives an offline phone more time to catch up and lets older alerts be removed, but keeps alert text on the VM's disk longer. Then:

```
systemctl restart ntfy
```

### 5. Forwarder

Add the new setting to `/opt/discord-notify/etc/discord-notify.conf`:

```
cat >> /opt/discord-notify/etc/discord-notify.conf <<'EOF'
# when another device of the user comes online: delete = remove the alerts from the phone (shade and ntfy app),
# clear = dismiss them from the shade and mark them read in the app, off = leave them
CLEAR_ON_ONLINE=delete
EOF
```

Replace the script with the one on the [Forwarder](discord-forwarder.md) page, keeping the old one:

```
cp -p /opt/discord-notify/bin/discord-forwarder /opt/discord-notify/bin/discord-forwarder.bak
install -o root -g root -m 755 /dev/stdin /opt/discord-notify/bin/discord-forwarder <<'EOF'
(paste the script from the Forwarder page)
EOF
python3 -m py_compile /opt/discord-notify/bin/discord-forwarder && rm -rf /opt/discord-notify/bin/__pycache__
systemctl restart discord-forwarder
journalctl -u discord-forwarder -n 3 --no-pager    # "forwarder ready: ... clear_on_online=delete"
```

The forwarder doesn't reload its file by itself, so the restart is needed.

**If you are online on another device when it starts, it removes right away every alert in ntfy's cache**, which after the cache change can be up to a day's worth, from the phone and (with `delete`) from the ntfy app's list. With many alerts, ntfy rate-limits it (`HTTP 429`), and it continues every minute until all are gone. On the tested VM, about 100 cached alerts took a few minutes.

### 6. Verify

1. Close Discord on your computer (including the tray) and on the phone.
2. From another account, send a DM. The alert arrives on the phone.
3. Tap it: Discord opens at the DM list.
4. Send another DM and leave the alert. Open Discord on the phone. Within about 10 s of Discord showing you online, the alert disappears, and the forwarder logs `user online: deleted 1 of 1 open alert(s)`.

### 7. Clean up

The backup in `/root/ntfy-upgrade-backup` contains alert text from ntfy's cache. Delete it once everything works:

```
rm -r /root/ntfy-upgrade-backup /opt/discord-notify/bin/discord-forwarder.bak
```

### Rollback

**Unverified.** Restoring the VM backup from step 1 is the simplest way back. Without it:

```
systemctl stop discord-forwarder ntfy
cp -p /opt/discord-notify/bin/discord-forwarder.bak /opt/discord-notify/bin/discord-forwarder
rm /etc/apt/sources.list.d/ntfy.list /etc/apt/keyrings/ntfy.gpg
apt-get update
apt-get install -y --allow-downgrades ntfy/trixie
cp -a /root/ntfy-upgrade-backup/opt-ntfy/. /opt/discord-notify/ntfy/
cp -a /root/ntfy-upgrade-backup/ntfy.service.d/override.conf /etc/systemd/system/ntfy.service.d/override.conf
cp /etc/systemd/system/ntfy.service.d/override.conf /opt/discord-notify/system/ntfy-override.conf
systemctl daemon-reload
systemctl start ntfy discord-forwarder
```

The restored ntfy files bring back the old cache, permissions and 12h setting. Remove the `CLEAR_ON_ONLINE` lines from `discord-notify.conf`, or leave them: the old forwarder ignores them.

## Sources

- [ntfy: installation (official apt repository)](https://docs.ntfy.sh/install/)
- [ntfy: updating and deleting notifications](https://docs.ntfy.sh/publish/#updating-deleting-notifications)
- [ntfy: polling and cached messages](https://docs.ntfy.sh/subscribe/api/#poll-for-messages)
- [ntfy: release notes](https://docs.ntfy.sh/releases/)
