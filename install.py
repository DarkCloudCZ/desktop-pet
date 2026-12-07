"""Adds (or with --uninstall removes) the desktop pet hooks in ~/.claude/settings.json."""
import json
import os
import shutil
import sys

SETTINGS = os.environ.get("PET_SETTINGS") or os.path.join(os.path.expanduser("~"), ".claude", "settings.json")
HOOK = os.path.join(os.path.expanduser("~"), ".claude", "desktop-pet", "pet_hook.py").replace("\\", "/")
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


def main():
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
