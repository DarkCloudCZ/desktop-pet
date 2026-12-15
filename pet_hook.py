"""Claude Code hook: hands the event to the desktop pet and starts the pet when it is not running."""
import calendar
import json
import os
import re
import subprocess
import sys
import time
import uuid

BASE = os.path.join(os.path.expanduser("~"), ".claude", "desktop-pet")
EVENTS = os.path.join(BASE, "events")
HEARTBEAT = os.path.join(BASE, "pet.heartbeat")
DEVSTATS = os.path.join(BASE, "devstats")
FIELDS = (
    "hook_event_name", "session_id", "cwd", "transcript_path", "session_title",
    "message", "notification_type", "source", "reason", "tool_name",
)
TAIL_BYTES = 512 * 1024
BACKGROUND_MAX_AGE = 2 * 3600
CREATE_NEW_PROCESS_GROUP = 0x00000200
CREATE_NO_WINDOW = 0x08000000
CREATE_BREAKAWAY_FROM_JOB = 0x01000000


def last_assistant_text(transcript):
    for line in reversed(read_tail(transcript)):
        if '"assistant"' not in line:
            continue
        try:
            entry = json.loads(line)
        except ValueError:
            continue
        if entry.get("type") != "assistant":
            continue
        content = (entry.get("message") or {}).get("content") or []
        texts = [c.get("text", "") for c in content if isinstance(c, dict) and c.get("type") == "text"]
        if any(t.strip() for t in texts):
            return "\n".join(texts)
    return ""


def read_tail(transcript):
    try:
        with open(transcript, "rb") as f:
            f.seek(0, os.SEEK_END)
            f.seek(max(0, f.tell() - TAIL_BYTES))
            return f.read().decode("utf-8", errors="replace").splitlines()
    except OSError:
        return []


def pending_background(transcript):
    """Background bash/agent tasks launched but not yet notified or stopped."""
    launched, finished = set(), set()
    cutoff = time.time() - BACKGROUND_MAX_AGE
    for line in read_tail(transcript):
        if "backgroundTaskId" not in line and "async_launched" not in line and "task-id>" not in line \
                and "TaskStop" not in line:
            continue
        try:
            entry = json.loads(line)
        except ValueError:
            continue
        result = entry.get("toolUseResult")
        if isinstance(result, dict):
            task = result.get("backgroundTaskId") or (result.get("status") == "async_launched" and result.get("agentId"))
            if task and entry_time(entry) > cutoff:
                launched.add(task)
        if entry.get("type") == "queue-operation" or entry.get("type") == "user":
            content = entry.get("content") if entry.get("type") == "queue-operation" else (entry.get("message") or {}).get("content")
            if isinstance(content, str) and content.lstrip().startswith("<task-notification>"):
                finished.update(re.findall(r"<task-id>([\w-]+)</task-id>", content))
        if entry.get("type") == "assistant":
            for c in (entry.get("message") or {}).get("content") or []:
                if isinstance(c, dict) and c.get("type") == "tool_use" and c.get("name") == "TaskStop":
                    finished.add(str((c.get("input") or {}).get("task_id") or ""))
    return len(launched - finished)


def entry_time(entry):
    try:
        return calendar.timegm(time.strptime(entry["timestamp"][:19], "%Y-%m-%dT%H:%M:%S"))
    except (KeyError, TypeError, ValueError):
        return 0


def trailing_question(text):
    text = re.sub(r"[*_`>#]+", "", text or "").strip()
    if not text.endswith("?"):
        return None
    last = re.split(r"(?<=[.!?:])\s+", text.splitlines()[-1].strip())[-1]
    return last if len(last) <= 160 else "…" + last[-159:]


def first_sentence(text):
    picked = ""
    for line in (text or "").splitlines():
        line = re.sub(r"[*_`>#|]+", "", line).strip(" -•\t")
        for sentence in re.split(r"(?<=[.!?:])\s+", line):
            if len(sentence) < 3:
                continue
            picked = f"{picked} {sentence}".strip()
            if len(picked) >= 30:
                return picked if len(picked) <= 140 else picked[:139] + "…"
    return picked or None


def ask_question(data):
    questions = (data.get("tool_input") or {}).get("questions") or []
    if questions and isinstance(questions[0], dict):
        return questions[0].get("question")
    return None


def host_pids():
    """Ancestor process ids of the hook, nearest first."""
    import ctypes
    from ctypes import wintypes

    class Entry(ctypes.Structure):
        _fields_ = [("dwSize", wintypes.DWORD), ("cntUsage", wintypes.DWORD), ("th32ProcessID", wintypes.DWORD),
                    ("th32DefaultHeapID", ctypes.c_void_p), ("th32ModuleID", wintypes.DWORD),
                    ("cntThreads", wintypes.DWORD), ("th32ParentProcessID", wintypes.DWORD),
                    ("pcPriClassBase", ctypes.c_long), ("dwFlags", wintypes.DWORD), ("szExeFile", ctypes.c_char * 260)]

    k32 = ctypes.windll.kernel32
    k32.CreateToolhelp32Snapshot.restype = ctypes.c_void_p
    snap = k32.CreateToolhelp32Snapshot(2, 0)
    parents = {}
    e = Entry()
    e.dwSize = ctypes.sizeof(Entry)
    ok = k32.Process32First(ctypes.c_void_p(snap), ctypes.byref(e))
    while ok:
        parents[e.th32ProcessID] = e.th32ParentProcessID
        ok = k32.Process32Next(ctypes.c_void_p(snap), ctypes.byref(e))
    k32.CloseHandle(ctypes.c_void_p(snap))
    chain, pid = [], os.getppid()
    while pid and pid not in chain and len(chain) < 16:
        chain.append(pid)
        pid = parents.get(pid)
    return chain


def write_event(data):
    os.makedirs(EVENTS, exist_ok=True)
    event = {k: data.get(k) for k in FIELDS if data.get(k) is not None}
    hook = data.get("hook_event_name")
    if hook == "Stop":
        text = data.get("last_assistant_message") or last_assistant_text(data.get("transcript_path") or "")
        text = text if isinstance(text, str) else ""
        event["question"] = trailing_question(text)
        event["summary"] = first_sentence(text)
        event["background"] = pending_background(data.get("transcript_path") or "")
    elif hook == "PreToolUse":
        event["question"] = ask_question(data)
    if hook in ("SessionStart", "UserPromptSubmit", "Stop", "PostToolUse") and data.get("transcript_path") \
            and data.get("session_id") and dev_mode():
        try:
            event["dev"] = dev_stats(data["session_id"], data["transcript_path"])
        except Exception:  # noqa: BLE001
            pass
    if hook in ("SessionStart", "UserPromptSubmit", "Stop") and os.name == "nt":
        try:
            event["host_pids"] = host_pids()
        except Exception:  # noqa: BLE001
            pass
    name = f"{time.time_ns()}-{uuid.uuid4().hex[:6]}.json"
    tmp = os.path.join(EVENTS, name + ".tmp")
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(event, f, ensure_ascii=False)
    os.replace(tmp, os.path.join(EVENTS, name))


def dev_mode():
    try:
        with open(os.path.join(BASE, "config.json"), encoding="utf-8-sig") as f:
            return bool(json.load(f).get("devMode"))
    except (OSError, ValueError):
        return False


def add_usage(st, usage):
    if usage:
        st["in"] += usage.get("input_tokens") or 0
        st["out"] += usage.get("output_tokens") or 0
        st["cache"] += (usage.get("cache_read_input_tokens") or 0) + (usage.get("cache_creation_input_tokens") or 0)


def context_feed(session_id, ctx):
    """Claude Code's own context percentage, if the status line hands it over in ctx/<session>.json."""
    path = os.path.join(BASE, "ctx", re.sub(r"[^\w-]", "", session_id) + ".json")
    try:
        if time.time() - os.path.getmtime(path) > 600:
            return None, None
        with open(path, encoding="utf-8") as f:
            cw = json.load(f)
    except (OSError, ValueError):
        return None, None
    pct = cw.get("used_percentage")
    if not pct:
        return None, None
    return pct, int(round(ctx * 100 / pct, -4)) or None


def dev_stats(session_id, transcript):
    """Token, context and tool totals for a session, read incrementally from its transcript."""
    path = os.path.join(DEVSTATS, re.sub(r"[^\w-]", "", session_id) + ".json")
    try:
        with open(path, encoding="utf-8") as f:
            st = json.load(f)
    except (OSError, ValueError):
        st = {}
    if st.get("transcript") != transcript:
        st = {"transcript": transcript, "offset": 0, "in": 0, "out": 0, "cache": 0, "tools": {}, "model": "",
              "started": "", "msg": "", "usage": None}
    try:
        with open(transcript, "rb") as f:
            f.seek(st["offset"])
            chunk = f.read()
    except OSError:
        return None
    end = chunk.rfind(b"\n") + 1
    for raw in chunk[:end].splitlines():
        if st["started"] and b'"assistant"' not in raw:
            continue
        try:
            entry = json.loads(raw)
        except ValueError:
            continue
        if not st["started"] and entry.get("timestamp"):
            st["started"] = entry["timestamp"]
        if entry.get("type") != "assistant" or entry.get("isSidechain"):
            continue
        msg = entry.get("message") or {}
        for c in msg.get("content") or []:
            if isinstance(c, dict) and c.get("type") == "tool_use":
                name = c.get("name") or "?"
                st["tools"][name] = st["tools"].get(name, 0) + 1
        usage = msg.get("usage")
        if not usage or msg.get("model") == "<synthetic>":
            continue
        st["model"] = msg.get("model") or st["model"]
        if msg.get("id") != st["msg"]:
            add_usage(st, st["usage"])
            st["msg"] = msg.get("id")
        st["usage"] = usage
    st["offset"] += end
    os.makedirs(DEVSTATS, exist_ok=True)
    with open(path, "w", encoding="utf-8") as f:
        json.dump(st, f)
    total = {"in": st["in"], "out": st["out"], "cache": st["cache"]}
    add_usage(total, st["usage"])
    u = st["usage"] or {}
    ctx = (u.get("input_tokens") or 0) + (u.get("cache_read_input_tokens") or 0) + (u.get("cache_creation_input_tokens") or 0)
    tools = sorted(st["tools"].items(), key=lambda kv: -kv[1])
    pct, window = context_feed(session_id, ctx)
    return {"ctx": ctx, "pct": pct, "window": window, "in": total["in"], "out": total["out"], "cache": total["cache"], "model": st["model"],
            "calls": sum(st["tools"].values()), "tools": [[k, v] for k, v in tools[:4]]}


def pet_alive():
    try:
        return time.time() - os.path.getmtime(HEARTBEAT) < 15
    except OSError:
        return False


def start_pet():
    args = [
        "powershell.exe", "-NoProfile", "-ExecutionPolicy", "Bypass", "-STA", "-WindowStyle", "Hidden",
        "-File", os.path.join(BASE, "pet.ps1"),
    ]
    flags = CREATE_NEW_PROCESS_GROUP | CREATE_NO_WINDOW
    kwargs = {"stdin": subprocess.DEVNULL, "stdout": subprocess.DEVNULL, "stderr": subprocess.DEVNULL, "close_fds": True}
    try:
        subprocess.Popen(args, creationflags=flags | CREATE_BREAKAWAY_FROM_JOB, **kwargs)
    except OSError:
        subprocess.Popen(args, creationflags=flags, **kwargs)


def main():
    if "--start" in sys.argv:
        start_pet()
        return
    data = json.loads(sys.stdin.buffer.read().decode("utf-8") or "{}")
    write_event(data)
    if not pet_alive():
        start_pet()


if __name__ == "__main__":
    try:
        main()
    except Exception:  # noqa: BLE001  a broken hook must never block the session
        sys.exit(0)
