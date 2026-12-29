"""python3 -m editday_inbox --data <folder> <command>; see --help"""
import argparse
import fcntl
import logging
import os
import signal
import sys
import threading
import time
import urllib.parse

from . import backup, doctor, qr, restore
from .store import Store
from .web import Server
from .words import CODE_SECONDS, Refused

PORT = 8790
DAY = 86400


def when(moment):
    return time.strftime("%Y-%m-%d %H:%M", time.localtime(moment)) if moment else "-"


def size(count):
    for unit in ("B", "kB", "MB"):
        if count < 1000:
            return f"{count:.0f} {unit}"
        count /= 1000
    return f"{count:.1f} GB"


def serve(store, port, until_input_ends=False):
    # One server for a folder: what is being written is only guarded inside one process.
    lock = os.open(store.path("server.lock"), os.O_RDWR | os.O_CREAT, 0o600)
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        sys.exit("error: a server for this folder is running already")
    store.sweep()
    server = Server(store, port)
    # Beside the server, because a long video takes a while to check.
    threading.Thread(target=store.tidy, daemon=True).start()
    for name in (signal.SIGTERM, signal.SIGINT):
        signal.signal(name, lambda *_: threading.Thread(target=server.shutdown).start())
    if until_input_ends:
        threading.Thread(target=lambda: (sys.stdin.buffer.read(), os._exit(0)), daemon=True).start()
    print(f"listening on 127.0.0.1:{server.server_address[1]}", flush=True)
    server.serve_forever()
    server.server_close()


def address_from(text):
    """The clients take nothing else, so it is said here already."""
    parts = urllib.parse.urlsplit(text)
    here = parts.scheme == "http" and parts.hostname in ("127.0.0.1", "localhost")
    if not (parts.scheme == "https" or here) or not parts.hostname or parts.username or parts.path.strip("/") or parts.query or parts.fragment:
        sys.exit("error: an address looks like https://box.tail1234.ts.net")
    return f"{parts.scheme}://{parts.netloc}"


def pair(store, role):
    address = store.setting("address") or doctor.own_address()
    code = store.pairing_code(role)
    code = f"{code[:5]}-{code[5:]}"
    # First on its own line, so it is easy to read and to copy.
    print(f"{code}   for one {role}, within {CODE_SECONDS // 60} minutes")
    if address is None:
        print("The address is not known yet: editday-inbox address https://<name>.ts.net")
        return
    invitation = f"EditDay {role} {address} {code}"
    if role == "phone":
        print(f"Address: {address}\nIn EditDay on the phone, tap Scan QR Code:\n")
        print(qr.terminal(invitation))
    else:
        print(f"In EditDay on the Mac: File, Media from Phone, and paste this line:\n{invitation}")


def clean(store, days, sure):
    """Room on the server: media the Mac has had for a while."""
    rows = store.all("SELECT * FROM items WHERE taken IS NOT NULL AND taken<? ORDER BY taken", store.clock() - days * DAY)
    for row in rows:
        print(row["id"], size(row["size"]), repr(row["name"]), "on the Mac since", when(row["taken"]))
    if not rows:
        print(f"nothing has been on the Mac for {days} days")
    elif sure or input(f"Delete these {len(rows)} from the server for good? The Mac keeps its own. [y/N] ").strip().lower() == "y":
        for row in rows:
            store.remove(row["id"])
        print("deleted")


def whole_path(folder):
    if not os.path.isabs(folder):
        sys.exit("error: give the whole path, starting with /")
    return folder


def guard(folder):
    """Files made by another user, root above all, would lock the server out of its own folder."""
    if os.path.exists(folder) and os.stat(folder).st_uid != os.geteuid():
        sys.exit("error: this folder belongs to another user; run it as that user (after install.sh: just `editday-inbox …`)")


def options():
    parser = argparse.ArgumentParser(prog="editday-inbox", description="Receives photos and videos from the phone for EditDay.")
    parser.add_argument("--data", required=True, help="folder for the database and the media")
    commands = parser.add_subparsers(dest="command", required=True)
    serving = commands.add_parser("serve", help="run the server")
    serving.add_argument("--port", type=int, default=PORT)
    serving.add_argument("--until-input-ends", action="store_true", help="for tests: stop when whoever started it is gone")
    commands.add_parser("pair", help="show a code for a new device").add_argument("role", choices=["phone", "mac"])
    commands.add_parser("address", help="show or set where the devices find this server").add_argument("address", nargs="?")
    commands.add_parser("devices", help="list the devices")
    commands.add_parser("revoke", help="shut a device out").add_argument("device")
    commands.add_parser("items", help="list the media")
    commands.add_parser("remove", help="delete media for good").add_argument("items", nargs="+")
    old = commands.add_parser("clean", help="delete media the Mac has had for a while; asks first")
    old.add_argument("--days", type=int, default=30)
    old.add_argument("--yes", action="store_true", help="do not ask")
    copy = commands.add_parser("backup", help="copy everything new to a folder on another disk")
    copy.add_argument("folder")
    copy.add_argument("--same-disk", action="store_true", help="for a try only: such a copy is lost with the disk")
    commands.add_parser("check-backup", help="read a whole backup again").add_argument("folder")
    back = commands.add_parser("restore", help="fill an empty data folder from a backup")
    back.add_argument("folder")
    back.add_argument("--snapshot", metavar="NAME", help="not the last copy but this one, such as inbox-20261224-020000.sqlite3")
    commands.add_parser("doctor", help="check the setup").add_argument("--port", type=int, default=PORT)
    return parser.parse_args()


def main():
    os.umask(0o077)
    wish = options()
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(message)s", stream=sys.stderr)
    guard(wish.data)
    try:
        if wish.command == "restore":
            name, count, notes = restore.restore(whole_path(wish.folder), wish.data, wish.snapshot)
            print(f"restored {name} with {count} files; connect the phone and the Mac again")
            for note in notes:
                print(f"NOTE: {note}")
        elif wish.command == "check-backup":
            print("{} is whole, {} files".format(*restore.check(whole_path(wish.folder))))
        else:
            run(wish, Store(wish.data))
    except (backup.Trouble, Refused) as error:
        sys.exit(f"error: {error}")
    except OSError as error:
        if wish.command not in ("backup", "check-backup", "restore"):
            raise
        sys.exit(f"error: {error.strerror}: {error.filename or wish.folder}")


def run(wish, store):
    if wish.command == "serve":
        serve(store, wish.port, wish.until_input_ends)
    elif wish.command == "pair":
        pair(store, wish.role)
    elif wish.command == "address":
        if wish.address:
            store.setting("address", address_from(wish.address))
        print(store.setting("address") or doctor.own_address() or "not known")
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
    elif wish.command == "clean":
        clean(store, wish.days, wish.yes)
    elif wish.command == "backup":
        print(f"copied {backup.backup(store, whole_path(wish.folder), wish.same_disk)} new files")
    elif wish.command == "doctor":
        found = doctor.look(store, wish.port, time.time())
        for fine, sentence in found:
            print({True: "ok     ", False: "PROBLEM", None: "unknown"}[fine], sentence)
        if any(fine is False for fine, _ in found):
            sys.exit(1)


if __name__ == "__main__":
    main()
