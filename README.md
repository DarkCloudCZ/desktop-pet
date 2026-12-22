# Claude desktop pet

A small pixel creature that lives on your Windows desktop and keeps an eye on every running [Claude Code](https://claude.com/claude-code) session. It tells you when a session finishes, asks a question or waits for a permission, and in the meantime it does its own thing: works, cooks, plays, naps in a hammock or sits on top of your windows.

![Some of the pet's looks](docs/looks.png)

## Requirements

- Windows 10 or 11
- Windows PowerShell 5.1 (built in)
- Python 3 available as `python` on `PATH` (runs the Claude Code hook)
- Claude Code

## Install

The easiest way is to ask Claude Code: *"Install the desktop pet from https://github.com/DarkCloudCZ/desktop-pet"*. The repo has a `CLAUDE.md` that tells Claude how.

Manually: the pet expects to live in `~/.claude/desktop-pet`.

```
git clone <this repo> %USERPROFILE%\.claude\desktop-pet
python %USERPROFILE%\.claude\desktop-pet\install.py
```

In a terminal `install.py` asks for the language and whether to check for new versions (see [Updates and privacy](#updates-and-privacy)). You can also pass `--lang cs` and `--update-check` or `--no-update-check`. It adds the hooks to `~/.claude/settings.json` (a backup is written to `settings.json.pre-pet`). The hooks apply to sessions started after the install. The first hook event starts the pet automatically.

- Start manually: `python pet_hook.py --start`
- Stop: right click > Quit pet, or `powershell -File stop-pet.ps1`
- Start with Windows: right click > System (creates a Startup shortcut to `launch.vbs`)
- Uninstall the hooks: `python install.py --uninstall`

Without the hooks the pet only knows "working" and "done" (from the Claude Code session registry). Questions and permission prompts need the hooks.

## Sessions at a glance

Each session is a dot above the pet's head.

| Dot | Meaning |
|---|---|
| orange, pulsing | working |
| green | done |
| yellow, blinking | asks you a question |
| red, blinking | waits for a permission |
| grey | idle |

- When several repos are active, dots are grouped by repo into pills.
- Hover a dot to see the session name, repo and state. Hover the pet for a summary of all sessions.
- Click a dot or a summary row to switch to that session's terminal window.
- Right click a dot to mute the session.
- When a session asks something or waits for a permission, the pet runs to your mouse with a sign. It comes back more urgently if you don't react within 5 minutes.
- When a long turn finishes, it jumps with a "done" sign showing the duration and the start of the last answer.

## Interacting

- **Click**: the pet stops and shows the summary. Clicking a lot makes it grumpy.
- **Double click**: it docks to the edge of the monitor with the dots in a column. Click to bring it back. It also docks by itself after 3 quiet minutes.
- **Drag**: carry it anywhere, also to another monitor.
- **Throw**: flick it with the mouse. It flies, bounces off the outer edges and either saves itself with a parachute or lands on its face.
- **Ctrl+Alt+C**: calls it to the mouse with the summary.
- **Fetch**: Right click > Animations > Toys and friends > Ball drops a red ball next to the pet. Drag and throw it; the pet runs after it, carries it back under your cursor and drops it there. Right click the ball to tidy it up.
- **Cat and dog**: they also come by hand from Right click > Animations > Toys and friends. Click one to pet it yourself, right click it > Tidy up to send it home.
- **Right click**: menu with Animations (start any animation by hand, grouped by kind, with the rarity and gift collections at the end, and Starts on its own, where you untick anything the pet should never start by itself), alert settings, look and behaviour toggles, and quit.

## What it does on its own

- **Activities**: while something is working it types, hammers, debugs a bug with a magnifier, mixes chemicals and more. When idle it drinks coffee, cooks, reads, plays music, fishes, paints, dances and so on. Mornings bring more coffee and evenings more tea and reading. Late at night it falls asleep under a blanket.
- **Resting spots**: every few minutes it may pick a hammock, a swing, a hammock strung across a corner, or a small shelf on the screen edge. Each can hang from the top edge of the active window or from the monitor edge. Clicking it while it rests makes it stay longer.
- **Windows**: it stands on the top edge of the active window, climbs its side, sits on its corner with legs dangling, hangs on a thread from maximized windows, peeks over the top edge, and sometimes builds a rope bridge to a neighbouring window.
- **Rare spots**: a rocking chair with a reading lamp and a small tent.
- **Rarities**: one shared pool, first one after 10 to 30 minutes. A UFO abduction, a ninja, a teleport, a dragon flying by (sometimes the pet hops on and rides it), a meteor shower, a rainbow, costumes, a cat or dog that stays for a few minutes, walks around near the pet and gets petted now and then, seasonal ones (Halloween, Santa, your birthday) and more. Right click > Animations > Rarity collection shows what you've found and lets you replay it.
- **Winter**: in December the pet decorates a tree, drinks cocoa, wraps presents and eats gingerbread. Now and then a snow pile appears: drag a snowball out of it and throw it at the pet, which throws back at your cursor. Once you've thrown, it sometimes builds a snowman next to the pile that stays until midnight (right click it > Tidy up to remove it). Sometimes a gift drops from the sky; give it to the pet (or let it find it) to see what's inside. Everything it unwraps, including a rare magic wand and crown, goes into Right click > Animations > Gift collection. Pile, gift and snowman are also in Right click > Animations > Christmas.
- **Moods**: hearts in the summary. Petting, high fives and finished tasks make it happier. Shaking it, angering it or ignoring it for a long time makes it sad.

It hides during fullscreen apps, has a one hour do not disturb mode, and quits by itself 10 minutes after the last session ends.

## Developer mode

Right click > System > Developer mode. Hovering a session dot then also shows how full the context is, tokens used (input, output, cache), the number of tool calls and the most used tools, the model, how long the current turn runs and the last tool. The dot's ring turns yellow at 50 % context and red at 80 %, and at 80 % the pet raises a sign once.

The numbers come from the session transcript, read by the hook only while developer mode is on. Claude Code's own context percentage is not passed to hooks, so by default the pet estimates the window. If your status line script writes the `context_window` object it receives to `~/.claude/desktop-pet/ctx/<session_id>.json`, the pet uses Claude Code's exact percentage instead.

## Updates and privacy

The pet runs fully on your machine. Its only network code is the optional update check in `update-check.ps1`: once a day it reads the latest release of this repository from the GitHub API (`api.github.com`) and, when it is newer than your `VERSION`, shows a sign with the version and its notes (at most twice per version). It never downloads or runs code, never updates itself and sends nothing; GitHub only sees your IP, as with any page visit. Release notes are shown as plain text only.

You decide during the install. Choosing no deletes `update-check.ps1`, so the pet contains no network code at all; you can also delete it any time yourself (git will list it as deleted, that is fine). With the file kept, toggle the check in right click > System or with `checkUpdates` in `config.json`.

Nothing else leaves your computer: no telemetry, no session content. The hook reads session transcripts locally (title and the start of the last answer), and typing reactions only count key presses.

To update: `git pull` in `~/.claude/desktop-pet`, or ask Claude Code to update the pet. Your current version is in right click > System.

## Language

English by default, Czech included. Switch it in right click > Language (applies immediately), with `install.py --lang cs`, or with `"language"` in `config.json`.

Want another language? Ask Claude Code: *"Add a German translation to my desktop pet"*. Texts live in `lang/<code>.json`, a missing key falls back to English, and the new language shows up in the menu automatically.

## Configuration

Settings live in `config.json`, created on first start. Most of them can also be toggled from the right click menu. Edits to the file apply after a restart of the pet.

| Key | Default | Meaning |
|---|---|---|
| `runTo` | `attention` | when it runs to you: `attention` (question or permission), `all` (also done), `never` |
| `alertPosition` | `mouse` | where it runs: `mouse` or `corner` (bottom right) |
| `alertOnPermission` | `true` | alert on permission prompts and questions |
| `minTurnSeconds` | `60` | minimum turn length for a "done" sign |
| `alertSeconds` | `8` | how long a sign stays up |
| `holdSeconds` | `20` | how long it stands still after a click |
| `nudgeMinutes` | `5` | remind about an unanswered question after this many minutes, 0 = never |
| `autoHideMinutes` | `3` | dock after this many quiet minutes, 0 = never |
| `quitAfterMinutesWithoutSessions` | `10` | quit when no session runs, 0 = never |
| `showDoneSummary` | `true` | duration and answer excerpt on the "done" sign |
| `showHints` | `true` | small usage hints on signs |
| `sound` | `true` | sound on alerts |
| `scale` | `4` | pixel size |
| `walkSpeed` | `45` | walking speed |
| `birthday` | `""` | `MM-dd`, triggers the birthday rarity |
| `hideOnFullscreen` | `true` | hide while a fullscreen app runs |
| `hotkey` | `Ctrl+Alt+C` | summon hotkey, empty = off |
| `repoColors` | `true` | group dots by repo |
| `perchOnWindows` | `true` | windows, resting spots and bridges |
| `reactToTyping` | `true` | types along with you (only counts key presses, reads nothing) |
| `effects` | `true` | shadow, particles, squash on landing, smooth turning |
| `language` | `en` | `en`, `cs` or any `lang/<code>.json` |
| `checkUpdates` | `true` | daily check for a new release, needs `update-check.ps1` |
| `hiddenAnimations` | `[]` | animations the pet never starts on its own, e.g. `["act:coke", "poopswing"]`; set from Right click > Animations > Starts on its own, they still start by hand |

## Files

| File | Purpose |
|---|---|
| `pet_hook.py` | Claude Code hook. Writes the event to `events/` and starts the pet if it isn't running. |
| `pet.ps1` | The pet itself (PowerShell + WPF). Reads session names from `~/.claude/sessions/*.json`. |
| `install.py` | Adds or removes the hooks in `~/.claude/settings.json`. |
| `update-check.ps1` | Optional daily check for a new release, the only network code. Safe to delete. |
| `VERSION` | Installed version. |
| `launch.vbs` | Starts the pet without a console window. |
| `stop-pet.ps1` | Stops the pet. |
| `lang/*.json` | UI texts per language. |
| `CLAUDE.md` | Instructions for Claude Code (install, configure, translate). |
| `dev/demo.sh` | Plays a showcase of movements, activities, spots and rarities. |

## Debugging

The pet logs to `pet.log`. It also watches two request files in its folder:

- `snapshot.request`: writes `snapshot.png`, `snapshot-overlay.png`, `snapshot-scene.png` (the pet's monitor with all its windows, toys included) and `snapshot.json` (state, sessions, tick timing, memory). With the text `looks` it also renders `snapshot-looks.png`.
- `rare.request`: runs one command, for example `ufo`, `act:coffee`, `move:skate`, `react:sneeze`, `rest:hammock:window`, `spotchair`, `perch:climb`, `scene:eureka`, `burst:confetti`, `say:Title|Text`, `lang:cs`, `update` (runs the version check now), `dock`, `undock`, `hide`.

`bash dev/demo.sh` walks through most of it, one sign per step.

## Contributing

Pull requests are welcome, especially new animations, activities, rarities and translations. The easiest way is to ask Claude Code, e.g. *"Add a yoga activity to the desktop pet and open a pull request"*; `CLAUDE.md` explains where things live.

- Looks and activities: `Get-BoxLook` and the activity lists in `pet.ps1`
- Labels: add every new key to all files in `lang/`
- Try it with `rare.request` (e.g. `act:yoga`) or `bash dev/demo.sh`
- One feature per pull request, ideally with a screenshot or GIF

## Contact

Questions, bugs or ideas: open an issue in this repository.

## License

[MIT](LICENSE)
