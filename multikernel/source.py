#!/usr/bin/env python3
"""Print the verified path to a locally acquired upstream source checkout."""

import argparse
import json
from pathlib import Path
import subprocess


def verify(source, pin):
    def git(*args):
        return subprocess.check_output(["git", "-C", str(source), *args], text=True).strip()

    if not (source / ".git").exists():
        raise ValueError(f"Missing local source checkout: {source}")
    if git("remote", "get-url", "origin") != pin["origin"]:
        raise ValueError(f"Unexpected upstream origin: {source}")
    if git("rev-parse", "HEAD") != pin["revision"]:
        raise ValueError(f"Expected {pin['revision']} at {source}")
    if git("status", "--porcelain", "--untracked-files=normal"):
        raise ValueError(f"Expected a clean upstream checkout: {source}")
    if not (source / pin["license_file"]).is_file():
        raise ValueError(f"Missing upstream license: {source}")


def checkout(name):
    directory = Path(__file__).resolve().parent
    source = directory.parent / "third_party" / name
    pin = json.loads((directory / "sources.json").read_text())[name]
    verify(source, pin)
    for path, feed in pin.get("feeds", {}).items():
        verify(source / path, feed)
    return source


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("project", choices=["linux-stable", "libernt"])
    args = parser.parse_args()
    try:
        print(checkout(args.project))
    except (ValueError, subprocess.CalledProcessError) as error:
        parser.exit(1, f"{error}\n")
