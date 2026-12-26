"""What the server keeps: devices, project names and media. One folder, one SQLite file, one server process.

Nothing is deleted except by `remove` (the owner, on the server). A file is "ready" only after its hash was checked and it is
safely on disk; the database says so last.
"""
import contextlib
import fcntl
import hashlib
import hmac
import os
import re
import secrets
import shutil
import sqlite3
import threading
import time

PART_SIZE = 8 * 1024 * 1024
MAX_SIZE = 50 * 1024 ** 3
KEEP_FREE = 2 * 1024 ** 3
MAX_PROJECTS = 5000
MAX_WAITING = 1000
CODE_LETTERS = "ABCDEFGHJKMNPQRSTUVWXYZ23456789"
CODE_SECONDS = 600
CODE_TRIES = 5
KINDS = ("photo", "video", "audio")
UUID = re.compile(r"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$")
SHA256 = re.compile(r"^[0-9a-f]{64}$")

SCHEMA = """
CREATE TABLE IF NOT EXISTS devices(id TEXT PRIMARY KEY, name TEXT NOT NULL, role TEXT NOT NULL, token TEXT NOT NULL UNIQUE,
  added REAL NOT NULL, seen REAL, revoked REAL);
CREATE TABLE IF NOT EXISTS codes(code TEXT PRIMARY KEY, role TEXT NOT NULL, until REAL NOT NULL);
CREATE TABLE IF NOT EXISTS settings(name TEXT PRIMARY KEY, value TEXT NOT NULL);
CREATE TABLE IF NOT EXISTS projects(id TEXT PRIMARY KEY, title TEXT NOT NULL, place INTEGER NOT NULL);
CREATE TABLE IF NOT EXISTS wanted(id TEXT PRIMARY KEY, title TEXT NOT NULL, device TEXT NOT NULL, project TEXT, asked REAL NOT NULL);
CREATE TABLE IF NOT EXISTS blobs(sha256 TEXT PRIMARY KEY, size INTEGER NOT NULL);
CREATE TABLE IF NOT EXISTS items(id TEXT PRIMARY KEY, device TEXT NOT NULL, name TEXT NOT NULL, kind TEXT NOT NULL, size INTEGER NOT NULL,
  sha256 TEXT NOT NULL, project TEXT, wanted TEXT, state TEXT NOT NULL, started REAL NOT NULL, ready REAL, taken REAL);
CREATE TABLE IF NOT EXISTS parts(item TEXT NOT NULL, number INTEGER NOT NULL, PRIMARY KEY(item, number));
"""


class Refused(Exception):
    """A request that is not done, with the HTTP status and a short word the clients know."""

    def __init__(self, status, word):
        super().__init__(word)
        self.status = status
        self.word = word


def digest(text):
    return hashlib.sha256(text.encode()).hexdigest()


def clean_text(value, longest, word):
    if not isinstance(value, str) or not value.strip() or len(value.encode("utf-8", "surrogatepass")) > longest:
        raise Refused(400, word)
    if any(ord(c) < 32 or ord(c) == 127 or 0xD800 <= ord(c) <= 0xDFFF for c in value):
        raise Refused(400, word)
    return value.strip()


def clean_name(value):
    name = clean_text(value, 255, "bad-name")
    if "/" in name or "\\" in name or name.startswith("."):
        raise Refused(400, "bad-name")
    return name


def clean_id(value):
    if not isinstance(value, str) or not UUID.match(value):
        raise Refused(400, "bad-id")
    return value


def sync_folder(path):
    handle = os.open(path, os.O_RDONLY)
    try:
        os.fsync(handle)
    finally:
        os.close(handle)


class Store:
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
        self.db.executescript(SCHEMA)
        self.item_locks = {}

    def close(self):
        with self.lock:
            self.db.close()

    def path(self, *names):
        return os.path.join(self.folder, *names)

    def blob(self, sha256):
        return self.path("blobs", sha256[:2], sha256)

    @contextlib.contextmanager
    def change(self):
        """One change to the database: all of it or nothing."""
        with self.lock:
            self.db.execute("BEGIN IMMEDIATE")
            try:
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
            lock = self.item_locks.setdefault(item, threading.Lock())
        with lock:
            yield

    # Devices

    def pairing_code(self, role):
        if role not in ("phone", "mac"):
            raise Refused(400, "bad-role")
        code = "".join(secrets.choice(CODE_LETTERS) for _ in range(10))
        with self.change() as db:
            db.execute("DELETE FROM codes")
            db.execute("DELETE FROM settings WHERE name='wrong'")
            db.execute("INSERT INTO codes VALUES(?,?,?)", (digest(code), role, self.clock() + CODE_SECONDS))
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
                db.execute("INSERT INTO devices(id,name,role,token,added) VALUES(?,?,?,?,?)",
                           (device, name, found["role"], digest(token), self.clock()))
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

    def revoke(self, device):
        with self.change() as db:
            return db.execute("UPDATE devices SET revoked=? WHERE id=? AND revoked IS NULL", (self.clock(), device)).rowcount > 0

    # Projects

    def set_projects(self, projects):
        if not isinstance(projects, list) or len(projects) > MAX_PROJECTS:
            raise Refused(400, "bad-projects")
        rows = {}
        for place, project in enumerate(projects):
            if not isinstance(project, dict):
                raise Refused(400, "bad-projects")
            rows[clean_text(project.get("id"), 200, "bad-projects")] = (clean_text(project.get("title"), 500, "bad-projects"), place)
        with self.change() as db:
            db.execute("DELETE FROM projects")
            db.executemany("INSERT INTO projects VALUES(?,?,?)", [(key, title, place) for key, (title, place) in rows.items()])

    def projects(self):
        return {"projects": [{"id": r["id"], "title": r["title"]} for r in self.all("SELECT * FROM projects ORDER BY place")],
                "wanted": [{"id": r["id"], "title": r["title"]} for r in self.all("SELECT * FROM wanted WHERE project IS NULL ORDER BY asked")]}

    def want_project(self, device, key, title):
        key, title = clean_id(key), clean_text(title, 200, "bad-name")
        with self.change() as db:
            row = db.execute("SELECT * FROM wanted WHERE id=?", (key,)).fetchone()
            if row is None:
                if db.execute("SELECT COUNT(*) FROM wanted WHERE project IS NULL").fetchone()[0] >= MAX_WAITING:
                    raise Refused(409, "too-many")
                db.execute("INSERT INTO wanted(id,title,device,asked) VALUES(?,?,?,?)", (key, title, device["id"], self.clock()))
            elif row["title"] != title:
                raise Refused(409, "other-item")
        return {"id": key, "title": title}

    def project_made(self, key, project):
        project = clean_text(project, 200, "bad-projects")
        with self.change() as db:
            if db.execute("UPDATE wanted SET project=? WHERE id=?", (project, clean_id(key))).rowcount == 0:
                raise Refused(404, "unknown")
        return {}

    # Media

    def parts_of(self, size):
        return max(1, -(-size // self.part_size))

    def start(self, device, key, wish):
        """Announces a file. The same announcement again tells which parts are missing."""
        key = clean_id(key)
        name, kind, size, sha256 = clean_name(wish.get("name")), wish.get("kind"), wish.get("size"), wish.get("sha256")
        project, wanted = wish.get("project"), wish.get("wanted")
        if kind not in KINDS or type(size) is not int or not 0 < size <= MAX_SIZE:
            raise Refused(400, "bad-file")
        if not isinstance(sha256, str) or not SHA256.match(sha256) or (project is None) == (wanted is None):
            raise Refused(400, "bad-file")
        if project is not None:
            project = clean_text(project, 200, "bad-file")
        else:
            wanted = clean_id(wanted)
        fields = (name, kind, size, sha256, project, wanted)
        with self.item_lock(key), self.files(), self.change() as db:  # always in this order, as in finish
            row = db.execute("SELECT * FROM items WHERE id=?", (key,)).fetchone()
            if row is not None:
                if tuple(row[c] for c in ("name", "kind", "size", "sha256", "project", "wanted")) != fields:
                    raise Refused(409, "other-item")
                # The same phone after it was connected again: it goes on with what it had begun.
                db.execute("UPDATE items SET device=? WHERE id=?", (device["id"], key))
            else:
                if project is not None and db.execute("SELECT 1 FROM projects WHERE id=?", (project,)).fetchone() is None:
                    raise Refused(404, "unknown-project")
                if wanted is not None and db.execute("SELECT 1 FROM wanted WHERE id=?", (wanted,)).fetchone() is None:
                    raise Refused(404, "unknown-project")
                stored = self.adopt(db, sha256, size)
                if not stored:
                    if db.execute("SELECT COUNT(*) FROM items WHERE state='receiving'").fetchone()[0] >= MAX_WAITING:
                        raise Refused(409, "too-many")
                    if self.free() - self.promised(db) - size < KEEP_FREE:
                        raise Refused(507, "disk-full")
                now = self.clock()
                db.execute("INSERT INTO items(id,device,name,kind,size,sha256,project,wanted,state,started,ready) VALUES(?,?,?,?,?,?,?,?,?,?,?)",
                           (key, device["id"], *fields, "ready" if stored else "receiving", now, now if stored else None))
        return self.progress(device, key)

    def promised(self, db):
        """Bytes other unfinished files still need."""
        total = 0
        for row in db.execute("SELECT i.size, COUNT(p.number) AS have FROM items i LEFT JOIN parts p ON p.item=i.id WHERE i.state='receiving' GROUP BY i.id"):
            total += max(0, row["size"] - row["have"] * self.part_size)
        return total

    def adopt(self, db, sha256, size):
        """Whether the file is stored already, also when the power went between putting it in place and noting it."""
        row = db.execute("SELECT size FROM blobs WHERE sha256=?", (sha256,)).fetchone()
        path = self.blob(sha256)
        there = os.path.isfile(path) and os.path.getsize(path) == size
        if there and row is None:
            db.execute("INSERT INTO blobs VALUES(?,?)", (sha256, size))
        return there

    def item(self, device, key):
        row = self.one("SELECT * FROM items WHERE id=?", clean_id(key))
        if row is None or (device["role"] == "phone" and row["device"] != device["id"]):
            raise Refused(404, "unknown")
        return row

    def progress(self, device, key):
        row = self.item(device, key)
        answer = {"id": key, "state": row["state"], "partSize": self.part_size, "missing": []}
        if row["state"] == "receiving":
            have = {r["number"] for r in self.all("SELECT number FROM parts WHERE item=?", key)}
            answer["missing"] = [n for n in range(self.parts_of(row["size"])) if n not in have]
        return answer

    def part_length(self, row, number):
        if not 0 <= number < self.parts_of(row["size"]):
            raise Refused(400, "bad-part")
        return min(self.part_size, row["size"] - number * self.part_size)

    def put_part(self, device, key, number, data, sha256):
        row = self.item(device, key)
        if len(data) != self.part_length(row, number) or hashlib.sha256(data).hexdigest() != sha256:
            raise Refused(400, "bad-part")
        with self.item_lock(key):
            self.check(device)
            if self.item(device, key)["state"] == "ready":
                return
            path = self.path("partial", key)
            handle = os.open(path, os.O_RDWR | os.O_CREAT, 0o600)
            try:
                view, offset = memoryview(data), number * self.part_size
                while view:
                    written = os.pwrite(handle, view, offset)
                    view, offset = view[written:], offset + written
                os.fsync(handle)
            except OSError as error:
                raise Refused(507, "disk-full") from error
            finally:
                os.close(handle)
            sync_folder(self.path("partial"))
            with self.change() as db:
                db.execute("INSERT OR IGNORE INTO parts VALUES(?,?)", (key, number))

    def finish(self, device, key):
        """Checks the whole file, puts it in place, and only then calls it ready."""
        with self.item_lock(key):
            row = self.item(device, key)
            if row["state"] == "ready":
                return self.progress(device, key)
            partial, final = self.path("partial", key), self.blob(row["sha256"])
            with self.files():
                with self.change() as db:
                    stored = self.adopt(db, row["sha256"], row["size"])
                    if stored:
                        self.mark_ready(db, key)
            if not stored:
                if self.progress(device, key)["missing"]:
                    raise Refused(409, "parts-missing")
                found = hashlib.sha256()
                try:
                    with open(partial, "rb") as file:
                        for chunk in iter(lambda: file.read(1024 * 1024), b""):
                            found.update(chunk)
                except FileNotFoundError:
                    pass
                if found.hexdigest() != row["sha256"]:
                    with self.change() as db:
                        db.execute("DELETE FROM parts WHERE item=?", (key,))
                    raise Refused(409, "wrong-hash")
                self.check(device)
                with self.files():
                    os.makedirs(os.path.dirname(final), mode=0o700, exist_ok=True)
                    os.replace(partial, final)
                    sync_folder(os.path.dirname(final))
                    sync_folder(self.path("blobs"))
                    self.placed()
                    with self.change() as db:
                        db.execute("INSERT OR IGNORE INTO blobs VALUES(?,?)", (row["sha256"], row["size"]))
                        self.mark_ready(db, key)
            with contextlib.suppress(FileNotFoundError):
                os.unlink(partial)
        return self.progress(device, key)

    def placed(self):
        """Between the file and the database; tests stop here."""

    def mark_ready(self, db, key):
        db.execute("UPDATE items SET state='ready', ready=? WHERE id=?", (self.clock(), key))
        db.execute("DELETE FROM parts WHERE item=?", (key,))

    def waiting(self):
        rows = self.all("SELECT i.*, w.title AS wanted_title, w.project AS made FROM items i LEFT JOIN wanted w ON w.id=i.wanted "
                        "WHERE i.state='ready' AND i.taken IS NULL ORDER BY i.ready, i.id LIMIT 1000")
        return {"items": [{"id": r["id"], "name": r["name"], "kind": r["kind"], "size": r["size"], "sha256": r["sha256"],
                           "project": r["project"] or r["made"], "wanted": r["wanted"], "wantedTitle": r["wanted_title"]} for r in rows]}

    def take(self, device, key):
        self.item(device, key)
        with self.change() as db:
            db.execute("UPDATE items SET taken=COALESCE(taken,?) WHERE id=? AND state='ready'", (self.clock(), key))
        return {}

    def remove(self, key):
        """By the owner only. The file goes when nothing else uses it."""
        with self.files():
            with self.change() as db:
                row = db.execute("SELECT * FROM items WHERE id=?", (clean_id(key),)).fetchone()
                if row is None:
                    return False
                db.execute("DELETE FROM items WHERE id=?", (key,))
                db.execute("DELETE FROM parts WHERE item=?", (key,))
                last = db.execute("SELECT 1 FROM items WHERE sha256=? AND state='ready'", (row["sha256"],)).fetchone() is None
                if last:
                    db.execute("DELETE FROM blobs WHERE sha256=?", (row["sha256"],))
            for path in [self.path("partial", key)] + ([self.blob(row["sha256"])] if last else []):
                with contextlib.suppress(FileNotFoundError):
                    os.unlink(path)
        return True
