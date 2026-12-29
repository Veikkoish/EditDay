"""Photos, videos and sounds: announced, sent in parts, checked, kept. Part of `Store`."""
import contextlib
import hashlib
import logging
import os
import secrets
import socket

from .words import KEEP_FREE, KINDS, MAX_SIZE, MAX_WAITING, SHA256, Refused, clean_id, clean_name, clean_text, sync_folder

log = logging.getLogger("editday-inbox")
CHUNK = 1024 * 1024
# Unfinished files count only while their device may send the rest. They are kept: connected again, the phone goes on with them.
WELCOME = "JOIN devices d ON d.id=i.device AND d.revoked IS NULL"
FIELDS = ("owner", "name", "kind", "size", "sha256", "project", "wanted")


class Media:
    def parts_of(self, size):
        return max(1, -(-size // self.part_size))

    def start(self, device, key, wish):
        """Announces a file. The same announcement again tells which parts are missing."""
        key, owner = clean_id(key), device["owner"]
        name, kind, size, sha256 = clean_name(wish.get("name")), wish.get("kind"), wish.get("size"), wish.get("sha256")
        project, wanted, place = wish.get("project"), wish.get("wanted"), wish.get("place", 0)
        if kind not in KINDS or type(size) is not int or not 0 < size <= MAX_SIZE or type(place) is not int or not 0 <= place < 2 ** 53:
            raise Refused(400, "bad-file")
        if not isinstance(sha256, str) or not SHA256.match(sha256) or (project is None) == (wanted is None):
            raise Refused(400, "bad-file")
        if project is not None:
            project = clean_text(project, 200, "bad-file")
        else:
            wanted = clean_id(wanted)
        fields = (owner, name, kind, size, sha256, project, wanted)
        # Said again: answered without waiting for a check of the whole file that may be going on.
        row = self.one("SELECT * FROM items WHERE id=? AND device=?", key, device["id"])
        if row is not None and tuple(row[c] for c in FIELDS) == fields:
            return self.progress(device, key)
        with self.item_lock(key), self.files(), self.change(device) as db:  # always in this order, as in finish
            row = db.execute("SELECT * FROM items WHERE id=?", (key,)).fetchone()
            if row is not None:
                if tuple(row[c] for c in FIELDS) != fields:
                    raise Refused(409, "other-item")
                # The same phone after it was connected again: it goes on with what it had begun, if there still is room.
                counted = db.execute("SELECT 1 FROM devices WHERE id=? AND revoked IS NULL", (row["device"],)).fetchone() is not None
                have = db.execute("SELECT COUNT(*) FROM parts WHERE item=?", (key,)).fetchone()[0]
                if row["state"] == "receiving" and not counted and have < self.parts_of(size) and self.free() - self.promised(db) - max(0, size - have * self.part_size) < KEEP_FREE:
                    raise Refused(507, "disk-full")
                db.execute("UPDATE items SET device=? WHERE id=?", (device["id"], key))
            else:
                if project is not None and db.execute("SELECT 1 FROM projects WHERE owner=? AND id=?", (owner, project)).fetchone() is None:
                    raise Refused(404, "unknown-project")
                if wanted is not None and db.execute("SELECT 1 FROM wanted WHERE owner=? AND id=?", (owner, wanted)).fetchone() is None:
                    raise Refused(404, "unknown-project")
                stored = self.there(owner, sha256, size)
                if not stored:
                    if db.execute(f"SELECT COUNT(*) FROM items i {WELCOME} WHERE i.state='receiving' AND i.owner=?", (owner,)).fetchone()[0] >= MAX_WAITING:
                        raise Refused(409, "too-many")
                    if self.free() - self.promised(db) - size < KEEP_FREE:
                        raise Refused(507, "disk-full")
                now = self.clock()
                db.execute("INSERT INTO items(id,device,owner,name,kind,size,sha256,project,wanted,place,state,started) VALUES(?,?,?,?,?,?,?,?,?,?,'receiving',?)",
                           (key, device["id"], *fields, place, now))
                if stored:
                    # Nothing to send. `settle` reads the stored one first: should it have gone bad, the phone is asked for the parts after all.
                    db.executemany("INSERT INTO parts VALUES(?,?)", ((key, number) for number in range(self.parts_of(size))))
        return self.progress(device, key)

    def promised(self, db):
        """Bytes other unfinished files still need. A device that was shut out sends no more."""
        total = 0
        for row in db.execute(f"SELECT i.size, COUNT(p.number) AS have FROM items i {WELCOME} LEFT JOIN parts p ON p.item=i.id "
                              "WHERE i.state='receiving' GROUP BY i.id"):
            total += max(0, row["size"] - row["have"] * self.part_size)
        return total

    def there(self, owner, sha256, size):
        path = self.blob(owner, sha256)
        return os.path.isfile(path) and os.path.getsize(path) == size

    def adopt(self, key, owner, sha256, size):
        """Whether this owner's file is stored already and still right, also when the power went between putting it in place and noting it.
        One that is not, or cannot be read, stays where it is until a good one takes its place."""
        path, found = self.blob(owner, sha256), hashlib.sha256()
        try:
            with open(path, "rb") as file:
                read = os.fstat(file.fileno())
                for chunk in iter(lambda: file.read(CHUNK), b""):
                    found.update(chunk)
        except FileNotFoundError:
            return False
        except OSError as error:
            log.warning("a stored file cannot be read: %s %s", sha256[:12], error.strerror)
            return False
        if found.hexdigest() != sha256:
            log.warning("a stored file went bad: %s", sha256[:12])
            return False
        with self.files(), self.change() as db:
            try:
                now = os.stat(path)
            except FileNotFoundError:
                return False  # removed by the owner meanwhile
            if (now.st_ino, now.st_mtime_ns) != (read.st_ino, read.st_mtime_ns):
                return False  # another one is there now; whoever asks again reads that
            db.execute("INSERT OR IGNORE INTO blobs VALUES(?,?,?)", (owner, sha256, size))
            self.mark_ready(db, key)
        return True

    def item(self, device, key):
        row = self.one("SELECT * FROM items WHERE id=? AND owner=?", clean_id(key), device["owner"])
        if row is None or (device["role"] == "phone" and row["device"] != device["id"]):
            raise Refused(404, "unknown")
        return row

    def missing(self, row):
        have = {r["number"] for r in self.all("SELECT number FROM parts WHERE item=?", row["id"])}
        return [n for n in range(self.parts_of(row["size"])) if n not in have]

    def progress(self, device, key):
        row = self.item(device, key)
        return {"id": key, "state": row["state"], "partSize": self.part_size, "missing": self.missing(row) if row["state"] == "receiving" else []}

    def part_length(self, row, number):
        if not 0 <= number < self.parts_of(row["size"]):
            raise Refused(400, "bad-part")
        return min(self.part_size, row["size"] - number * self.part_size)

    def put_part(self, device, key, number, chunks, sha256):
        """`chunks` go to a file of their own first, so many slow parts at once take no memory and a bad one spoils nothing.
        True when nothing is missing any more."""
        length = self.part_length(self.item(device, key), number)
        spool = self.path("partial", f"{key}.{number}.{secrets.token_hex(4)}.new")
        try:
            found, count = hashlib.sha256(), 0
            with self.disk(), open(spool, "xb") as file:
                for chunk in chunks:
                    file.write(chunk)
                    found.update(chunk)
                    count += len(chunk)
            if count != length or found.hexdigest() != sha256:
                raise Refused(400, "bad-part")
            with self.item_lock(key):
                self.check(device)
                row = self.item(device, key)
                if row["state"] == "ready" or number not in self.missing(row):
                    return False
                with self.disk():
                    self.copy_part(spool, self.path("partial", key), number * self.part_size)
                with self.change(device) as db:
                    there = db.execute("SELECT 1 FROM items WHERE id=?", (key,)).fetchone() is not None
                    if there:
                        db.execute("INSERT OR IGNORE INTO parts VALUES(?,?)", (key, number))
                if not there:  # removed by the owner meanwhile
                    self.drop_partial(key)
                    raise Refused(404, "unknown")
                return not self.missing(row)
        finally:
            with contextlib.suppress(FileNotFoundError):
                os.unlink(spool)

    @contextlib.contextmanager
    def disk(self):
        """A disk that does not take more. A lost connection is an OSError too, but not that."""
        try:
            yield
        except (ConnectionError, socket.timeout):
            raise
        except OSError as error:
            log.warning("cannot write: %s", error.strerror)
            raise Refused(507, "disk-full") from error

    def copy_part(self, spool, path, offset):
        handle = os.open(path, os.O_RDWR | os.O_CREAT, 0o600)
        try:
            with open(spool, "rb") as file:
                for chunk in iter(lambda: file.read(CHUNK), b""):
                    view = memoryview(chunk)
                    while view:
                        written = os.pwrite(handle, view, offset)
                        view, offset = view[written:], offset + written
            os.fsync(handle)
        finally:
            os.close(handle)
        sync_folder(self.path("partial"))

    def finish(self, device, key):
        """Checks the whole file, puts it in place, and only then calls it ready."""
        self.item(device, key)
        self.settle(key, asked=device)
        return self.progress(device, key)

    def settle(self, key, asked=None):
        """`asked` None: by the server itself after the last part, because the phone may be asleep by then. The phone hears of wrong bytes when
        it asks, so until then they stay as they are."""
        with self.item_lock(key):
            row = self.one("SELECT * FROM items WHERE id=?", key)
            if row is None or row["state"] == "ready":
                return
            owner, sha256 = row["owner"], row["sha256"]
            partial, final = self.path("partial", key), self.blob(owner, sha256)
            if not self.adopt(key, owner, sha256, row["size"]):
                if not os.path.exists(partial):
                    # It counted on a stored file that has gone bad: now the phone has to send it.
                    with self.change() as db:
                        db.execute("DELETE FROM parts WHERE item=?", (key,))
                if self.missing(row):
                    if asked is None:
                        return
                    raise Refused(409, "parts-missing")
                found = hashlib.sha256()
                with contextlib.suppress(FileNotFoundError), open(partial, "rb") as file:
                    for chunk in iter(lambda: file.read(CHUNK), b""):
                        found.update(chunk)
                if found.hexdigest() != sha256:
                    if asked is None:
                        return
                    with self.change(asked) as db:
                        db.execute("DELETE FROM parts WHERE item=?", (key,))
                    raise Refused(409, "wrong-hash")
                if asked is not None:
                    self.check(asked)
                with self.files():
                    if self.one("SELECT 1 FROM items WHERE id=?", key) is None:
                        return self.drop_partial(key)  # removed by the owner meanwhile
                    os.makedirs(os.path.dirname(final), mode=0o700, exist_ok=True)
                    os.replace(partial, final)
                    for folder in (os.path.dirname(final), self.path("blobs", owner), self.path("blobs"), self.path("partial")):
                        sync_folder(folder)
                    self.placed()
                    with self.change() as db:
                        db.execute("INSERT OR IGNORE INTO blobs VALUES(?,?,?)", (owner, sha256, row["size"]))
                        self.mark_ready(db, key)
            self.drop_partial(key)

    def drop_partial(self, key):
        with contextlib.suppress(FileNotFoundError):
            os.unlink(self.path("partial", key))

    def sweep(self):
        """Before the server listens: half-written parts go."""
        for name in os.listdir(self.path("partial")):
            if name.endswith(".new"):
                with contextlib.suppress(FileNotFoundError):
                    os.unlink(self.path("partial", name))

    def tidy(self):
        """When the server starts: files whose last part came just before the stop are finished."""
        for row in self.all("SELECT * FROM items WHERE state='receiving'"):
            try:
                if not self.missing(row):
                    self.settle(row["id"])
            except Exception:
                log.exception("failed: tidy")

    def placed(self):
        """Between the file and the database; tests stop here."""

    def mark_ready(self, db, key):
        db.execute("UPDATE items SET state='ready', ready=? WHERE id=?", (self.clock(), key))
        db.execute("DELETE FROM parts WHERE item=?", (key,))

    def stop(self, device, key):
        """The phone takes back a file it has not sent whole; the original is still on the phone. What is ready stays."""
        with self.item_lock(key):
            try:
                row = self.item(device, key)
            except Refused as error:
                if error.word == "bad-id":
                    raise
                return {}  # never announced, or stopped before
            if row["state"] == "receiving":
                with self.change(device) as db:
                    db.execute("DELETE FROM items WHERE id=?", (key,))
                    db.execute("DELETE FROM parts WHERE item=?", (key,))
                with contextlib.suppress(FileNotFoundError):
                    os.unlink(self.path("partial", key))
        return {}

    def waiting(self, device):
        """What the Mac can fetch, in the order of the phone, and what is still on its way there."""
        owner = device["owner"]
        rows = self.all("SELECT i.*, w.title AS wanted_title, w.project AS made FROM items i LEFT JOIN wanted w ON w.id=i.wanted AND w.owner=i.owner "
                        "WHERE i.owner=? AND i.state='ready' AND i.taken IS NULL ORDER BY i.place, i.started, i.id LIMIT 1000", owner)
        coming = self.all(f"SELECT COALESCE(i.project, w.project) AS target, i.wanted, COUNT(*) AS files, SUM(i.size) AS size FROM items i {WELCOME} "
                          "LEFT JOIN wanted w ON w.id=i.wanted AND w.owner=i.owner WHERE i.owner=? AND i.state='receiving' "
                          "GROUP BY COALESCE(i.project, w.project), i.wanted", owner)
        return {"items": [{"id": r["id"], "name": r["name"], "kind": r["kind"], "size": r["size"], "sha256": r["sha256"], "place": r["place"],
                           "project": r["project"] or r["made"], "wanted": r["wanted"], "wantedTitle": r["wanted_title"]} for r in rows],
                "coming": [{"project": r["target"], "wanted": r["wanted"], "files": r["files"], "size": r["size"]} for r in coming]}

    def take(self, device, key):
        self.item(device, key)
        with self.change(device) as db:
            db.execute("UPDATE items SET taken=COALESCE(taken,?) WHERE id=? AND state='ready'", (self.clock(), key))
        return {}

    def arrived(self, device):
        """Which files of this phone the Mac has."""
        rows = self.all("SELECT id FROM items WHERE owner=? AND device=? AND taken IS NOT NULL ORDER BY taken DESC LIMIT 1000", device["owner"], device["id"])
        return {"taken": [r["id"] for r in rows]}

    def remove(self, key):
        """By the owner only, on the server. The file goes when nothing else uses it."""
        with self.files():
            with self.change() as db:
                row = db.execute("SELECT * FROM items WHERE id=?", (clean_id(key),)).fetchone()
                if row is None:
                    return False
                db.execute("DELETE FROM items WHERE id=?", (key,))
                db.execute("DELETE FROM parts WHERE item=?", (key,))
                last = db.execute("SELECT 1 FROM items WHERE owner=? AND sha256=? AND state='ready'", (row["owner"], row["sha256"])).fetchone() is None
                if last:
                    db.execute("DELETE FROM blobs WHERE owner=? AND sha256=?", (row["owner"], row["sha256"]))
            for path in [self.path("partial", key)] + ([self.blob(row["owner"], row["sha256"])] if last else []):
                with contextlib.suppress(FileNotFoundError):
                    os.unlink(path)
        return True
