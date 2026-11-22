#!/usr/bin/env python3
"""Exercise the guest control channel with a private socketpair and one app."""

import argparse
from pathlib import Path
import secrets
import socket
import struct
import subprocess
import time


FRAME = struct.Struct("!4sBBBB16s")
LISTEN = b"FIDEBOOK_GUEST_BROKER_LISTEN"


def wait_for_port(guest, log):
    deadline = time.monotonic() + 15
    with log.open("rb") as serial:
        tail = b""
        while time.monotonic() < deadline and guest.poll() is None:
            tail += serial.read(8192)
            if LISTEN in tail:
                return
            tail = tail[-len(LISTEN):]
            time.sleep(0.04)
    raise RuntimeError("Guest did not open the broker port")


def exchange(channel, session, op, seq, value):
    frame = FRAME.pack(b"FBOS", 1, op, seq, value, session)
    channel.sendall(frame)
    response = bytearray()
    while len(response) < FRAME.size:
        chunk = channel.recv(FRAME.size - len(response))
        if not chunk:
            raise RuntimeError("Guest closed the channel during a reply")
        response.extend(chunk)
    magic, version, operation, received_seq, result, received_session = FRAME.unpack(response)
    if (magic, version, operation, received_seq, received_session) != (
        b"FBOS", 1, op | 0x80, seq, session
    ):
        raise RuntimeError("Invalid broker reply")
    return frame, result


def boot(qemu, log, mode):
    host, backend = socket.socketpair()
    with host, backend, log.open("wb") as serial:
        fd = backend.fileno()
        command = qemu + [
            "-chardev", f"socket,id=broker,fd={fd}",
            "-device", "virtio-serial-pci",
            "-device", "virtserialport,chardev=broker,nr=1,name=org.fidebook.broker",
        ]
        with subprocess.Popen(command, pass_fds=(fd,), stdin=subprocess.DEVNULL,
                              stdout=serial, stderr=subprocess.STDOUT) as guest:
            backend.close()
            try:
                wait_for_port(guest, log)
                host.settimeout(3)
                session = secrets.token_bytes(16)
                for op, seq in [(1, 0), (2, 1)]:
                    if exchange(host, session, op, seq, 0)[1] != 0:
                        raise RuntimeError(f"Guest rejected operation {op}")
                if mode == "foreign-session":
                    foreign = bytes([session[0] ^ 1]) + session[1:]
                    host.sendall(FRAME.pack(b"FBOS", 1, 3, 2, 1, foreign))
                else:
                    frame, result = exchange(host, session, 3, 2, 1)
                    if result != 42:
                        raise RuntimeError(f"Sample returned {result}, expected 42")
                    if mode == "replay":
                        host.sendall(frame)
                    elif exchange(host, session, 4, 3, 0)[1] != 0:
                        raise RuntimeError("Guest rejected the stop request")
                if guest.wait(timeout=8) != 0:
                    raise RuntimeError("QEMU failed during broker shutdown")
            finally:
                if guest.poll() is None:
                    guest.kill()

    lines = log.read_bytes().splitlines()
    expected = 0 if mode == "foreign-session" else 1
    if lines.count(b"FIDEBOOK_GUEST_ELF_OK") != expected:
        raise RuntimeError(f"Expected {expected} sample executions")
    rejected = b"FIDEBOOK_GUEST_BROKER_REJECT" in lines
    if (mode != "launch") != rejected:
        raise RuntimeError("Guest rejection did not match expectation")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("log", type=Path)
    parser.add_argument("mode", choices=["launch", "replay", "foreign-session"])
    parser.add_argument("qemu", nargs=argparse.REMAINDER)
    args = parser.parse_args()
    if not args.qemu:
        parser.error("a QEMU command is required")
    try:
        boot(args.qemu, args.log, args.mode)
    except (RuntimeError, OSError, subprocess.TimeoutExpired) as error:
        parser.exit(1, f"{error}\n")
    print(f"FIDEBOOK_LINUX_BROKER_PASS {args.mode}")


if __name__ == "__main__":
    main()
