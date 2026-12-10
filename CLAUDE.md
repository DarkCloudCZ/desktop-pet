# Claude desktop pet: notes for Claude Code

A Windows desktop pet that shows the state of Claude Code sessions. PowerShell 5.1 + WPF (`pet.ps1`), driven by a Python hook (`pet_hook.py`).

## Installing for a user

1. Windows only. Check that `python --version` works, the hook command calls plain `python`.
2. The repo must live in `~/.claude/desktop-pet` (paths are fixed in `pet_hook.py`, `install.py`, `launch.vbs` and `pet.ps1`). Clone it there.
3. Ask the user two questions:
   - Language: `en` (default), `cs`, or a new translation (see below).
   - Update check: should the pet check once a day for a new version? Explain that it only reads the latest release from the GitHub API, sends nothing and never updates itself, and that saying no deletes `update-check.ps1`, the only network code.
4. Run `python ~/.claude/desktop-pet/install.py --lang <code> --update-check` (or `--no-update-check`). It edits `~/.claude/settings.json` (backup in `settings.json.pre-pet`), so tell the user before running it.
5. Start it with `python ~/.claude/desktop-pet/pet_hook.py --start`. Hooks only apply to sessions started after the install.

Uninstall: `python install.py --uninstall`, then `powershell -File stop-pet.ps1` and delete the folder.

## Adding a language

1. Copy `lang/en.json` to `lang/<code>.json` (ISO 639-1 code, e.g. `de`).
2. Translate every value, keep every key. `_name` is the language's own name shown in the menu (e.g. `Deutsch`). Keep `{0}` / `{1}` placeholders. Keep texts short, they sit on small signs and menu rows.
3. Set `"language": "<code>"` in `config.json` (or `install.py --lang <code>`) and restart the pet: `powershell -File stop-pet.ps1`, then `python pet_hook.py --start`.

Missing keys fall back to English. Every `*.json` in `lang/` appears in right click > Language.

## Updating the pet

`git -C ~/.claude/desktop-pet pull --ff-only`, then restart the pet. If the user removed `update-check.ps1`, git reports it as deleted; leave it deleted unless they want the check back (`git checkout -- update-check.ps1`).

## Adding an animation or activity

- Looks are layered pixel sprites built in `Get-BoxLook` (`pet.ps1`); activities are picked from the activity lists there.
- Every user facing text goes through `Tr '<key>'`; add the key to all `lang/*.json`.
- To make it startable from right click > Animations, add the command to `$AnimCatalog` and an `anim.<command>` label to the lang files.
- Test with `rare.request` (e.g. `act:<name>`), check `pet.log` and `snapshot.png`.

## Releasing a version (maintainer)

1. Bump `VERSION` (semver), commit and push.
2. `gh release create v<version> --title v<version> --notes "<1 to 3 short lines>"`. The pet shows the first 3 non heading lines of the notes, so keep them short and never put commands in them.

## Configuration

`config.json` is created on first start; all keys are documented in `README.md`. Restart the pet after editing it.

## Checking that it works

- Log: `pet.log`.
- Write an empty `snapshot.request` into the folder; the pet writes `snapshot.png` and `snapshot.json` within a second.
- Write a command into `rare.request` to trigger something, e.g. `say:Hello|It works`, `ufo`, `rest:hammock`, `lang:de`.
