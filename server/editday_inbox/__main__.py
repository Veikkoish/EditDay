"""python3 -m editday_inbox --data <folder> serve|pair|devices|revoke|items|remove"""
import argparse
import fcntl
import logging
import os
import signal
import sys
import threading
import time

from .store import Refused, Store
from .web import Server


def when(moment):
    return time.strftime("%Y-%m-%d %H:%M", time.localtime(moment)) if moment else "-"


def size(count):
    for unit in ("B", "kB", "MB"):
        if count < 1000:
            return f"{count:.0f} {unit}"
        count /= 1000
    return f"{count:.1f} GB"


def serve(store, port):
    # One server for a folder: what is being written is only guarded inside one process.
    lock = os.open(store.path("server.lock"), os.O_RDWR | os.O_CREAT, 0o600)
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        sys.exit("error: a server for this folder is running already")
    server = Server(store, port)
    for name in (signal.SIGTERM, signal.SIGINT):
        signal.signal(name, lambda *_: threading.Thread(target=server.shutdown).start())
    print(f"listening on 127.0.0.1:{server.server_address[1]}", flush=True)
    server.serve_forever()
    server.server_close()


def main():
    os.umask(0o077)
    parser = argparse.ArgumentParser(prog="editday_inbox", description="Receives photos and videos from the phone for EditDay.")
    parser.add_argument("--data", required=True, help="folder for the database and the media")
    commands = parser.add_subparsers(dest="command", required=True)
    commands.add_parser("serve", help="run the server").add_argument("--port", type=int, default=8790)
    commands.add_parser("pair", help="show a code for a new device").add_argument("role", choices=["phone", "mac"])
    commands.add_parser("devices", help="list the devices")
    commands.add_parser("revoke", help="shut a device out").add_argument("device")
    commands.add_parser("items", help="list the media")
    commands.add_parser("remove", help="delete media for good").add_argument("items", nargs="+")
    wish = parser.parse_args()
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(message)s", stream=sys.stderr)
    store = Store(wish.data)
    if wish.command == "serve":
        serve(store, wish.port)
    elif wish.command == "pair":
        code = store.pairing_code(wish.role)
        print(f"{code[:5]}-{code[5:]}   for one {wish.role}, within 10 minutes")
    elif wish.command == "devices":
        for row in store.all("SELECT * FROM devices ORDER BY added"):
            print(row["id"], row["role"], repr(row["name"]), "added", when(row["added"]), "seen", when(row["seen"]), "REVOKED" if row["revoked"] else "")
    elif wish.command == "revoke":
        if not store.revoke(wish.device):
            sys.exit("error: no such device")
    elif wish.command == "items":
        for row in store.all("SELECT * FROM items ORDER BY started"):
            print(row["id"], "taken" if row["taken"] else row["state"], size(row["size"]), repr(row["name"]), when(row["started"]))
    elif wish.command == "remove":
        for key in wish.items:
            try:
                if not store.remove(key):
                    sys.exit(f"error: no such item: {key}")
            except Refused:
                sys.exit(f"error: not an item: {key}")


if __name__ == "__main__":
    main()
