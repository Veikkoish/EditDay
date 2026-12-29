"""`doctor`: looks at what can go wrong with the setup. Changes nothing."""
import json
import os
import shutil
import socket
import stat
import subprocess

from .words import KEEP_FREE

DAY = 86400


def said(*command):
    """What a program prints, or None when it is not there or fails."""
    if shutil.which(command[0]) is None:
        return None
    try:
        done = subprocess.run(command, capture_output=True, text=True, timeout=20)
    except (OSError, subprocess.TimeoutExpired):
        return None
    return done.stdout if done.returncode == 0 else None


def own_address():
    """This machine's name in the private network."""
    try:
        name = json.loads(said("tailscale", "status", "--json") or "{}")["Self"]["DNSName"].rstrip(".")
    except (ValueError, KeyError, TypeError, AttributeError):
        return None
    return f"https://{name}" if name else None


def open_to_others(port, tables=("/proc/net/tcp", "/proc/net/tcp6")):
    """Whether something on this machine listens on the port for more than this machine. None: cannot tell."""
    found = None
    for table in tables:
        try:
            with open(table, encoding="ascii") as file:
                lines = file.readlines()[1:]
        except OSError:
            continue
        found = found or False
        for line in lines:
            address, state = line.split()[1], line.split()[3]
            host, _, number = address.rpartition(":")
            loopback = host.endswith("7F") if len(host) == 8 else host in ("0" * 24 + "01000000", "0" * 16 + "FFFF00000100007F")
            if state == "0A" and int(number, 16) == port and not loopback:
                found = True
    return found


def serving(text, port):
    """From `tailscale serve status --json`: whether it passes requests on to us, and whether it does so for the whole internet. None: cannot tell."""
    try:
        value = json.loads(text) if text is not None else None
    except ValueError:
        value = None
    if not isinstance(value, dict):
        return None, None
    whole = json.dumps(value)
    return f"127.0.0.1:{port}" in whole or f"localhost:{port}" in whole, funnel(value)


def funnel(value):
    """At every level: what runs only as long as its terminal is open is written deeper down."""
    if isinstance(value, list):
        return any(funnel(part) for part in value)
    if not isinstance(value, dict):
        return False
    return any((bool(any(part.values()) if isinstance(part, dict) else part) if name == "AllowFunnel" else funnel(part)) for name, part in value.items())


def encrypted(folder):
    """Whether the folder is on an encrypted disk. None: cannot tell."""
    device = said("findmnt", "-n", "-o", "SOURCE", "--target", folder)
    if not device:
        return None
    kinds = said("lsblk", "-n", "-s", "-o", "TYPE", device.strip().split("[")[0])
    return None if not kinds else "crypt" in kinds.split()


def look(store, port, now):
    """(fine, sentence) for each thing; fine is None when it cannot be told."""
    out = []
    mode = stat.S_IMODE(os.stat(store.folder).st_mode)
    out.append((mode & 0o077 == 0, "only the server's user can open the media"))
    try:
        socket.create_connection(("127.0.0.1", port), timeout=3).close()
        out.append((True, "the server is running"))
    except OSError:
        out.append((False, "the server is not running: systemctl status editday-inbox"))
    wide = open_to_others(port)
    out.append((None if wide is None else not wide, f"port {port} is closed to other machines"))
    if shutil.which("tailscale") is None:
        out.append((False, "Tailscale is not installed: https://tailscale.com/download/linux"))
    else:
        to_us, public = serving(said("tailscale", "serve", "status", "--json"), port)
        out.append((to_us, f"your own devices reach the server through Tailscale (else: sudo tailscale serve --bg {port})"))
        out.append((None if public is None else not public, "nothing is open to the internet through Tailscale Funnel (else: sudo tailscale funnel reset)"))
    address = store.setting("address") or own_address()
    out.append((address is not None, f"address: {address}" if address else "no address known: editday-inbox address https://…"))
    out.append((encrypted(store.folder), "the disk is encrypted"))
    free = store.free() - KEEP_FREE
    out.append((free > 20 * 10 ** 9, f"{max(0, free) / 10 ** 9:.0f} GB free for media"))
    last = float(store.setting("backup") or 0)
    out.append((now - last < 3 * DAY, f"last backup {(now - last) / DAY:.0f} days ago" if last else "no backup has ever been made"))
    return out
