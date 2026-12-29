"""From a backup to a new server, and a look at whether that would work. The backup disk may have been in other hands: its database is only read, and what passes the same checks as a
request goes into a new one. Devices, codes and settings are not taken over, so every device has to be connected again."""
import contextlib
import math
import os
import shutil
import sqlite3
import time
import urllib.parse

from .backup import COPY, Trouble, alone, blob, carry, copies, length, newest, no_links, right, sound, suspect
from .store import OWNER, SCHEMA, VERSION
from .words import KINDS, MAX_SIZE, SHA256, Refused, clean_id, clean_name, clean_text, sync_folder

COLUMNS = {
    "projects": "owner,id,title,place",
    "wanted": "id,owner,title,device,project,asked",
    "blobs": "owner,sha256,size",
    "items": "id,owner,device,name,kind,size,sha256,project,wanted,place,state,started,ready,taken",
}


def whole(value, most):
    if type(value) is not int or not 0 <= value <= most:
        raise Refused(400, "bad-number")
    return value


def moment(value, needed=True):
    if value is None and not needed:
        return None
    if type(value) not in (int, float) or not math.isfinite(value):
        raise Refused(400, "bad-number")
    return value


def mine(owner):
    if owner != OWNER:
        raise Refused(400, "bad-owner")
    return owner


def device(value):
    """Only to tell a phone's own files apart; the device itself is not known any more."""
    return value if isinstance(value, str) and len(value) == 16 and set(value) <= set("0123456789abcdef") else "-"


def hash_of(value):
    if not isinstance(value, str) or not SHA256.match(value):
        raise Refused(400, "bad-file")
    return value


def optional(check, value, *more):
    return None if value is None else check(value, *more)


def project(r):
    return mine(r["owner"]), clean_text(r["id"], 200, "bad"), clean_text(r["title"], 500, "bad"), whole(r["place"], 2 ** 53)


def wanted(r):
    return (clean_id(r["id"]), mine(r["owner"]), clean_text(r["title"], 200, "bad"), device(r["device"]),
            optional(clean_text, r["project"], 200, "bad"), moment(r["asked"]))


def file(r):
    return mine(r["owner"]), hash_of(r["sha256"]), whole(r["size"], MAX_SIZE)


def item(r):
    if r["kind"] not in KINDS or r["state"] not in ("receiving", "ready") or (r["project"] is None) == (r["wanted"] is None):
        raise Refused(400, "bad-file")
    return (clean_id(r["id"]), mine(r["owner"]), device(r["device"]), clean_name(r["name"]), r["kind"], whole(r["size"], MAX_SIZE), hash_of(r["sha256"]),
            optional(clean_text, r["project"], 200, "bad"), optional(clean_id, r["wanted"]), whole(r["place"], 2 ** 53), r["state"],
            moment(r["started"]), moment(r["ready"], needed=False), moment(r["taken"], needed=False))


def read(path):
    """The rows that are what they should be, and how many are not."""
    rows, strange = {}, 0
    try:
        # `immutable`: no journal beside it is played back over it.
        with contextlib.closing(sqlite3.connect(f"file:{urllib.parse.quote(path)}?mode=ro&immutable=1", uri=True)) as db:
            db.row_factory = sqlite3.Row
            db.execute("PRAGMA trusted_schema=OFF")
            if not sound(db):
                raise Trouble(f"{os.path.basename(path)} is damaged; choose an earlier one with --snapshot")
            if db.execute("PRAGMA user_version").fetchone()[0] != VERSION:
                raise Trouble("this backup is from another version of the server")
            tables = {row[0] for row in db.execute("SELECT name FROM sqlite_master WHERE type='table'")}
            for table, check in (("projects", project), ("wanted", wanted), ("blobs", file), ("items", item)):
                if table not in tables:
                    raise Trouble(f"{os.path.basename(path)} is not a backup of this server")
                rows[table] = []
                for row in db.execute(f"SELECT {COLUMNS[table]} FROM {table}"):
                    try:
                        rows[table].append(check(row))
                    except Refused:
                        strange += 1
    except sqlite3.Error as error:
        raise Trouble(f"{os.path.basename(path)} cannot be read: {error}") from None
    return rows, strange


def check(folder, clock=time.time):
    """Reads the whole backup again. Returns how many files are right. One with other content is put aside, so the next backup copies it anew."""
    with alone(folder, writes=False):
        name, future = newest(folder, clock())
        rows, strange = read(os.path.join(folder, name))
        bad = []
        for owner, sha256, _ in rows["blobs"]:
            path = blob(folder, owner, sha256)
            no_links(folder, path)
            if right(path, sha256):
                continue
            bad.append((owner, sha256))
            if right(path, sha256) is False and not os.path.lexists(path + ".bad"):  # read twice: some disks err once
                with contextlib.suppress(OSError):
                    os.replace(path, path + ".bad")
        if bad:
            suspect(folder, bad)
    if bad:
        raise Trouble(f"{len(bad)} of {len(rows['blobs'])} files are missing, damaged or cannot be read; make a backup now to copy them again: "
                      + " ".join(sha256[:12] for _, sha256 in bad[:10]))
    if strange:
        raise Trouble(f"{name} has {strange} entries that no server writes; has somebody changed this disk?")
    if future:
        raise Trouble(f"{name} is whole, but these say they are from the future; move them away: {' '.join(future)}")
    return name, len(rows["blobs"])


def restore(folder, data, snapshot=None, clock=time.time):
    """Fills an empty data folder. Returns the name of the copy, how many files came back, and sentences about what did not."""
    if os.path.lexists(data) and (os.path.islink(data) or not os.path.isdir(data) or set(os.listdir(data)) - {"lost+found"}):
        raise Trouble(f"{data} is not empty; move it away first (all of it, not only the database)")
    if snapshot is not None and not COPY.fullmatch(snapshot):
        raise Trouble(f"not the name of a copy: {snapshot}")
    name, future = (snapshot, []) if snapshot else newest(folder, clock())
    path = os.path.join(folder, name)
    if os.path.islink(path) or not os.path.isfile(path):
        raise Trouble(f"{name} is not in {folder}")
    rows, strange = read(path)
    if snapshot is None and not rows["blobs"] and not rows["projects"]:
        # A server that began again with nothing, and was backed up like that.
        full = max(copies(folder), key=lambda old: (length(os.path.join(folder, old)), old))
        if count := length(os.path.join(folder, full)):
            raise Trouble(f"the last copy, {name}, is of an empty server; this one knows of {count} files: --snapshot {full}")
    os.makedirs(data, mode=0o700, exist_ok=True)
    try:
        return fill(folder, data, name, rows, strange, future)
    except BaseException:
        # It was empty before, so all of this is from here, and the next try finds it empty again.
        shutil.rmtree(os.path.join(data, "blobs"), ignore_errors=True)
        for name in ("restore.new", "inbox.sqlite3"):
            with contextlib.suppress(FileNotFoundError):
                os.unlink(os.path.join(data, name))
        raise


def fill(folder, data, name, rows, strange, future):
    if shutil.disk_usage(data).free < sum(size for _, _, size in rows["blobs"]):
        raise Trouble("the media does not fit on this disk")
    good = {}
    for owner, sha256, size in rows["blobs"]:
        target = blob(data, owner, sha256)
        source = blob(folder, owner, sha256)
        if (carry(source, target, sha256) or carry(source + ".bad", target, sha256)) and os.path.getsize(target) == size:
            good[sha256] = size
    if rows["blobs"] and not good:
        raise Trouble("not one stored file in this backup is whole; is it the right folder?")
    state, sha, size = 10, 6, 5
    lost = [row for row in rows["items"] if row[state] == "ready" and good.get(row[sha]) != row[size]]
    rows["blobs"] = [row for row in rows["blobs"] if row[1] in good]
    rows["items"] = [row for row in rows["items"] if row not in lost]
    build(data, rows)
    notes = [f"damaged or missing in the backup, not restored: {row[3]!r}{' (the Mac has it)' if row[13] else ''}" for row in lost]
    if strange:
        notes.append(f"{strange} entries of the backup were not what a server writes and were left out")
    if future:
        notes.append(f"left aside, because they say they are from the future: {' '.join(future)}")
    return name, len(good), notes


def build(data, rows):
    fresh = os.path.join(data, "restore.new")
    os.close(os.open(fresh, os.O_RDWR | os.O_CREAT | os.O_EXCL, 0o600))
    with contextlib.closing(sqlite3.connect(fresh)) as db:
        db.executescript(SCHEMA)
        for table, values in rows.items():
            marks = ",".join("?" * len(COLUMNS[table].split(",")))
            db.executemany(f"INSERT OR IGNORE INTO {table}({COLUMNS[table]}) VALUES({marks})", values)
        db.execute(f"PRAGMA user_version={VERSION}")
        db.commit()
        if not sound(db):
            raise Trouble("the new database is damaged; is this disk all right?")
    handle = os.open(fresh, os.O_RDONLY)
    os.fsync(handle)
    os.close(handle)
    os.replace(fresh, os.path.join(data, "inbox.sqlite3"))
    sync_folder(data)
