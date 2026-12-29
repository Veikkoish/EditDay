"""A copy on another disk. The database is copied while the server runs; stored files never change, so only new ones are copied.
The way back is in restore.py."""
import contextlib
import fcntl
import hashlib
import logging
import os
import re
import sqlite3
import stat
import time
import urllib.parse

from .words import sync_folder

log = logging.getLogger("editday-inbox")
KEEP = 14
ROUND = 30  # every stored file is read again once in so many days, here and on the backup disk
DAY = 86400
SUSPECTS = "suspects"
COPY = re.compile(r"inbox-[0-9]{8}-[0-9]{6}\.sqlite3")


class Trouble(Exception):
    """In words for the owner."""


class Unreadable(Exception):
    """A stored file that is gone, cannot be read, or is no plain file. A full disk on the other side is an OSError instead."""


def pieces(path):
    """The content of a plain file; links and devices somebody put there are not followed."""
    try:
        handle = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
        with open(handle, "rb") as source:
            if not stat.S_ISREG(os.fstat(handle).st_mode):
                raise Unreadable(path)
            while True:
                chunk = source.read(1024 * 1024)
                if not chunk:
                    return
                yield chunk
    except OSError as error:
        raise Unreadable(path) from error


def hashed(path, to=None):
    """The hash of a file, copied to `to` on the way. `to` is made anew: a link that lies there is taken away, not written through."""
    found = hashlib.sha256()
    if to:
        with contextlib.suppress(FileNotFoundError):
            os.unlink(to)
    with contextlib.closing(pieces(path)) as source, \
            (open(os.open(to, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600), "wb") if to else contextlib.nullcontext()) as target:
        for chunk in source:
            found.update(chunk)
            if target:
                target.write(chunk)
        if target:
            target.flush()
            os.fsync(target.fileno())
    return found.hexdigest()


def carry(source, target, sha256, placing=contextlib.nullcontext):
    """Copies one stored file. It gets its name only when it is whole and right, while `placing` is held; that may say no (False)."""
    os.makedirs(os.path.dirname(target), mode=0o700, exist_ok=True)
    fresh = target + ".new"
    try:
        if hashed(source, fresh) != sha256:
            return False
        with placing() as go:
            if go is False:
                return False
            os.replace(fresh, target)
            sync_folder(os.path.dirname(target))
        return True
    except Unreadable:
        return False
    finally:
        with contextlib.suppress(FileNotFoundError):
            os.unlink(fresh)


def right(path, sha256):
    """True, False when it is another content, None when it cannot be read just now, or is not there."""
    try:
        return hashed(path) == sha256
    except Unreadable:
        return None


def plain(path, size):
    """A file of its own, not a link to one."""
    try:
        found = os.lstat(path)
    except OSError:
        return False
    return stat.S_ISREG(found.st_mode) and found.st_size == size


def no_links(folder, path):
    """The backup disk may have been in other hands: a folder on it that leads elsewhere is not used."""
    real = os.path.join(os.path.realpath(folder), os.path.relpath(os.path.dirname(path), folder))
    if os.path.realpath(os.path.dirname(path)) != real:
        raise Trouble(f"a folder in the backup is a link to somewhere else: {os.path.dirname(path)}")


@contextlib.contextmanager
def alone(folder, writes=True):
    """One backup or check of a folder at a time. `writes` False: a disk that cannot be written any more may still be looked at."""
    try:
        lock = os.open(os.path.join(folder, "backup.lock"), os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW, 0o600)
    except OSError:
        if writes:
            raise
        yield
        return
    try:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise Trouble("another backup or check is running") from None
        yield
    finally:
        os.close(lock)


def blob(folder, owner, sha256):
    return os.path.join(folder, "blobs", owner, sha256[:2], sha256)


def stored(database):
    with contextlib.closing(sqlite3.connect(database)) as db:
        return db.execute("SELECT owner, sha256, size FROM blobs ORDER BY owner, sha256").fetchall()


def sound(db):
    try:
        return db.execute("PRAGMA integrity_check").fetchone()[0] == "ok"
    except sqlite3.DatabaseError:
        return False


def named(moment):
    return time.strftime("inbox-%Y%m%d-%H%M%S.sqlite3", time.gmtime(moment))


def newest(folder, now):
    """The last copy, and those that say they are from the future: made while the clock was wrong, so perhaps older than the last one."""
    names = copies(folder)
    if not names:
        raise Trouble(f"there is no backup in {folder}")
    past = [name for name in names if name <= named(now + DAY)]
    if not past:
        raise Trouble(f"every copy in {folder} is from the future; set the clock, or name one: {' '.join(names)}")
    return past[-1], names[len(past):]


def copies(folder):
    try:
        return sorted(name for name in os.listdir(folder) if COPY.fullmatch(name))
    except OSError as error:
        raise Trouble(f"cannot read {folder}: {error.strerror}") from None


def backup(store, folder, same_disk=False):
    """Copies what is new. Returns how many files that were."""
    folder = os.path.abspath(folder)
    if not os.path.isdir(folder):
        raise Trouble(f"{folder} is not there; is the backup disk connected?")
    if os.stat(folder).st_dev == os.stat(store.folder).st_dev and not same_disk:
        raise Trouble("the backup is on the same disk as the media, so it dies with it (is the backup disk mounted?)")
    with alone(folder):
        try:
            return copy_all(store, folder)
        except sqlite3.Error as error:
            raise Trouble(f"the list of the files could not be copied: {error}") from None


def copy_all(store, folder):
    name = named(store.clock())
    fresh = os.path.join(folder, "database.new")
    for beside in ("", "-journal", "-wal", "-shm"):
        with contextlib.suppress(FileNotFoundError):
            os.unlink(fresh + beside)
    os.close(os.open(fresh, os.O_RDWR | os.O_CREAT | os.O_EXCL, 0o600))
    with contextlib.closing(sqlite3.connect(fresh)) as copy:
        with store.lock:
            store.db.backup(copy)
        copy.execute("PRAGMA journal_mode=DELETE")
        copy.execute("DELETE FROM parts")  # unfinished files are not copied; the phone sends them again
        copy.commit()
        if not sound(copy):
            raise Trouble("the server's database is damaged; the copies made before stay as they are")
    new, broken, trouble = 0, [], None
    files = stored(fresh)
    turn, found = due(store, files), suspects(folder)
    again = turn | {(owner, sha256) for owner, sha256, _ in files if f"{owner} {sha256}" in found}
    for owner, sha256, size in files:
        here, there = store.blob(owner, sha256), blob(folder, owner, sha256)
        no_links(folder, there)
        try:
            kept = plain(there, size)
            if kept and (owner, sha256) not in again and os.path.isfile(here):
                continue
            kept = kept and right(there, sha256)
            if kept and right(here, sha256):
                continue
            if not kept and carry(here, there, sha256):
                new += 1
                continue
            if store.one("SELECT 1 FROM blobs WHERE owner=? AND sha256=?", owner, sha256) is None:
                continue  # removed by the owner meanwhile
            if give_back(store, there, owner, sha256):
                log.warning("repaired from the backup: %s", sha256[:12])
                continue
        except OSError as error:
            trouble = trouble or error.strerror  # one file, not the night
        broken.append(sha256[:12])
    handle = os.open(fresh, os.O_RDONLY)
    os.fsync(handle)
    os.close(handle)
    os.replace(fresh, os.path.join(folder, name))
    for beside in ("-journal", "-wal", "-shm"):
        with contextlib.suppress(FileNotFoundError):
            os.unlink(fresh + beside)
    sync_folder(folder)
    # The longest list stays too: a server that began again with an empty folder must not push out what the old one had.
    lists = [old for old in copies(folder) if old <= name]
    longest = max(lists, key=lambda old: (length(os.path.join(folder, old)), old))
    for old in lists[:-KEEP]:
        if old != longest:
            with contextlib.suppress(OSError):
                os.unlink(os.path.join(folder, old))
    if files:
        store.setting("reread", " ".join(max(turn)))
    if broken:
        raise Trouble(f"{len(broken)} stored files are damaged or gone on this server, or could not be copied{f' ({trouble})' if trouble else ''}; "
                      f"everything else is copied: {' '.join(broken[:10])}")
    with contextlib.suppress(OSError):
        os.unlink(os.path.join(folder, SUSPECTS))
    if longest != name and not files and store.one("SELECT 1 FROM projects") is None and store.one("SELECT 1 FROM items") is None:
        raise Trouble(f"this server is empty, but {longest} knows of {length(os.path.join(folder, longest))} files; is the data disk there?")
    store.setting("backup", store.clock())
    return new


def length(path):
    """How many files a list knows of; 0 when it does not open."""
    try:
        with contextlib.closing(sqlite3.connect(f"file:{urllib.parse.quote(path)}?mode=ro&immutable=1", uri=True)) as db:
            return db.execute("SELECT COUNT(*) FROM blobs").fetchone()[0]
    except sqlite3.Error:
        return 0


def suspects(folder):
    """What a check found bad, so that the next backup reads it whether it is its turn or not."""
    try:
        return set(b"".join(pieces(os.path.join(folder, SUSPECTS))).decode("ascii", "replace").splitlines())
    except Unreadable:
        return set()


def suspect(folder, names):
    path = os.path.join(folder, SUSPECTS)
    with contextlib.suppress(OSError):  # a disk that cannot be written any more
        with contextlib.suppress(FileNotFoundError):
            os.unlink(path)
        with open(os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600), "w", encoding="ascii") as file:
            file.write("".join(f"{owner} {sha256}\n" for owner, sha256 in names))


def due(store, files):
    """The files whose turn it is to be read again: the next thirtieth after those of the last time, however long ago that was."""
    names = [(owner, sha256) for owner, sha256, _ in files]
    last = tuple((store.setting("reread") or "").split(" "))
    count = -(-len(names) // ROUND)
    return set([name for name in names if name > last][:count] or names[:count])


def give_back(store, copy, owner, sha256):
    """A stored file that went bad or missing on the server, from the good one on the backup disk."""
    @contextlib.contextmanager
    def placing():  # only now, so that nothing waits while a long video is copied
        with store.files():
            yield store.one("SELECT 1 FROM blobs WHERE owner=? AND sha256=?", owner, sha256) is not None
    # A check may have put it aside after a disk that read wrongly once.
    return any(carry(source, store.blob(owner, sha256), sha256, placing) for source in (copy, copy + ".bad"))
