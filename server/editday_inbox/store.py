"""What the server keeps: devices, project names and media. One folder, one SQLite file, one server process.

Nothing is deleted except by `remove` (the owner, on the server). A file is "ready" only after its hash was checked and it is
safely on disk; the database says so last.
"""
import contextlib
import fcntl
import hmac
import os
import re
import secrets
import shutil
import sqlite3
import threading
import time

from .media import Media
from .words import (CODE_LETTERS, CODE_SECONDS, CODE_TRIES, KEEP_FREE, MAX_PROJECTS, MAX_WAITING, PART_SIZE, Refused, clean_id, clean_text,
                    digest, sync_folder)

VERSION = 2
# Everybody's things carry an owner, taken from the device that asks and never from what it says. There is one for now (docs/plans/cloud-service.md).
OWNER = "me"

SCHEMA = """
CREATE TABLE devices(id TEXT PRIMARY KEY, owner TEXT NOT NULL, name TEXT NOT NULL, role TEXT NOT NULL, token TEXT NOT NULL UNIQUE,
  added REAL NOT NULL, seen REAL, revoked REAL);
CREATE TABLE codes(code TEXT PRIMARY KEY, owner TEXT NOT NULL, role TEXT NOT NULL, until REAL NOT NULL);
CREATE TABLE settings(name TEXT PRIMARY KEY, value TEXT NOT NULL);
CREATE TABLE projects(owner TEXT NOT NULL, id TEXT NOT NULL, title TEXT NOT NULL, place INTEGER NOT NULL, PRIMARY KEY(owner, id));
CREATE TABLE wanted(id TEXT PRIMARY KEY, owner TEXT NOT NULL, title TEXT NOT NULL, device TEXT NOT NULL, project TEXT, asked REAL NOT NULL);
CREATE TABLE blobs(owner TEXT NOT NULL, sha256 TEXT NOT NULL, size INTEGER NOT NULL, PRIMARY KEY(owner, sha256));
CREATE TABLE items(id TEXT PRIMARY KEY, owner TEXT NOT NULL, device TEXT NOT NULL, name TEXT NOT NULL, kind TEXT NOT NULL, size INTEGER NOT NULL,
  sha256 TEXT NOT NULL, project TEXT, wanted TEXT, place INTEGER NOT NULL DEFAULT 0, state TEXT NOT NULL, started REAL NOT NULL, ready REAL, taken REAL);
CREATE TABLE parts(item TEXT NOT NULL, number INTEGER NOT NULL, PRIMARY KEY(item, number));
"""
# Version 1 had no owner, and was never numbered.
FROM_1 = """
ALTER TABLE devices RENAME TO old_devices; ALTER TABLE projects RENAME TO old_projects; ALTER TABLE wanted RENAME TO old_wanted;
ALTER TABLE blobs RENAME TO old_blobs; ALTER TABLE items RENAME TO old_items; ALTER TABLE parts RENAME TO old_parts;
ALTER TABLE settings RENAME TO old_settings; DROP TABLE codes;
""" + SCHEMA + """
INSERT INTO devices SELECT id,'me',name,role,token,added,seen,revoked FROM old_devices;
INSERT INTO projects SELECT 'me',id,title,place FROM old_projects;
INSERT INTO wanted SELECT id,'me',title,device,project,asked FROM old_wanted;
INSERT INTO blobs SELECT 'me',sha256,size FROM old_blobs;
INSERT INTO items SELECT id,'me',device,name,kind,size,sha256,project,wanted,0,state,started,ready,taken FROM old_items;
INSERT INTO parts SELECT item,number FROM old_parts;
INSERT INTO settings SELECT name,value FROM old_settings;
DROP TABLE old_devices; DROP TABLE old_projects; DROP TABLE old_wanted; DROP TABLE old_blobs; DROP TABLE old_items; DROP TABLE old_parts; DROP TABLE old_settings;
"""


class Store(Media):
    def __init__(self, folder, part_size=PART_SIZE, free=None, clock=time.time):
        self.folder = os.path.abspath(folder)
        self.part_size = part_size
        self.clock = clock
        self.free = free or (lambda: shutil.disk_usage(self.folder).free)
        for path in (self.folder, self.path("blobs"), self.path("partial")):
            os.makedirs(path, mode=0o700, exist_ok=True)
        os.chmod(self.folder, 0o700)
        database = self.path("inbox.sqlite3")
        os.close(os.open(database, os.O_RDWR | os.O_CREAT, 0o600))
        self.lock = threading.RLock()
        self.db = sqlite3.connect(database, check_same_thread=False, isolation_level=None, timeout=20)
        self.db.row_factory = sqlite3.Row
        self.db.execute("PRAGMA journal_mode=WAL")
        self.db.execute("PRAGMA synchronous=FULL")
        self.prepare()
        self.item_locks = {}

    def prepare(self):
        """Makes the tables, or brings those of an earlier version up to date, all at once or not at all."""
        if self.db.execute("PRAGMA user_version").fetchone()[0] == VERSION:
            return  # without waiting for anything: `revoke` has to work at once
        with self.files(), self.change() as db:
            version = db.execute("PRAGMA user_version").fetchone()[0]
            if version > VERSION:
                raise SystemExit("error: this folder was made by a newer version of the server")
            if version == VERSION:
                return
            old = db.execute("SELECT 1 FROM sqlite_master WHERE name='items'").fetchone() is not None
            if old:
                # Moving a folder again after a power cut does no harm: the version is written last.
                os.makedirs(self.path("blobs", OWNER), mode=0o700, exist_ok=True)
                for name in os.listdir(self.path("blobs")):
                    if re.fullmatch(r"[0-9a-f]{2}", name):
                        os.rename(self.path("blobs", name), self.path("blobs", OWNER, name))
                sync_folder(self.path("blobs"))
            for statement in (FROM_1 if old else SCHEMA).split(";"):
                if statement.strip():
                    db.execute(statement)
            db.execute(f"PRAGMA user_version={VERSION}")

    def close(self):
        with self.lock:
            self.db.close()

    def path(self, *names):
        return os.path.join(self.folder, *names)

    def blob(self, owner, sha256):
        return self.path("blobs", owner, sha256[:2], sha256)

    def setting(self, name, value=None):
        if value is not None:
            with self.change() as db:
                db.execute("INSERT OR REPLACE INTO settings VALUES(?,?)", (name, str(value)))
            return value
        row = self.one("SELECT value FROM settings WHERE name=?", name)
        return row["value"] if row else None

    @contextlib.contextmanager
    def change(self, device=None):
        """One change to the database: all of it or nothing, and only while the device that asks for it is still welcome."""
        with self.lock:
            self.db.execute("BEGIN IMMEDIATE")
            try:
                if device is not None:
                    self.check(device)
                yield self.db
            except BaseException:
                self.db.execute("ROLLBACK")
                raise
            self.db.execute("COMMIT")

    def one(self, query, *values):
        with self.lock:
            return self.db.execute(query, values).fetchone()

    def all(self, query, *values):
        with self.lock:
            return self.db.execute(query, values).fetchall()

    @contextlib.contextmanager
    def files(self):
        """Held while a stored file is claimed, put in place or removed; also against `remove` in another process."""
        handle = os.open(self.path("files.lock"), os.O_RDWR | os.O_CREAT, 0o600)
        try:
            fcntl.flock(handle, fcntl.LOCK_EX)
            yield
        finally:
            os.close(handle)

    @contextlib.contextmanager
    def item_lock(self, item):
        with self.lock:
            entry = self.item_locks.setdefault(item, [threading.Lock(), 0])
            entry[1] += 1
        try:
            with entry[0]:
                yield
        finally:
            with self.lock:
                entry[1] -= 1
                if entry[1] == 0:
                    del self.item_locks[item]

    # Devices

    def pairing_code(self, role):
        if role not in ("phone", "mac"):
            raise Refused(400, "bad-role")
        code = "".join(secrets.choice(CODE_LETTERS) for _ in range(10))
        with self.change() as db:
            db.execute("DELETE FROM codes")
            db.execute("DELETE FROM settings WHERE name='wrong'")
            db.execute("INSERT INTO codes VALUES(?,?,?,?)", (digest(code), OWNER, role, self.clock() + CODE_SECONDS))
        return code

    def pair(self, code, name):
        name = clean_text(name, 100, "bad-name")
        given = digest(re.sub(r"[\s-]", "", code).upper()) if isinstance(code, str) else ""
        token = secrets.token_urlsafe(32)
        with self.change() as db:
            found = None
            for row in db.execute("SELECT * FROM codes WHERE until>?", (self.clock(),)).fetchall():
                if hmac.compare_digest(row["code"], given):
                    found = row
            if found:
                device = secrets.token_hex(8)
                db.execute("DELETE FROM codes")
                db.execute("INSERT INTO devices(id,owner,name,role,token,added) VALUES(?,?,?,?,?,?)",
                           (device, found["owner"], name, found["role"], digest(token), self.clock()))
                return {"device": device, "role": found["role"], "token": token}
            row = db.execute("SELECT value FROM settings WHERE name='wrong'").fetchone()
            wrong = int(row["value"]) + 1 if row else 1
            if wrong >= CODE_TRIES:
                db.execute("DELETE FROM codes")
                wrong = 0
            db.execute("INSERT OR REPLACE INTO settings VALUES('wrong',?)", (str(wrong),))
        raise Refused(403, "wrong-code")

    def device(self, token):
        row = self.one("SELECT * FROM devices WHERE token=? AND revoked IS NULL", digest(token))
        if row is None:
            raise Refused(401, "unknown-device")
        if (row["seen"] or 0) < self.clock() - 60:
            with self.change() as db:
                db.execute("UPDATE devices SET seen=? WHERE id=?", (self.clock(), row["id"]))
        return row

    def check(self, device):
        """Still welcome? Asked again after a slow body and during a long answer."""
        if self.one("SELECT 1 FROM devices WHERE id=? AND revoked IS NULL", device["id"]) is None:
            raise Refused(401, "unknown-device")

    def revoke(self, device, by=None):
        """`by` None: from the server's own command line."""
        owner = by["owner"] if by is not None else None
        with self.change(by) as db:
            return db.execute("UPDATE devices SET revoked=? WHERE id=? AND revoked IS NULL AND (? IS NULL OR owner=?)",
                              (self.clock(), device, owner, owner)).rowcount > 0

    def devices(self, device):
        rows = self.all("SELECT * FROM devices WHERE owner=? AND revoked IS NULL ORDER BY added", device["owner"])
        return {"devices": [{"id": r["id"], "name": r["name"], "role": r["role"], "added": r["added"], "seen": r["seen"],
                             "you": r["id"] == device["id"]} for r in rows]}

    def status(self):
        backup = self.setting("backup")
        return {"free": max(0, self.free() - KEEP_FREE), "backup": float(backup) if backup else None}

    # Projects

    def set_projects(self, device, projects):
        if not isinstance(projects, list) or len(projects) > MAX_PROJECTS:
            raise Refused(400, "bad-projects")
        rows = {}
        for place, project in enumerate(projects):
            if not isinstance(project, dict):
                raise Refused(400, "bad-projects")
            rows[clean_text(project.get("id"), 200, "bad-projects")] = (clean_text(project.get("title"), 500, "bad-projects"), place)
        owner = device["owner"]
        with self.change(device) as db:
            db.execute("DELETE FROM projects WHERE owner=?", (owner,))
            db.executemany("INSERT INTO projects VALUES(?,?,?,?)", [(owner, key, title, place) for key, (title, place) in rows.items()])

    def projects(self, device):
        owner = device["owner"]
        wanted = self.all("SELECT * FROM wanted WHERE project IS NULL AND owner=? ORDER BY asked", owner)
        return {"projects": [{"id": r["id"], "title": r["title"]} for r in self.all("SELECT * FROM projects WHERE owner=? ORDER BY place", owner)],
                "wanted": [{"id": r["id"], "title": r["title"]} for r in wanted]}

    def want_project(self, device, key, title):
        key, title, owner = clean_id(key), clean_text(title, 200, "bad-name"), device["owner"]
        with self.change(device) as db:
            row = db.execute("SELECT * FROM wanted WHERE id=?", (key,)).fetchone()
            if row is None:
                if db.execute("SELECT COUNT(*) FROM wanted WHERE project IS NULL AND owner=?", (owner,)).fetchone()[0] >= MAX_WAITING:
                    raise Refused(409, "too-many")
                db.execute("INSERT INTO wanted(id,owner,title,device,asked) VALUES(?,?,?,?,?)", (key, owner, title, device["id"], self.clock()))
            elif row["title"] != title or row["owner"] != owner:
                raise Refused(409, "other-item")
        return {"id": key, "title": title}

    def project_made(self, device, key, project):
        project = clean_text(project, 200, "bad-projects")
        with self.change(device) as db:
            if db.execute("UPDATE wanted SET project=? WHERE id=? AND owner=?", (project, clean_id(key), device["owner"])).rowcount == 0:
                raise Refused(404, "unknown")
        return {}
