#!/usr/bin/env python3
"""prereqs.py [--wait SECONDS] < issue body: what a ticket needs on this machine and does not have now.

Checks the items of the spec's "### Prerequisites" part (the architect writes it, one thing per item):
  - env: GAME_TEST_DATABASE_URL (why)     an environment variable that is set and not empty
  - cmd: docker (why)                     a program on PATH
  - service: postgres (127.0.0.1:5432)    something that accepts connections at host:port
Prints one line per missing one: its kind, a tab, and what is wrong. Nothing is run, and no variable's value is
printed. Other items (free text, a service without host:port) are skipped: only what can be checked keeps a
ticket from starting. --wait: services that do not answer yet get that long (something was just started).
"""
import os
import re
import shutil
import socket
import sys
import time

HEADING = re.compile(r"^#{1,6}\s+(.*?)[\s#]*$")
ITEM = re.compile(r"^\s*(?:[-*]|\d+[.)])\s+(env|cmd|service)\s*:\s*(.+)$", re.I)
ADDRESS = re.compile(r"(\[[0-9A-Fa-f:]+\]|[A-Za-z0-9._-]+):(\d{1,5})(?!\d)")


def items(body):
    """The (kind, text) items under each "Prerequisites" heading, outside code blocks."""
    inside = fence = False
    for line in body.splitlines():
        if re.match(r"^\s*(```|~~~)", line):
            fence = not fence
            continue
        if fence:
            continue
        head = HEADING.match(line)
        if head:
            inside = head.group(1).strip().lower() == "prerequisites"
            continue
        item = ITEM.match(re.sub(r"[`*]", "", re.sub(r"^(\s*)\*(\s)", r"\1-\2", line))) if inside else None
        if item:
            yield item.group(1).lower(), item.group(2).strip()


def answers(address):
    try:
        with socket.create_connection(address, timeout=2):
            return True
    except (OSError, ValueError, OverflowError):
        return False


def main():
    wait = float(sys.argv[2]) if len(sys.argv) == 3 and sys.argv[1] == "--wait" else 0.0
    out, services = [], []
    for kind, text in items(sys.stdin.buffer.read().decode("utf-8", "replace")):
        if kind == "env":
            # Several names on one line too ("A_URL, B_KEY"); words of an explanation are not names.
            names = [x.strip() for x in text.split("(")[0].split(",")]
            for k, name in enumerate(names):
                if re.match(r"^[A-Za-z_]\w*$" if k == 0 else r"^[A-Z][A-Z0-9_]*$", name) and not os.environ.get(name):
                    out.append((kind, "%s is not set" % name))
        elif kind == "cmd":
            name = re.match(r"^[\w./+-]+", text)
            if name and not shutil.which(name.group(0)):
                out.append((kind, "%s is not on PATH" % name.group(0)))
        else:
            address = ADDRESS.search(text)
            if address:
                name = re.sub(r"(\s+at|\S+://)?$", "", text[:address.start()].split("(")[0].strip(" -,:")) or "a service"
                services.append((name, address.group(1), int(address.group(2))))
    end = time.monotonic() + wait
    while True:
        down = [s for s in services if not answers((s[1].strip("[]"), s[2]))]
        if not down or time.monotonic() >= end:
            break
        time.sleep(0.5)
    out += [("service", "%s does not answer at %s:%d" % s) for s in down]
    for line in dict.fromkeys(out):
        print("\t".join(line))


if __name__ == "__main__":
    main()
