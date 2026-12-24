#!/usr/bin/env python3
"""Optional read-only status script for TrafficFloat remote Claude Code monitoring.

Install on your remote Linux/macOS host as:
    ~/.claude/scripts/read-trafficfloat-status.py
    chmod 0500 ~/.claude/scripts/read-trafficfloat-status.py

Privacy notes:
- Never reads ~/.claude/.credentials.json.
- Parses ~/.claude.json solely for plan type and a masked 2-char email prefix (no other fields are returned).
- Extracts numeric timestamps only from ~/.claude/history.jsonl (prompt/response message bodies are ignored).
- Redacts email addresses in session titles, model names, window names, and account hints.

Optional environment variable:
- TZ_OFFSET_HOURS: integer UTC offset for "today" turn counts (default: host local timezone).
"""
import datetime
import errno
import json
import math
import os
import re
import time
from pathlib import Path

PLAN_MAP = {
    "claude_pro": "Pro",
    "claude_max": "Max",
    "claude_team": "Team",
    "claude_enterprise": "Enterprise",
}

STATE_PRIORITY = {
    "idle": 0,
    "completed": 1,
    "working": 2,
    "error": 3,
    "waiting": 4,
}

EMAIL_RE = re.compile(r"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}")
TIMESTAMP_RE = re.compile(r'"timestamp"\s*:\s*(\d+(?:\.\d+)?)')


def get_tz():
    raw = os.environ.get("TZ_OFFSET_HOURS", "").strip()
    if raw:
        try:
            hours = int(raw)
            if -12 <= hours <= 14:
                return datetime.timezone(datetime.timedelta(hours=hours))
        except ValueError:
            pass
    return datetime.datetime.now().astimezone().tzinfo or datetime.timezone.utc


def redact_emails(text):
    if not text:
        return ""
    return EMAIL_RE.sub(lambda m: m.group(0).split("@", 1)[0][:2] + "…", text)


def is_pid_alive(pid):
    if not isinstance(pid, int) or isinstance(pid, bool) or pid <= 0:
        return False
    try:
        os.kill(pid, 0)
        return True
    except OSError as exc:
        return exc.errno == errno.EPERM


def read_account_meta(home):
    plan = ""
    account_hint = ""
    claude_json = home / ".claude.json"
    try:
        data = json.loads(claude_json.read_text(encoding="utf-8"))
        oauth = data.get("oauthAccount")
        if isinstance(oauth, dict):
            org_type = str(oauth.get("organizationType") or "").strip().lower()
            if org_type in PLAN_MAP:
                plan = PLAN_MAP[org_type]
            elif org_type.startswith("claude_") and len(org_type) > 7:
                plan = org_type[7:].replace("_", " ").title()
            email = str(oauth.get("emailAddress") or "").strip()
            if email:
                local = email.split("@", 1)[0]
                if local:
                    account_hint = local[:2] + "…"
    except Exception:
        pass
    return plan, account_hint


def read_quota_cache(home):
    state_dir = home / ".claude/state"
    for name in ("claude-quota.json", "seoul-quota.json"):
        quota_path = state_dir / name
        if not quota_path.exists():
            continue
        try:
            data = json.loads(quota_path.read_text(encoding="utf-8"))
            if not isinstance(data, dict):
                continue
            read_at = data.get("readAt")
            model = redact_emails(str(data.get("model") or "").strip())
            raw_windows = data.get("windows")
            windows = []
            if isinstance(raw_windows, list):
                for item in raw_windows:
                    if not isinstance(item, dict):
                        continue
                    name = str(item.get("name") or "").strip()
                    used = item.get("usedPercent")
                    if not name:
                        continue
                    if not isinstance(used, (int, float)) or isinstance(used, bool) or not math.isfinite(used):
                        continue
                    raw_reset = item.get("resetsAt")
                    resets_at = None
                    if raw_reset is None:
                        resets_at = None
                    elif isinstance(raw_reset, str):
                        trimmed = raw_reset.strip()
                        resets_at = trimmed if trimmed else None
                    elif isinstance(raw_reset, (int, float)) and not isinstance(raw_reset, bool) and math.isfinite(raw_reset) and raw_reset > 0:
                        resets_at = raw_reset
                    windows.append({
                        "name": redact_emails(name),
                        "usedPercent": max(0.0, min(100.0, float(used))),
                        "resetsAt": resets_at,
                    })
            return read_at, model, windows
        except Exception:
            continue
    return None, "", []


def read_ambient(home, default_model):
    sessions_dir = home / ".claude/sessions"
    now_ms = time.time() * 1000.0
    best_state = "idle"
    best_title = ""
    active_sessions = 0
    active_threads = []
    model_label = redact_emails(default_model) or "Claude"

    try:
        files = sorted(sessions_dir.glob("*.json"))
    except Exception:
        files = []

    for path in files:
        try:
            obj = json.loads(path.read_text(encoding="utf-8"))
            if not isinstance(obj, dict):
                continue
            pid = obj.get("pid")
            if not is_pid_alive(pid):
                continue
            active_sessions += 1

            raw_status = str(obj.get("status") or "").strip().lower()
            name = redact_emails(str(obj.get("name") or "").strip())
            updated_ms = obj.get("statusUpdatedAt")
            if not (isinstance(updated_ms, (int, float)) and not isinstance(updated_ms, bool) and math.isfinite(updated_ms)):
                updated_ms = obj.get("updatedAt")

            candidate_state = "idle"
            candidate_title = name
            if raw_status == "waiting":
                candidate_state = "waiting"
                candidate_title = f"{name} · waiting" if name else "waiting"
            elif raw_status in ("running", "working", "busy", "active", "thinking", "executing"):
                candidate_state = "working"
            elif raw_status in ("error", "failed"):
                candidate_state = "error"
            elif raw_status == "idle" and isinstance(updated_ms, (int, float)) and not isinstance(updated_ms, bool) and math.isfinite(updated_ms):
                if 0 <= (now_ms - float(updated_ms)) <= 8000.0:
                    candidate_state = "completed"

            if candidate_state != "idle":
                active_threads.append({
                    "title": redact_emails(name) or "Claude session",
                    "state": candidate_state,
                    "model": model_label,
                })

            if STATE_PRIORITY[candidate_state] > STATE_PRIORITY[best_state]:
                best_state = candidate_state
                best_title = candidate_title
        except Exception:
            continue

    active_threads.sort(key=lambda item: (-STATE_PRIORITY.get(item["state"], 0), item["title"]))

    return {
        "state": best_state,
        "model": default_model or ("Claude" if active_sessions > 0 else ""),
        "threadTitle": redact_emails(best_title),
    }, active_sessions, active_threads


def read_today_usage(home, default_model):
    history_path = home / ".claude/history.jsonl"
    tz = get_tz()
    today = datetime.datetime.now(tz).date()
    turns = 0
    try:
        with history_path.open("r", encoding="utf-8", errors="ignore") as fh:
            for line in fh:
                if not line.strip():
                    continue
                for match in TIMESTAMP_RE.finditer(line):
                    try:
                        ts = float(match.group(1))
                    except ValueError:
                        continue
                    if not math.isfinite(ts) or ts < 1_577_836_800:
                        continue
                    sec = ts / 1000.0 if ts > 1_000_000_000_000 else ts
                    try:
                        dt = datetime.datetime.fromtimestamp(sec, tz)
                    except (OverflowError, OSError, ValueError):
                        continue
                    if dt.date() == today:
                        turns += 1
                    break
    except Exception:
        pass
    return {
        "turns": turns,
        "model": redact_emails(default_model) or "Claude",
    }


def main():
    home = Path.home()
    plan, account_hint = read_account_meta(home)
    read_at, model, windows = read_quota_cache(home)
    ambient, active_sessions, active_threads = read_ambient(home, model)
    today_usage = read_today_usage(home, model)

    out = {
        "plan": plan,
        "accountHint": account_hint,
        "readAt": read_at,
        "windows": windows,
        "unavailableReason": None if windows else "No quota cache found yet",
        "ambient": ambient,
        "activeSessions": active_sessions,
        "activeThreadList": active_threads,
        "todayUsage": today_usage,
    }
    print(json.dumps(out, ensure_ascii=False))


if __name__ == "__main__":
    main()
