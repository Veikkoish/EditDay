import os
import shutil
import sqlite3
import subprocess
import sys
import tempfile
import threading
import unittest
import uuid

from editday_inbox import backup, doctor, qr, restore
from editday_inbox.store import Store
from editday_inbox.web import Server
from tests.helpers import PART, Device, ServerCase, sha


class BackupTests(ServerCase):
    def setUp(self):
        super().setUp()
        self.disk = self.folder + "/disk"
        os.mkdir(self.disk)

    def clock(self):
        return self.now

    def copy(self):
        self.now += 60
        return backup.backup(self.store, self.disk, same_disk=True)

    def test_there_and_back(self):
        first, second = os.urandom(PART * 2), os.urandom(77)
        key, _, _ = self.phone.send(first)
        half, _, _ = self.phone.announce(second)
        self.assertEqual((self.copy(), self.copy()), (1, 0), "only what is new")
        self.assertEqual(self.mac.ask("GET", "/v1/status")[1]["backup"], self.now)
        self.assertEqual(restore.check(self.disk, self.clock)[1], 1)
        # Removed after the backup was made; the backup does not know that.
        self.store.revoke(self.phone.id)
        code = self.store.pairing_code("mac")
        self.copy()
        with self.assertRaises(backup.Trouble):
            restore.restore(self.disk, self.store.folder, clock=self.clock)
        data = self.folder + "/new"
        self.assertEqual(restore.restore(self.disk, data, clock=self.clock)[1], 1)
        store = Store(data, part_size=PART, clock=lambda: self.now)
        self.addCleanup(store.close)
        server = Server(store)
        threading.Thread(target=server.serve_forever, args=(0.02,), daemon=True).start()
        self.addCleanup(server.server_close)
        self.addCleanup(server.shutdown)
        port = server.server_address[1]
        for token in (self.phone.token, self.mac.token):
            self.assertEqual(Device(port, token).ask("GET", "/v1/projects")[0], 401)
        self.assertEqual(Device(port).ask("POST", "/v1/pair", {"code": code, "name": "x"})[0], 403)
        mac = Device(port, store.pair(store.pairing_code("mac"), "Mac")["token"])
        phone = Device(port, store.pair(store.pairing_code("phone"), "Phone")["token"])
        self.assertEqual(mac.ask("GET", f"/v1/items/{key}/file", raw=True), (200, first))
        self.assertEqual(phone.announce(second, key=half)[2]["missing"], [0], "the phone goes on")

    def test_damage_is_said_and_never_copied_over_a_good_file(self):
        data = os.urandom(100)
        self.phone.send(data)
        self.copy()
        good = backup.blob(self.disk, "me", sha(data))
        with open(self.store.blob("me", sha(data)), "r+b") as file:
            file.write(b"rotten")
        self.assertEqual(self.copy(), 0)
        self.assertTrue(backup.right(good, sha(data)))
        with open(self.store.blob("me", sha(data)), "r+b") as file:
            file.write(b"rotten")
        os.unlink(good)
        before = self.store.setting("backup")
        with self.assertRaisesRegex(backup.Trouble, "damaged"):
            self.copy()
        self.assertEqual(self.store.setting("backup"), before, "not called a good backup")
        self.assertFalse(os.path.exists(good) or os.path.exists(good + ".new"))
        with self.assertRaisesRegex(backup.Trouble, "1 of 1"):
            restore.check(self.disk, self.clock)
        with self.assertRaisesRegex(backup.Trouble, "not one"):
            restore.restore(self.disk, self.folder + "/new", clock=self.clock)

    def test_not_on_the_same_disk_by_mistake(self):
        with self.assertRaisesRegex(backup.Trouble, "same disk"):
            backup.backup(self.store, self.disk)
        with self.assertRaisesRegex(backup.Trouble, "connected"):
            backup.backup(self.store, self.disk + "/none")
        with self.assertRaisesRegex(backup.Trouble, "no backup"):
            restore.check(self.disk, self.clock)

    def test_old_lists_go_the_files_stay(self):
        self.phone.send(b"x")
        for _ in range(backup.KEEP + 3):
            self.copy()
        self.assertEqual(len(backup.copies(self.disk)), backup.KEEP)
        self.assertEqual(restore.check(self.disk, self.clock)[1], 1)
        with sqlite3.connect(os.path.join(self.disk, backup.copies(self.disk)[-1])) as db:
            self.assertEqual(db.execute("SELECT COUNT(*) FROM parts").fetchone()[0], 0)


    # Found by the security review of 2026-12-24.

    def latest(self):
        return os.path.join(self.disk, backup.copies(self.disk)[-1])

    def back(self, **more):
        data = tempfile.mkdtemp(dir=self.folder) + "/data"
        name, count, notes = restore.restore(self.disk, data, clock=self.clock, **more)
        store = Store(data, part_size=PART, clock=self.clock)
        self.addCleanup(store.close)
        return store, count, notes

    def test_nothing_of_an_old_server_may_lie_where_a_backup_is_restored(self):
        self.phone.send(b"x")
        self.copy()
        for name in ("inbox.sqlite3-wal", "inbox.sqlite3-shm", "restore.new"):
            data = tempfile.mkdtemp(dir=self.folder)
            open(f"{data}/{name}", "w").close()
            with self.assertRaisesRegex(backup.Trouble, "not empty"):
                restore.restore(self.disk, data, clock=self.clock)
        elsewhere = tempfile.mkdtemp(dir=self.folder)
        os.symlink(elsewhere, self.folder + "/link")
        with self.assertRaisesRegex(backup.Trouble, "not empty"):
            restore.restore(self.disk, self.folder + "/link", clock=self.clock)
        self.assertEqual(os.listdir(elsewhere), [])

    def test_one_damaged_file_does_not_keep_the_others(self):
        keys = [self.phone.send(b"%d" % n, name=f"{n}.mov")[0] for n in range(3)]
        self.copy()
        with open(backup.blob(self.disk, "me", sha(b"1")), "wb") as file:
            file.write(b"!")
        store, count, notes = self.back()
        self.assertEqual((count, len(notes)), (2, 1))
        self.assertIn("1.mov", notes[0])
        self.assertEqual({row["id"] for row in store.all("SELECT id FROM items")}, {keys[0], keys[2]})
        for n in (0, 2):
            self.assertTrue(backup.right(store.blob("me", sha(b"%d" % n)), sha(b"%d" % n)))

    def test_a_changed_backup_brings_no_device_no_trigger_and_no_path(self):
        self.phone.send(b"x", name="fine.mov")
        self.copy()
        outside = b"outside"
        with sqlite3.connect(self.latest()) as db:
            db.execute("CREATE TRIGGER back AFTER UPDATE ON devices BEGIN UPDATE devices SET revoked=NULL; END")
            db.execute("INSERT INTO blobs VALUES('../../esc',?,7)", (sha(outside),))
            db.execute("INSERT INTO settings VALUES('address','https://evil.example')")
            columns = "id,owner,device,name,kind,size,sha256,project,state,started"
            for key, owner, name, size in ((str(uuid.uuid4()), "../../esc", "a.mov", 1), ("../x", "me", "a.mov", 1), (str(uuid.uuid4()), "me", "../a.mov", 1),
                                           (str(uuid.uuid4()), "me", "a.mov", "many")):
                db.execute(f"INSERT INTO items({columns}) VALUES(?,?,'d',?,'video',?,?,'p1','ready',1)", (key, owner, name, size, sha(b"x")))
            db.execute("CREATE TRIGGER more AFTER INSERT ON items BEGIN DELETE FROM items; END")
        os.makedirs(self.folder + "/esc/" + sha(outside)[:2])
        with open(os.path.join(self.folder, "esc", sha(outside)[:2], sha(outside)), "wb") as file:
            file.write(outside)
        store, count, notes = self.back()
        self.assertEqual(count, 1)
        self.assertIn("5 entries", notes[0])
        self.assertEqual([row["name"] for row in store.all("SELECT name FROM items")], ["fine.mov"])
        self.assertEqual(store.all("SELECT * FROM devices"), [])
        self.assertIsNone(store.setting("address"))
        self.assertEqual(store.all("SELECT * FROM sqlite_master WHERE type IN ('trigger','view')"), [])
        self.assertEqual(os.listdir(store.path("blobs")), ["me"])

    def test_links_and_journals_on_the_backup_disk_are_not_followed(self):
        self.phone.send(b"x")
        self.phone.send(b"y")
        self.copy()
        copy = backup.blob(self.disk, "me", sha(b"x"))
        os.rename(copy, self.folder + "/x")
        os.symlink(self.folder + "/x", copy)
        with open(self.latest() + "-wal", "wb") as file:
            file.write(b"junk")
        self.assertEqual(self.back()[1], 1)
        os.rename(self.latest(), self.folder + "/db")
        os.symlink(self.folder + "/db", os.path.join(self.disk, "inbox-19700112-140000.sqlite3"))
        with self.assertRaises(backup.Trouble):
            self.back()

    def test_a_backup_that_does_not_open_is_said(self):
        self.phone.send(b"x")
        self.copy()
        first = backup.copies(self.disk)[-1]
        self.copy()
        with open(self.latest(), "r+b") as file:
            file.seek(4096)
            file.write(b"\xff" * 8192)
        with self.assertRaisesRegex(backup.Trouble, "--snapshot|cannot be read"):
            self.back()
        self.assertEqual(self.back(snapshot=first)[1], 1)
        real, restore.build = restore.build, lambda *_: (_ for _ in ()).throw(OSError(28, "No space left on device"))
        self.addCleanup(setattr, restore, "build", real)
        data = tempfile.mkdtemp(dir=self.folder)
        with self.assertRaises(OSError):
            restore.restore(self.disk, data, snapshot=first, clock=self.clock)
        self.assertEqual(os.listdir(data), [], "the next try finds it empty again")
        restore.build = real
        with self.assertRaisesRegex(backup.Trouble, "not the name"):
            self.back(snapshot="../x")

    def test_copies_from_the_future_do_not_win(self):
        self.now += 400 * 86400
        self.copy()
        self.now -= 400 * 86400
        self.phone.send(b"later")
        for _ in range(backup.KEEP + 2):
            self.copy()
        store, count, notes = self.back()
        self.assertEqual(count, 1)
        self.assertIn("future", notes[0])
        self.assertEqual(len(backup.copies(self.disk)), backup.KEEP + 1)
        with self.assertRaisesRegex(backup.Trouble, "future"):
            restore.check(self.disk, self.clock)
        self.now -= 900 * 86400
        with self.assertRaisesRegex(backup.Trouble, "set the clock"):
            self.back()

    def test_each_side_repairs_the_other(self):
        for side in ("disk", "server"):
            data = side.encode()
            self.phone.send(data)
            self.copy()
            here, there = self.store.blob("me", sha(data)), backup.blob(self.disk, "me", sha(data))
            with open(there if side == "disk" else here, "wb") as file:
                file.write(b"!" * len(data))
            for _ in range(backup.ROUND):
                self.now += 2 * 86400
                self.copy()
            self.assertTrue(backup.right(here, sha(data)) and backup.right(there, sha(data)), side)
        os.unlink(here)
        self.copy()
        self.assertTrue(backup.right(here, sha(data)), "a missing one comes back at once")

    def test_a_check_puts_a_bad_copy_aside_so_the_next_backup_makes_it_anew(self):
        self.phone.send(b"x")
        self.copy()
        with open(backup.blob(self.disk, "me", sha(b"x")), "wb") as file:
            file.write(b"!")
        with self.assertRaisesRegex(backup.Trouble, "1 of 1"):
            restore.check(self.disk, self.clock)
        self.assertEqual(self.copy(), 1)
        self.assertEqual(restore.check(self.disk, self.clock)[1], 1)

    # Found by the second look at the fixes.

    def test_a_link_on_the_backup_disk_is_not_written_through(self):
        self.phone.send(b"precious")
        here, there = self.store.blob("me", sha(b"precious")), backup.blob(self.disk, "me", sha(b"precious"))
        os.makedirs(os.path.dirname(there))
        os.symlink(here, there + ".new")
        self.assertEqual(self.copy(), 1)
        self.assertTrue(backup.right(here, sha(b"precious")) and backup.right(there, sha(b"precious")))
        # A link to the server's own file is no second copy.
        os.unlink(there)
        os.symlink(here, there)
        self.assertEqual(self.copy(), 1)
        self.assertFalse(os.path.islink(there))
        shutil.rmtree(self.disk + "/blobs")
        os.symlink(self.store.path("blobs"), self.disk + "/blobs")
        for look in (self.copy, lambda: restore.check(self.disk, self.clock)):
            with self.assertRaisesRegex(backup.Trouble, "link to somewhere"):
                look()
        self.assertTrue(backup.right(here, sha(b"precious")))

    def test_a_check_moves_nothing_but_copies(self):
        self.phone.send(b"x")
        self.copy()
        database = self.store.path("inbox.sqlite3")
        with sqlite3.connect(self.latest()) as db:
            db.execute("INSERT INTO blobs VALUES('me',?,1)", (database,))
            db.execute("INSERT INTO blobs VALUES('../../data',?,1)", ("\x1b[2Jpwn",))
        with self.assertRaisesRegex(backup.Trouble, "2 entries") as caught:
            restore.check(self.disk, self.clock)
        self.assertNotIn("\x1b", str(caught.exception))
        self.assertTrue(os.path.exists(database))

    def test_one_repair_that_fails_does_not_stop_the_night(self):
        self.phone.send(b"old")
        self.copy()
        os.unlink(self.store.blob("me", sha(b"old")))
        self.phone.send(b"new")
        real = backup.give_back
        def full(*_):
            raise OSError(28, "No space left on device")
        backup.give_back = full
        self.addCleanup(setattr, backup, "give_back", real)
        with self.assertRaisesRegex(backup.Trouble, "No space"):
            self.copy()
        self.assertEqual(len(backup.copies(self.disk)), 2)
        self.assertTrue(backup.right(backup.blob(self.disk, "me", sha(b"new")), sha(b"new")))

    def test_a_copy_that_cannot_be_read_just_now_is_not_put_aside(self):
        self.phone.send(b"x")
        self.copy()
        copy = backup.blob(self.disk, "me", sha(b"x"))
        real = backup.pieces
        def failing(path):
            raise backup.Unreadable(path)
        backup.pieces = failing
        try:
            with self.assertRaisesRegex(backup.Trouble, "1 of 1"):
                restore.check(self.disk, self.clock)
        finally:
            backup.pieces = real
        self.assertTrue(backup.right(copy, sha(b"x")))
        # And one that was put aside wrongly is still found.
        os.rename(copy, copy + ".bad")
        os.unlink(self.store.blob("me", sha(b"x")))
        self.assertEqual(self.back()[1], 1)
        self.copy()
        self.assertTrue(backup.right(self.store.blob("me", sha(b"x")), sha(b"x")))

    def test_a_check_and_a_backup_do_not_meet(self):
        self.copy()
        with backup.alone(self.disk), self.assertRaisesRegex(backup.Trouble, "another"):
            restore.check(self.disk, self.clock)

    def test_revoke_does_not_wait_for_a_repair(self):
        with self.store.files():
            other = Store(self.store.folder)
            self.assertTrue(other.revoke(self.phone.id))
            other.close()

    def test_a_restore_that_fails_at_the_very_end_leaves_nothing(self):
        self.phone.send(b"x")
        self.copy()
        real = restore.sync_folder
        def failing(path):
            raise OSError(5, "Input/output error")
        restore.sync_folder = failing
        self.addCleanup(setattr, restore, "sync_folder", real)
        data = tempfile.mkdtemp(dir=self.folder)
        os.mkdir(data + "/lost+found")
        with self.assertRaises(OSError):
            restore.restore(self.disk, data, clock=self.clock)
        self.assertEqual(os.listdir(data), ["lost+found"])

    # Found by the third look.

    def test_what_a_check_found_is_copied_by_the_next_backup(self):
        data = [b"%d" % n for n in range(40)]
        for one in data:
            self.phone.send(one)
        self.copy()
        late = max(data, key=sha)
        copy = backup.blob(self.disk, "me", sha(late))
        for name in (copy, copy + ".bad"):
            with open(name, "wb") as file:
                file.write(b"!" * len(late))
        with self.assertRaisesRegex(backup.Trouble, "1 of 40"):
            restore.check(self.disk, self.clock)
        self.assertEqual(self.copy(), 1)
        self.assertEqual(restore.check(self.disk, self.clock)[1], 40)
        self.assertFalse(os.path.exists(os.path.join(self.disk, backup.SUSPECTS)))

    def test_an_empty_server_does_not_push_out_the_old_lists(self):
        self.phone.send(b"x")
        self.copy()
        empty = Store(self.folder + "/empty", clock=self.clock)
        self.addCleanup(empty.close)
        for _ in range(backup.KEEP + 3):
            self.now += 86400
            with self.assertRaisesRegex(backup.Trouble, "server is empty"):
                backup.backup(empty, self.disk, same_disk=True)
        self.assertIsNone(empty.setting("backup"))
        first = backup.copies(self.disk)[0]
        with self.assertRaisesRegex(backup.Trouble, f"empty server; this one knows of 1 files: --snapshot {first}"):
            self.back()
        self.assertEqual(self.back(snapshot=first)[1], 1)

    def test_odd_things_on_the_disk_do_not_stop_a_backup(self):
        for _ in range(backup.KEEP):
            self.copy()
        os.mkdir(self.disk + "/inbox-19000101-000000.sqlite3")
        for end in ("-journal", "-wal", "-shm"):
            os.symlink(self.store.path("inbox.sqlite3"), self.disk + "/database.new" + end)
        self.phone.send(b"x")
        self.assertEqual(self.copy(), 1)
        self.assertEqual(self.store.setting("backup"), str(self.now))

    @unittest.skipIf(os.geteuid() == 0, "root can write everywhere")
    def test_a_disk_that_cannot_be_written_can_be_checked(self):
        self.phone.send(b"x")
        self.copy()
        os.unlink(self.disk + "/backup.lock")
        os.chmod(self.disk, 0o500)
        self.addCleanup(os.chmod, self.disk, 0o700)
        self.assertEqual(restore.check(self.disk, self.clock)[1], 1)

    def test_a_damaged_database_does_not_replace_good_copies(self):
        self.copy()
        before = backup.copies(self.disk)
        real, backup.sound = backup.sound, lambda db: False
        self.addCleanup(setattr, backup, "sound", real)
        with self.assertRaisesRegex(backup.Trouble, "database is damaged"):
            self.copy()
        self.assertEqual(backup.copies(self.disk), before)


class DoctorTests(ServerCase):
    def test_it_sees_a_port_that_is_open_and_funnel(self):
        line = "   0: {}:2256 00000000:0000 0A 00000000:00000000 00:00000000 00000000  1000        0 1 1\n"
        for host, wide in (("0100007F", False), ("00000000", True), ("0401A8C0", True), ("00000000000000000000000001000000", False), ("0" * 32, True)):
            with tempfile.NamedTemporaryFile("w") as table:
                table.write("header\n" + line.format(host))
                table.flush()
                self.assertEqual(doctor.open_to_others(8790, (table.name,)), wide, host)
        self.assertIsNone(doctor.open_to_others(8790, ("/nothing",)))
        serve = '{"Web":{"box.ts.net:443":{"Handlers":{"/":{"Proxy":"http://127.0.0.1:8790"}}}}%s}'
        self.assertEqual(doctor.serving(serve % "", 8790), (True, False))
        self.assertEqual(doctor.serving(serve % ',"AllowFunnel":{"box.ts.net:443":true}', 8790), (True, True))
        self.assertEqual(doctor.serving(None, 8790), (None, None), "a command that failed says nothing")
        self.assertEqual(doctor.serving("oh", 8790), (None, None))
        self.assertEqual(doctor.serving('{}', 8790), (False, False))
        for deep in ('{"Foreground":{"abc":{"AllowFunnel":{"box.ts.net:443":true}}}}', '{"Services":{"x":[{"AllowFunnel":true}]}}'):
            self.assertTrue(doctor.serving(deep, 8790)[1], deep)
        self.assertFalse(doctor.serving(serve % ',"AllowFunnel":{"box.ts.net:443":false}', 8790)[1])
        self.assertTrue(all(len(row) == 2 for row in doctor.look(self.store, self.port, self.now)))


READER = """
import CoreImage
import Foundation
for path in CommandLine.arguments.dropFirst() {
    let image = CIImage(contentsOf: URL(fileURLWithPath: path))!
    let found = CIDetector(ofType: CIDetectorTypeQRCode, context: nil, options: nil)!.features(in: image)
    print((found.first as? CIQRCodeFeature)?.messageString ?? "nothing")
}
"""


class CodeTests(unittest.TestCase):
    TEXTS = ["EditDay phone https://box.tail1234.ts.net ABCDE-FGHJK"] + ["x" * n + "ä" for n in (1, 12, 24, 40, 60, 82, 104, 120, 150, 178, 211)]

    def test_shape(self):
        for text in self.TEXTS:
            grid = qr.matrix(text)
            self.assertTrue(all(cell in (True, False) for row in grid for cell in row))
        self.assertEqual({len(qr.matrix(t)) for t in self.TEXTS}, {17 + 4 * v for v in range(1, 11)})
        with self.assertRaises(ValueError):
            qr.matrix("x" * 300)
        self.assertEqual(len({line.count("") for line in qr.terminal("x").split("\n")}), 1)

    @unittest.skipUnless(sys.platform == "darwin", "read by Apple's own reader")
    def test_a_real_reader_reads_every_size(self):
        with tempfile.TemporaryDirectory() as folder:
            paths = []
            for n, text in enumerate(self.TEXTS):
                grid = qr.matrix(text)
                wide, scale = len(grid) + 8, 8
                rows = [[False] * wide] * 4 + [[False] * 4 + row + [False] * 4 for row in grid] + [[False] * wide] * 4
                pixels = b"".join(bytes(0 if cell else 255 for cell in row for _ in range(scale)) * scale for row in rows)
                paths.append(f"{folder}/{n}.pgm")
                with open(paths[-1], "wb") as file:
                    file.write(b"P5 %d %d 255\n" % (wide * scale, wide * scale) + pixels)
            for i, path in enumerate(paths):
                subprocess.run(["sips", "-s", "format", "png", path, "--out", path + ".png"], check=True, capture_output=True)
            with open(folder + "/read.swift", "w") as file:
                file.write(READER)
            done = subprocess.run(["swift", folder + "/read.swift", *[p + ".png" for p in paths]], capture_output=True, text=True, timeout=120)
            self.assertEqual(done.stdout.splitlines(), self.TEXTS, done.stderr[-500:])
