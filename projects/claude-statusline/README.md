# Claude Code status line

A status line for [Claude Code](https://code.claude.com/docs/en/overview) that shows how much of the context window and the rate limits you have used, plus `/larp`: four purely cosmetic joke segments with animated colours.

```
ctx ████░░░░░░  38% 383k/1M  │  5h ██░░░░░░░░  20%  │  7d ██░░░░░░░░  21%  │  SWARM IT ██████░░░  10x  │  ⬤ Make NO mistakes! · 1,240 Mistakes prevented!  │  🔐 ● ● ● OPSEC: HARDENED  │  🔥🔥 LOCKED IN · 00:12:41
```

## What it shows

- **ctx**: how much of the model's context window the current session uses (`context_window.used_percentage`), with tokens used against the window size. Use it to decide when to compact.
- **5h / 7d**: rate-limit usage (`rate_limits.five_hour` and `rate_limits.seven_day`). Claude Code only sends these after the first API response of a session, so the last values are cached in `~/.cache/claude-statusline/rate_limits.json` and shown dimmed with `~` until fresh data arrives. A cached window whose reset time has passed reads as 0 %.
- Bar colours: green up to 50 %, yellow above 50 %, red above 75 %.
- At session start, a hook (`statusline.sh --hook`) prints the cached 5h and 7d usage as a message.
- The `/larp` segments (below), when installed and not hidden.

The `/larp` segments are jokes. They measure nothing and do not change how Claude behaves.

## Requirements

- Linux with bash 4 or newer, GNU coreutils, GNU awk or mawk, GNU sed
- `jq`
- A Claude Code version that supports mods (hooks modules in plugins), for `skills/larp-rainbow/` only. The rest does not depend on it
- A terminal with 24-bit colour and emoji support for the `/larp` segments

macOS (BSD `date`, `sed` and bash 3.2) is not supported as is.

## Install

Copy this directory to your machine (for example by cloning the repository), read `install.sh`, then run it:

```
cd claude-statusline
./install.sh
```

The script:

1. Copies `statusline.sh` to `~/.claude/statusline.sh` and the `skills/` directories to `~/.claude/skills/` (`larp`, `larp-rainbow`, `swarm`, `no-mistakes`, `opsec`, `lock-in`). Any existing file it replaces with different content is backed up as `<file>.bak-<timestamp>`.
2. Backs up `~/.claude/settings.json`, then sets `statusLine` and adds the hooks below. Hooks already present are not added twice, and your other settings and hooks are kept. If you already had a `statusLine`, it is replaced; the old one stays in the backup.

Start a new Claude Code session afterwards.

### Update

Get the latest copy of this directory (for example `git pull` in your clone) and run `./install.sh` again. It replaces only the files that changed, after backing them up, and keeps your settings, other hooks and current `/larp` level. The status line changes right away; start a new session to load changes to `skills/larp-rainbow/` and to the hooks in `settings.json`.

Every run adds a `settings.json.bak-<timestamp>`; delete old `*.bak-*` files when you no longer need them.

### Manual install

Copy the files as above, make the scripts executable, and add this to `~/.claude/settings.json` (merge with your existing `hooks`):

```json
{
  "statusLine": { "type": "command", "command": "~/.claude/statusline.sh", "refreshInterval": 1 },
  "hooks": {
    "SessionStart": [
      { "hooks": [ { "type": "command", "command": "~/.claude/statusline.sh --hook" } ] },
      { "hooks": [ { "type": "command", "command": "~/.claude/skills/lock-in/hook.sh session" } ] }
    ],
    "UserPromptSubmit": [
      { "hooks": [ { "type": "command", "command": "~/.claude/skills/no-mistakes/hook.sh" } ] },
      { "hooks": [ { "type": "command", "command": "~/.claude/skills/larp/hook.sh" } ] }
    ],
    "Stop": [ { "hooks": [ { "type": "command", "command": "~/.claude/skills/no-mistakes/stop.sh" } ] } ],
    "SessionEnd": [ { "hooks": [ { "type": "command", "command": "~/.claude/skills/no-mistakes/end.sh" } ] } ]
  }
}
```

For only the ctx, 5h and 7d bars, copy just `statusline.sh` and keep the `statusLine` entry and the `statusline.sh --hook` hook. Without the `skills/` files the line ends after 7d.

`refreshInterval: 1` re-runs the status line every second so the `/larp` animations and timers move; without the `/larp` segments you can leave it out.

## /larp

One command sets all four segments. The prompt is caught by a hook and never reaches the model, so it uses no tokens.

| Command | Effect |
| --- | --- |
| `/larp` | Hide the segments when shown, show them when hidden |
| `/larp on` / `/larp off` | Show / hide (levels are kept) |
| `/larp 0` | All four at level 0 (grey, "off" texts) |
| `/larp 1`, `2`, `3` | All four at that level |

Levels: 0 grey, 1 cool blues and greens, 2 yellow-green through orange and red to purple, 3 purple to pink. Each segment uses its own part of the palette, and the colours move in a slow wave.

| Segment | Level 0 | Levels 1 to 3 |
| --- | --- | --- |
| swarm | `Swarm 1x` | 5x, 10x, 15x multiplier bar |
| no-mistakes | `Making mistakes` | a fake count of typos corrected, mistakes prevented or catastrophes averted, growing while Claude works on a prompt (bold) and holding between prompts |
| opsec | 🔓 `OPSEC: VULNERABLE` | 🔒 GUARDED, 🔐 HARDENED, 🛡️ FORTIFIED |
| lock-in | 🔥 `geeked out` | Locking in…, LOCKED IN, DEEP FOCUS, with a timer per session |

While lock-in is on, Claude Code's spinner shows lock-in lines instead of the built-in verbs: "Locking in" at level 1, "Cooking" at level 2, "Deep focus" and "In the zone" at level 3. They are in `skills/lock-in/lines.txt`, one `<level> <text>` per line.

### Files it writes

- `~/.local/state/claude-toggles/`: levels, the hidden flag, lock-in timers (pruned after 7 days)
- `~/.cache/no-mistakes/`: per-session counts, removed when the session ends
- `~/.cache/claude-statusline/rate_limits.json`: the last rate limits seen
- `~/.claude/settings.json`: `/larp` rewrites the `spinnerVerbs` key (spinner lines), keeping everything else. It replaces the file in one step and once more a second later, so a running session picks up the change. If you set your own `spinnerVerbs`, `/larp` replaces them.

`XDG_STATE_HOME` and `XDG_CACHE_HOME` are respected.

## Uninstall

```
./install.sh --uninstall
```

This removes the installed files and the `statusLine`, hook and `spinnerVerbs` entries it added (after backing up `settings.json`). It does not restore a status line you had before; take it from the `settings.json.bak-*` backup. State in `~/.local/state/claude-toggles` and the caches above is left in place; delete them by hand if you want.

## Files

| File | Purpose |
| --- | --- |
| `install.sh` | Install, update or uninstall |
| `statusline.sh` | The status line and the SessionStart usage message |
| `skills/larp/` | `/larp` command (`SKILL.md`, `hook.sh`), shared levels (`level.sh`), colours (`gradient.sh`) and spinner lines (`spinner.sh`) |
| `skills/larp-rainbow/` | A small Claude Code mod (plugin) that can colour the words of the spinner line. Claude Code loads it by itself from `~/.claude/skills/` when a session starts |
| `skills/swarm/` | swarm segment |
| `skills/no-mistakes/` | no-mistakes segment, its fake counter and its prompt, stop and session-end hooks |
| `skills/opsec/` | opsec segment and spinner taglines |
| `skills/lock-in/` | lock-in segment, its session-start hook and spinner lines |

## Sources

- [Claude Code status line](https://code.claude.com/docs/en/statusline)
- [Claude Code hooks](https://code.claude.com/docs/en/hooks)
- [Claude Code settings](https://code.claude.com/docs/en/settings)
- [Claude Code skills](https://code.claude.com/docs/en/skills)
- [Claude Code plugins](https://code.claude.com/docs/en/plugins)
