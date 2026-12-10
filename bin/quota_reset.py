"""Shared quota/rate-limit recognition and reset-time extraction across Claude, Codex and agy."""
from __future__ import annotations

import datetime as dt
import json
import math
import os
import re
from pathlib import Path
from zoneinfo import ZoneInfo

import hubcore as hc

LIMIT_SLACK = dt.timedelta(minutes=5)
SAME_MINUTE_GRACE = dt.timedelta(minutes=5)
RECOVERY_WINDOW = dt.timedelta(hours=1)

LIMIT_RE = re.compile(
    r"hit your (?:[\w-]+ )?(?:usage )?limit"
    r"|\b(?:usage|rate)[ _]limit(?:_exceeded| exceeded)\b"
    r"|\bquota exceeded\b"
    r"|\bexceeded your (?:current )?quota\b"
    r"|\bexhausted your (?:capacity|quota)\b"
    r"|\bresource(?: has been)? exhausted\b"
    r"|\b(?:RESOURCE_EXHAUSTED|MODEL_CAPACITY_EXHAUSTED|RATE_LIMIT_EXCEEDED|USAGE_LIMIT_EXCEEDED)\b",
    re.I,
)

LIMIT_AFTER_TEXT_RE = re.compile(
    r"reset(?:s)?\s+(?:in|after)\s+((?:\d+\s*[hms]\s*)+)",
    re.I,
)

REL_TOKEN_RE = re.compile(r"(\d+)\s*([hms])", re.I)
ISO_RESET_RE = re.compile(
    r"(?:resets(?:\s+at)?|try again at|reset_time[:=]?)\s*(\d{4}-\d{2}-\d{2}T\d{2}:\d{2}(?::\d{2})?(?:\.\d+)?(?:Z|[+-]\d{2}:?\d{2}))",
    re.I,
)
AMPM_RESET_RE = re.compile(
    r"(?:resets(?:\s+at)?|try again at)\s+"
    r"(?:([A-Z][a-z]{2})\w*\s+(\d{1,2})(?:st|nd|rd|th)?,?\s+(?:(\d{4})\s+)?(?:at\s+)?)?"
    r"(\d{1,2})(?::(\d{2}))?\s*([ap]m)(?:\s*\(([\w/+-]+)\))?",
    re.I,
)
H24_RESET_RE = re.compile(
    r"(?:resets(?:\s+at)?|try again at)\s+"
    r"(?:([A-Z][a-z]{2})\w*\s+(\d{1,2})(?:st|nd|rd|th)?,?\s+(?:(\d{4})\s+)?(?:at\s+)?)?"
    r"(\d{1,2}):(\d{2})(?:\s*\(([\w/+-]+)\))?",
    re.I,
)


def _aware(t: dt.datetime, tz) -> dt.datetime:
    return t.replace(tzinfo=tz) if t.tzinfo is None else t.astimezone(tz)


def is_limit_text(text: str | None) -> bool:
    return isinstance(text, str) and bool(LIMIT_RE.search(text))


def parse_iso(raw: str | None, default_tz=None, *, require_zone=False) -> dt.datetime | None:
    if not isinstance(raw, str) or not raw.strip():
        return None
    tz = default_tz or hc.TZ
    try:
        t = dt.datetime.fromisoformat(raw.strip().replace("Z", "+00:00"))
    except ValueError:
        return None
    if require_zone and t.tzinfo is None:
        return None
    return _aware(t, tz).astimezone(dt.timezone.utc)


def _zone_or_default(zone: str | None, default_tz):
    if not zone:
        return default_tz
    try:
        return ZoneInfo(zone)
    except (ValueError, KeyError):
        return None


def parse_reset_time(at: dt.datetime, text: str | None, default_tz=None, *, require_zone=False) -> dt.datetime | None:
    """Parse a reset timestamp from provider error text relative to `at`."""
    if not isinstance(text, str) or not text.strip():
        return None
    tz = default_tz or hc.TZ
    wall_zone = None if require_zone else tz
    at_aware = _aware(at, tz)

    m_rel = LIMIT_AFTER_TEXT_RE.search(text)
    if m_rel:
        secs = 0
        for num, unit in REL_TOKEN_RE.findall(m_rel.group(1)):
            n = int(num)
            secs += n * {"h": 3600, "m": 60, "s": 1}[unit.lower()]
        if secs > 0:
            try:
                return at_aware.astimezone(dt.timezone.utc) + dt.timedelta(seconds=secs)
            except OverflowError:
                return None

    m_iso = ISO_RESET_RE.search(text)
    if m_iso:
        parsed = parse_iso(m_iso.group(1), tz)
        if parsed is not None:
            return parsed

    m_ampm = AMPM_RESET_RE.search(text)
    if m_ampm:
        mon, day, year, hh, mm, ampm, zone = m_ampm.groups()
        if not 1 <= int(hh) <= 12:
            return None
        hour = int(hh) % 12 + (12 if ampm.lower() == "pm" else 0)
        minute = int(mm or 0)
        return _resolve_wall_clock(at_aware, mon, day, year, hour, minute, _zone_or_default(zone, wall_zone))

    m_24 = H24_RESET_RE.search(text)
    if m_24:
        mon, day, year, hh, mm, zone = m_24.groups()
        hour, minute = int(hh), int(mm)
        if 0 <= hour <= 23 and 0 <= minute <= 59:
            return _resolve_wall_clock(at_aware, mon, day, year, hour, minute, _zone_or_default(zone, wall_zone))
    return None


def _resolve_wall_clock(
    at_aware: dt.datetime,
    mon: str | None,
    day: str | None,
    year: str | None,
    hour: int,
    minute: int,
    tz,
) -> dt.datetime | None:
    if tz is None:
        return None
    local = at_aware.astimezone(tz)
    try:
        if mon:
            month = dt.datetime.strptime(mon[:3].title(), "%b").month
            yr = int(year) if year else local.year
            t = local.replace(year=yr, month=month, day=int(day), hour=hour, minute=minute, second=0, microsecond=0)
            if not year and t < local - dt.timedelta(days=1):
                t = t.replace(year=t.year + 1)
        else:
            t = local.replace(hour=hour, minute=minute, second=0, microsecond=0)
            if t < local - SAME_MINUTE_GRACE:
                t += dt.timedelta(days=1)
    except ValueError:
        return None
    # In a repeated local hour the later instant is the safe bound.
    return max(t.replace(fold=fold).astimezone(dt.timezone.utc) for fold in (0, 1))


def _finite(value) -> bool:
    return type(value) is int or (type(value) is float and math.isfinite(value))


def _epoch_reset(value, error_at):
    if not _finite(value) or value < error_at.timestamp() - SAME_MINUTE_GRACE.total_seconds():
        return None
    try:
        return dt.datetime.fromtimestamp(value, dt.timezone.utc)
    except (ValueError, OSError, OverflowError):
        return None


def codex_rate_limit_reset(rate_limits: dict | None, error_at: dt.datetime) -> tuple[bool, dt.datetime | None]:
    """The latest reset across exhausted windows in a token_count from this turn."""
    windows = (rate_limits or {}).values()
    exhausted = [_epoch_reset(w.get("resets_at"), error_at) for w in windows
                 if isinstance(w, dict) and _finite(w.get("used_percent")) and w["used_percent"] >= 100]
    return bool(exhausted), max(exhausted) if exhausted and None not in exhausted else None


def claude_rate_limit_reset(rate_info: dict | None, error_at: dt.datetime) -> dt.datetime | None:
    """Extract reset evidence from a rejected Claude rate_limit_event in this run."""
    if not rate_info or rate_info.get("status") != "rejected":
        return None
    windows = rate_info.get("unifiedWindows")
    exhausted = [_epoch_reset(w.get("resetsAt"), error_at) for w in windows.values()
                 if isinstance(w, dict) and _finite(w.get("utilization")) and w["utilization"] >= 1
                 ] if isinstance(windows, dict) else []
    if exhausted:
        return max(exhausted) if None not in exhausted else None
    return _epoch_reset(rate_info.get("resetsAt"), error_at)


def agy_hold(windows, now, *, after_reset=False):
    """Known quota refusal and its latest deadline, across both usage buckets.

    At dispatch a live zero remains a hold even if its reported reset has passed.
    """
    resets = []
    for remaining, raw in windows.values():
        if remaining is None or remaining > 0:
            continue
        reset = parse_iso(raw, require_zone=True)
        if reset is None or (after_reset and reset <= now):
            return True, None
        resets.append(reset)
    return bool(resets), max(resets) if resets else None


def codex_cli_zone():
    """The CLI renders local clock times in the process timezone, independent of AGENT_HUB_TZ."""
    try:
        if os.environ.get("TZ"):
            return ZoneInfo(os.environ["TZ"])
        with Path("/etc/localtime").open("rb") as file:
            return ZoneInfo.from_file(file)
    except (OSError, ValueError, KeyError):
        return None


def active_hold(stage, now):
    try:
        value = json.loads((hc.root() / stage / "do-not-wake.json").read_text())
    except FileNotFoundError:
        return False
    except (OSError, ValueError):
        return True
    until = parse_iso(value.get("until")) if isinstance(value, dict) else None
    return until is None or now < until


def newer_agent_hold(engine, own, now):
    """Honor newer quota evidence from another executor in the same Delamain home."""
    if engine not in ("claude", "codex") or own is None:
        return ""
    for path in hc.root().glob("*/agents/*/meta.json"):
        try:
            meta = json.loads(path.read_text())
            if meta.get("engine", "claude") != engine:
                continue
            lim = (meta.get("runs") or [{}])[-1].get("limit_exit") or {}
            at = parse_iso(lim.get("at"))
            if not at or not own < at <= now:
                continue
            reset = parse_iso(lim.get("reset_at"))
            if reset and now < reset + LIMIT_SLACK:
                return f"newer {engine} limit holds until {(reset + LIMIT_SLACK).isoformat(timespec='minutes')}"
            if not reset and now - at <= RECOVERY_WINDOW:
                return f"newer {engine} limit has an unknown reset"
        except (OSError, ValueError, TypeError, AttributeError):
            continue
    return ""
