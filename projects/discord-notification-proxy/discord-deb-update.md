# Discord .deb updater

Script for the [Discord notification proxy](README.md). Install it as `/opt/discord-notify/bin/discord-deb-update` (root:root, mode `755`). It runs as root from [`discord-deb-update.service`](systemd-units.md#discord-deb-updateservice), before every Discord start and daily from its timer, and contains no site-specific values.

- Follows Discord's official download link and reads the version from the redirect URL.
- If that version is newer than the installed one, it downloads the `.deb` to `/opt/discord-notify/debs/` and checks the package name, architecture, version and maintainer before installing it with apt. The package isn't signed, so this is a sanity check over HTTPS, not a signature verification.
- Waits up to 10 minutes for apt's lock, keeps the two newest `.deb` files, and restarts Discord with `--no-block` (a blocking restart would deadlock, because Discord is ordered after the updater).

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
