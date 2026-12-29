#!/usr/bin/env python3
"""Update Suzuri's standard SKK index outside the input method process."""

import argparse
import fcntl
import hashlib
import json
import os
import plistlib
import re
import sqlite3
import subprocess
import sys
import tempfile
import uuid
from pathlib import Path
from urllib.request import urlopen

ROOT = Path.home() / "Library/Application Support/Suzuri/Dictionaries"
LABEL = "com.ekeminusyou.suzuri.dictionary-update"
AGENT = Path.home() / "Library/LaunchAgents" / (LABEL + ".plist")
API = "https://api.github.com/repos/skk-dev/dict/contents/SKK-JISYO.L"
SOURCE = "https://raw.githubusercontent.com/skk-dev/dict/master/SKK-JISYO.L"


def fetch(url, limit):
    with urlopen(url, timeout=30) as response:
        data = response.read(limit + 1)
    if len(data) > limit:
        raise ValueError("Download exceeds size limit")
    return data


def digest(path):
    with path.open("rb") as stream:
        h = hashlib.sha256()
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            h.update(block)
        return h.hexdigest()


def atomic(path, data):
    with tempfile.TemporaryDirectory(dir=path.parent) as staging:
        temp = Path(staging) / "new"
        temp.write_bytes(data)
        os.replace(temp, path)


def state(root):
    path = root / "active.json"
    if not path.exists():
        return {"current": None}
    data = json.loads(path.read_bytes())
    if not isinstance(data, dict) or "current" not in data:
        raise ValueError("Invalid dictionary manifest")
    for key in ("current", "previous"):
        entry = data.get(key)
        if entry is not None and not (
            re.fullmatch("[0-9a-f]{64}", entry["index"])
            and re.fullmatch("[0-9a-f]{40}", entry["blob"])
        ):
            raise ValueError("Invalid dictionary manifest")
    return data


def valid(root, entry):
    if not entry:
        return True
    path = root / (entry["index"] + ".sqlite")
    return path.is_file() and digest(path) == entry["index"]


def activate(root, old, new):
    if not valid(root, new):
        raise ValueError("Invalid index checksum")
    previous = old["current"]
    if not valid(root, previous):
        previous = old.get("previous")
    if previous == new:
        previous = old.get("previous")
    data = {"current": new, "previous": previous, "generation": uuid.uuid4().hex}
    atomic(root / "active.json", json.dumps(data).encode())
    # Only retire an index previously managed by this updater.
    retired = old.get("previous")
    if retired and all(
        not e or e["index"] != retired["index"] for e in (new, previous)
    ):
        try:
            (root / (retired["index"] + ".sqlite")).unlink(missing_ok=True)
        except OSError as error:
            print(f"Unable to retire old index: {error}", file=sys.stderr)


def install(root, old, blob, data):
    # Match GitHub's Git blob ID before parsing the EUC-JP source.
    actual = hashlib.sha1(b"blob %d\0" % len(data) + data).hexdigest()
    if actual != blob:
        raise ValueError("SKK-JISYO.L does not match the published Git blob")
    with tempfile.TemporaryDirectory(dir=root) as staging:
        source = Path(staging) / "SKK-JISYO.L"
        index = Path(staging) / "terms.sqlite"
        source.write_bytes(data)
        subprocess.run(
            [sys.executable, Path(__file__).with_name("index-skk.py"), source, index],
            check=True,
        )
        with sqlite3.connect(index) as db:
            if db.execute("PRAGMA quick_check").fetchall() != [("ok",)]:
                raise ValueError("SQLite validation failed")
            # Reject a truncated or incompatible standard dictionary.
            if (
                db.execute("SELECT count(*) FROM terms").fetchone()[0] < 100000
                or db.execute("SELECT count(*) FROM annotations").fetchone()[0] < 10000
            ):
                raise ValueError("Incomplete SKK dictionary")
        db.close()
        checksum = digest(index)
        os.replace(index, root / (checksum + ".sqlite"))
        activate(root, old, {"index": checksum, "blob": blob})


def run(root, action):
    try:
        old = state(root)
    except (ValueError, KeyError, TypeError):
        if action != "bundled":
            raise
        atomic(root / "active.json", b'{"current":null}')
        old = {"current": None}
    current = old["current"]
    if action == "status":
        for key in ("current", "previous"):
            if key not in old:
                continue
            entry = old[key]
            print(
                key,
                entry["blob"] if entry else "bundled",
                "ok" if valid(root, entry) else "invalid",
            )
        return
    if action == "rollback":
        if "previous" not in old:
            raise ValueError("No previous dictionary")
        activate(root, old, old["previous"])
    elif action == "bundled":
        if current:
            activate(root, old, None)
    else:
        blob = json.loads(fetch(API, 65536))["sha"]
        if not re.fullmatch("[0-9a-f]{40}", blob):
            raise ValueError("Invalid upstream blob ID")
        if current and current["blob"] == blob and valid(root, current):
            print("Up to date", blob)
            return
        if action == "check":
            print("Available", blob)
            return
        install(root, old, blob, fetch(SOURCE, 16 * 1024 * 1024))
    run(root, "status")


def schedule(enable):
    domain = f"gui/{os.getuid()}"
    if enable:
        AGENT.parent.mkdir(parents=True, exist_ok=True)
        if AGENT.exists():
            raise ValueError("Schedule already exists")
        job = {
            "Label": LABEL,
            "ProgramArguments": [
                sys.executable,
                str(Path(__file__).resolve()),
                "update",
            ],
            "StartCalendarInterval": {"Day": 1, "Hour": 12, "Minute": 0},
            "ProcessType": "Background",
            "Nice": 15,
        }
        atomic(AGENT, plistlib.dumps(job))
        try:
            subprocess.run(["launchctl", "bootstrap", domain, AGENT], check=True)
        except Exception:
            AGENT.unlink()
            raise
    elif AGENT.exists():
        subprocess.run(["launchctl", "bootout", domain, AGENT], check=True)
        AGENT.unlink()


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "action",
        choices=[
            "status",
            "check",
            "update",
            "rollback",
            "bundled",
            "monthly-on",
            "monthly-off",
        ],
    )
    args = parser.parse_args()
    os.umask(0o077)
    try:
        if args.action.startswith("monthly-"):
            schedule(args.action == "monthly-on")
        else:
            ROOT.mkdir(parents=True, exist_ok=True)
            with (ROOT / "lock").open("a") as lock:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
                run(ROOT, args.action)
    except (
        OSError,
        ValueError,
        KeyError,
        TypeError,
        sqlite3.Error,
        subprocess.CalledProcessError,
    ) as error:
        sys.exit(f"Dictionary operation failed: {error}")
