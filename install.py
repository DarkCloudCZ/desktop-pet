"""Adds (or with --uninstall removes) the desktop pet hooks in ~/.claude/settings.json.

Options: --lang <code>, --update-check / --no-update-check. Asks when run in a terminal without them.
"""
import json
import os
import shutil
import sys

SETTINGS = os.environ.get("PET_SETTINGS") or os.path.join(os.path.expanduser("~"), ".claude", "settings.json")
BASE = os.path.join(os.path.expanduser("~"), ".claude", "desktop-pet")
HOOK = os.path.join(BASE, "pet_hook.py").replace("\\", "/")
CONFIG = os.path.join(BASE, "config.json")
COMMAND = f'python "{HOOK}"'
EVENTS = {
    "SessionStart": None,
    "UserPromptSubmit": None,
    "Stop": None,
    "Notification": None,
    "SessionEnd": None,
    "PreToolUse": "AskUserQuestion",
    "PostToolUse": "*",
}


def is_pet(hook):
    return "desktop-pet/pet_hook.py" in hook.get("command", "").replace("\\", "/")


def uninstall(hooks):
    for event in list(hooks):
        groups = []
        for group in hooks[event]:
            group["hooks"] = [h for h in group.get("hooks", []) if not is_pet(h)]
            if group["hooks"]:
                groups.append(group)
        if groups:
            hooks[event] = groups
        else:
            del hooks[event]


def install(hooks):
    uninstall(hooks)
    for event, matcher in EVENTS.items():
        group = {"hooks": [{"type": "command", "command": COMMAND, "timeout": 10}]}
        if matcher:
            group = {"matcher": matcher, **group}
        hooks.setdefault(event, []).append(group)


def languages():
    return sorted(f[:-5] for f in os.listdir(os.path.join(BASE, "lang")) if f.endswith(".json"))


def update_config(**values):
    config = {}
    if os.path.exists(CONFIG):
        with open(CONFIG, encoding="utf-8-sig") as f:
            config = json.load(f)
    config.update(values)
    with open(CONFIG, "w", encoding="utf-8") as f:
        json.dump(config, f, indent=2, ensure_ascii=False)
        f.write("\n")


def ask(prompt):
    try:
        return input(prompt).strip()
    except EOFError:
        return None


def ask_options():
    lang = sys.argv[sys.argv.index("--lang") + 1] if "--lang" in sys.argv else None
    check = True if "--update-check" in sys.argv else False if "--no-update-check" in sys.argv else None
    if sys.stdin.isatty():
        if lang is None:
            answer = ask(f"Language [{'/'.join(languages())}] (en): ")
            lang = None if answer is None else answer or "en"
        if check is None:
            answer = ask("Check once a day for a new version? Only reads the latest release from GitHub, sends nothing. [Y/n]: ")
            check = None if answer is None else answer.lower() not in ("n", "no")
    if lang and lang not in languages():
        sys.exit(f"Unknown language '{lang}', available: " + ", ".join(languages()))
    values = {}
    if lang:
        values["language"] = lang
    if check is not None:
        values["checkUpdates"] = check
    if check is False:
        script = os.path.join(BASE, "update-check.ps1")
        if os.path.exists(script):
            os.remove(script)
            print("Removed update-check.ps1, the pet has no network code now.")
    if values:
        update_config(**values)
        print("Settings: " + ", ".join(f"{k}={v}" for k, v in values.items()))


def main():
    if "--uninstall" not in sys.argv:
        ask_options()
    with open(SETTINGS, encoding="utf-8") as f:
        settings = json.load(f)
    shutil.copyfile(SETTINGS, SETTINGS + ".pre-pet")
    hooks = settings.setdefault("hooks", {})
    if "--uninstall" in sys.argv:
        uninstall(hooks)
        print("Desktop pet hooks removed.")
    else:
        install(hooks)
        print("Desktop pet hooks installed for: " + ", ".join(EVENTS))
    with open(SETTINGS, "w", encoding="utf-8") as f:
        json.dump(settings, f, indent=2, ensure_ascii=False)
        f.write("\n")
    print(f"Backup: {SETTINGS}.pre-pet")


if __name__ == "__main__":
    main()
