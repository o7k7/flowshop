#!/usr/bin/env python3
"""limit-reset.py <log>: when the usage limit that stopped a claude -p session resets, from its message.

Prints "<seconds from now> <the time here: HH:MM, with the date when it is not today>", or nothing when the
message names no time. Messages: "You've hit your 5-hour limit · resets 4:40pm (Europe/Istanbul)",
"resets Dec 15, 9am", "Your limit will reset at 5pm.", "Claude AI usage limit reached|1765555200" (Unix time).
A time without a zone, or in one this machine does not know, is read as local time. FLOW_LOOP_NOW (Unix seconds)
stands in for the clock (tests).
"""
import json
import os
import re
import sys
import time
from datetime import datetime, timedelta, timezone

MONTHS = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
EPOCH = re.compile(r"limit reached\|(\d{9,11})\b", re.I)
RESET = re.compile(
    r"\bresets?\b[^0-9|]{0,12}?"
    r"(?:(?P<mon>" + "|".join(MONTHS) + r")[a-z]*\.?\s+(?P<day>\d{1,2})(?:st|nd|rd|th)?,?\s+(?:at\s+)?)?"
    r"(?P<h>\d{1,2})(?::(?P<m>\d{2}))?\s*(?P<ap>[ap]\.?m\b\.?)?(?:\s*\((?P<tz>[^)]+)\))?",
    re.I)


def message(path):  # the result of a JSON log, else the whole output
    lines = open(path, encoding="utf-8", errors="replace").read().splitlines()
    for line in reversed(lines):
        line = line.strip()
        if line.startswith("{"):
            try:
                o = json.loads(line)
            except ValueError:
                continue
            if isinstance(o, dict) and o.get("type") == "result":
                return str(o.get("result") or "")
    return "\n".join(lines)


def zone(name):
    name = (name or "").strip()
    if name.upper() in ("UTC", "GMT"):
        return timezone.utc
    if name:
        try:
            from zoneinfo import ZoneInfo
            return ZoneInfo(name)
        except Exception:  # no zone database here (Windows without tzdata), or not a zone name
            pass
    return None


def reset_at(text, now):
    m = EPOCH.search(text)
    if m:
        return float(m.group(1))
    for m in RESET.finditer(text):
        h, mins, ap = int(m.group("h")), m.group("m"), (m.group("ap") or "").replace(".", "").lower()
        if not ap and mins is None:
            continue  # "resets 5": not a time
        mins = int(mins or 0)
        if ap:
            if not 1 <= h <= 12:
                continue
            h = h % 12 + (12 if ap == "pm" else 0)
        if h > 23 or mins > 59:
            continue
        tz = zone(m.group("tz"))
        here = datetime.fromtimestamp(now, tz) if tz else datetime.fromtimestamp(now).astimezone()
        try:
            when = here.replace(hour=h, minute=mins, second=0, microsecond=0)
            if m.group("mon"):
                when = when.replace(month=MONTHS.index(m.group("mon")[:3].lower()) + 1, day=int(m.group("day")))
                if when < here - timedelta(days=1):
                    when = when.replace(year=when.year + 1)
            elif when < here - timedelta(hours=1):
                when += timedelta(days=1)  # a time of day already past: tomorrow's
        except ValueError:
            continue
        return when.timestamp()
    return None


def main():
    if len(sys.argv) != 2:
        sys.exit("usage: limit-reset.py <log>")
    now = float(os.environ.get("FLOW_LOOP_NOW") or time.time())
    at = reset_at(message(sys.argv[1]), now)
    if at is None:
        return
    local, today = datetime.fromtimestamp(at), datetime.fromtimestamp(now)
    shown = local.strftime("%H:%M") if local.date() == today.date() else local.strftime("%b %d %H:%M")
    print("%d %s" % (round(at - now), shown))


if __name__ == "__main__":
    main()
