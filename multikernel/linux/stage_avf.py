#!/usr/bin/env python3
"""Verify a Domain L build and stage the two AVF guest boot files."""

import argparse
import errno
import fcntl
import hashlib
from pathlib import Path
import shutil


ASSETS = {"arch/x86/boot/bzImage": "kernel", "initramfs.cpio": "initramfs.cpio"}


def stage(source, runner, dest):
    with (source / ".build.lock").open("r+b") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except OSError as error:
            if error.errno != errno.EAGAIN:
                raise
            raise ValueError("The Linux guest build or boot is already running") from error

        checksums = {}
        for line in (source / "SHA256SUMS").read_text().splitlines():
            digest, name = line.split(maxsplit=1)
            if name in ASSETS:
                if name in checksums:
                    raise ValueError(f"Duplicate guest checksum for {name}")
                checksums[name] = digest
        if checksums.keys() != ASSETS.keys():
            raise ValueError("The guest manifest must cover the kernel and initramfs")
        if not runner.is_file():
            raise ValueError("The Android AVF runner is missing")

        if dest is not None:
            dest.mkdir()
        for name, output in ASSETS.items():
            asset = source / name
            if asset.is_symlink() or not asset.is_file() or not 0 < asset.stat().st_size <= 64 * 1024**2:
                raise ValueError(f"Invalid guest artifact: {name}")
            if dest is not None:
                asset = Path(shutil.copyfile(asset, dest / output))
            with asset.open("rb") as stream:
                digest = hashlib.sha256()
                for chunk in iter(lambda: stream.read(1024 * 1024), b""):
                    digest.update(chunk)
            if digest.hexdigest() != checksums[name]:
                raise ValueError(f"Guest checksum mismatch: {name}")
        if dest is not None:
            shutil.copyfile(runner, dest / "run.sh")
            (dest / "SHA256SUMS").write_text("".join(
                f"{checksums[name]}  {output}\n" for name, output in ASSETS.items()
            ))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    parser.add_argument("runner", type=Path)
    parser.add_argument("destination", nargs="?", type=Path)
    args = parser.parse_args()
    try:
        stage(args.source, args.runner, args.destination)
    except (OSError, ValueError) as error:
        parser.exit(1, f"AVF Linux payload: {error}\n")


if __name__ == "__main__":
    main()
