# Claude desktop pet: notes for Claude Code

A Windows desktop pet that shows the state of Claude Code sessions. PowerShell 5.1 + WPF (`pet.ps1`), driven by a Python hook (`pet_hook.py`).

## Installing for a user

1. Windows only. Check that `python --version` works, the hook command calls plain `python`.
2. The repo must live in `~/.claude/desktop-pet` (paths are fixed in `pet_hook.py`, `install.py`, `launch.vbs` and `pet.ps1`). Clone it there.
3. Ask the user which language they want (`en` default, `cs`, or a new translation, see below).
4. Run `python ~/.claude/desktop-pet/install.py --lang <code>`. It edits `~/.claude/settings.json` (backup in `settings.json.pre-pet`), so tell the user before running it.
5. Start it with `python ~/.claude/desktop-pet/pet_hook.py --start`. Hooks only apply to sessions started after the install.

Uninstall: `python install.py --uninstall`, then `powershell -File stop-pet.ps1` and delete the folder.

## Adding a language

1. Copy `lang/en.json` to `lang/<code>.json` (ISO 639-1 code, e.g. `de`).
2. Translate every value, keep every key. `_name` is the language's own name shown in the menu (e.g. `Deutsch`). Keep `{0}` / `{1}` placeholders. Keep texts short, they sit on small signs and menu rows.
3. Set `"language": "<code>"` in `config.json` (or `install.py --lang <code>`) and restart the pet: `powershell -File stop-pet.ps1`, then `python pet_hook.py --start`.

Missing keys fall back to English. Every `*.json` in `lang/` appears in right click > Language.

## Configuration

`config.json` is created on first start; all keys are documented in `README.md`. Restart the pet after editing it.

## Checking that it works

- Log: `pet.log`.
- Write an empty `snapshot.request` into the folder; the pet writes `snapshot.png` and `snapshot.json` within a second.
- Write a command into `rare.request` to trigger something, e.g. `say:Hello|It works`, `ufo`, `rest:hammock`, `lang:de`.
