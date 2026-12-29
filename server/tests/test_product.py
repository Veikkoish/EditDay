"""What was added so that it can be relied on: finishing by itself, order, owners, old folders, devices, overload."""
import os
import socket
import sqlite3
import uuid
from concurrent.futures import ThreadPoolExecutor

from editday_inbox import web
from editday_inbox.store import Store
from tests.helpers import PART, ServerCase, sha

# The tables as the first version made them.
OLD = """
CREATE TABLE devices(id TEXT PRIMARY KEY, name TEXT NOT NULL, role TEXT NOT NULL, token TEXT NOT NULL UNIQUE, added REAL NOT NULL, seen REAL, revoked REAL);
CREATE TABLE codes(code TEXT PRIMARY KEY, role TEXT NOT NULL, until REAL NOT NULL);
CREATE TABLE settings(name TEXT PRIMARY KEY, value TEXT NOT NULL);
CREATE TABLE projects(id TEXT PRIMARY KEY, title TEXT NOT NULL, place INTEGER NOT NULL);
CREATE TABLE wanted(id TEXT PRIMARY KEY, title TEXT NOT NULL, device TEXT NOT NULL, project TEXT, asked REAL NOT NULL);
CREATE TABLE blobs(sha256 TEXT PRIMARY KEY, size INTEGER NOT NULL);
CREATE TABLE items(id TEXT PRIMARY KEY, device TEXT NOT NULL, name TEXT NOT NULL, kind TEXT NOT NULL, size INTEGER NOT NULL,
  sha256 TEXT NOT NULL, project TEXT, wanted TEXT, state TEXT NOT NULL, started REAL NOT NULL, ready REAL, taken REAL);
CREATE TABLE parts(item TEXT NOT NULL, number INTEGER NOT NULL, PRIMARY KEY(item, number));
"""


class FinishingTests(ServerCase):
    def items(self):
        return self.mac.ask("GET", "/v1/items")[1]

    def test_the_last_part_is_enough(self):
        data = os.urandom(PART * 3)
        key, _, _ = self.phone.announce(data)
        for number in range(3):
            self.phone.part(key, data, number)
        self.until(lambda: self.items()["items"])
        self.assertEqual(self.phone.ask("GET", f"/v1/items/{key}")[1]["state"], "ready")
        self.assertEqual(os.listdir(self.store.path("partial")), [])

    def test_a_file_whose_last_part_came_before_the_stop_is_finished_at_the_start(self):
        self.by_hand()
        data = os.urandom(PART + 1)
        key, _, _ = self.phone.announce(data)
        for number in (0, 1):
            self.phone.part(key, data, number)
        half = self.store.path("partial", f"{key}.0.00.new")
        with open(half, "wb") as file:
            file.write(b"half")
        self.assertEqual(self.items()["items"], [])
        self.store.sweep()
        self.store.tidy()
        self.assertEqual(self.items()["items"][0]["id"], key)
        self.assertFalse(os.path.exists(half))

    def test_wrong_bytes_are_told_to_the_phone_when_it_asks(self):
        data = os.urandom(PART)
        key, _, _ = self.phone.announce(data, sha256=sha(b"another file"))
        self.phone.part(key, data, 0)
        self.store.settle(key)
        self.assertEqual(self.phone.ask("GET", f"/v1/items/{key}")[1]["missing"], [])
        self.assertEqual(self.phone.ask("POST", f"/v1/items/{key}/finish"), (409, {"error": "wrong-hash"}))
        self.assertEqual(self.phone.ask("GET", f"/v1/items/{key}")[1]["missing"], [0])

    def test_a_bad_part_does_not_spoil_a_good_one(self):
        data = os.urandom(PART * 2)
        key, _, _ = self.phone.announce(data)
        self.phone.part(key, data, 0)
        self.assertEqual(self.phone.ask("PUT", f"/v1/items/{key}/parts/0", b"z" * PART, {"X-Part-SHA256": sha(data[:PART])})[0], 400)
        self.phone.part(key, data, 1)
        self.until(lambda: self.items()["items"])

    def test_the_order_of_the_phone_and_what_is_still_coming(self):
        late, early = os.urandom(PART * 3), os.urandom(10)
        second, _, _ = self.phone.send(early, place=2)
        first, _, _ = self.phone.announce(late, place=1)
        self.assertEqual(self.items()["coming"], [{"project": "p1", "wanted": None, "files": 1, "size": PART * 3}])
        for number in range(3):
            self.phone.part(first, late, number)
        self.phone.ask("POST", f"/v1/items/{first}/finish")
        self.assertEqual([i["id"] for i in self.items()["items"]], [first, second])
        self.assertEqual(self.items()["coming"], [])
        for place in (-1, "1", 1.5, True, 2 ** 60):
            self.assertEqual(self.phone.announce(b"x", place=place)[1], 400, place)

    def test_what_the_phone_takes_back_gives_its_room_again(self):
        self.free = 2 * 1024 ** 3 + PART * 3
        data = os.urandom(PART * 2)
        key, _, _ = self.phone.announce(data)
        self.phone.part(key, data, 0)
        self.free -= PART
        self.assertEqual(self.phone.announce(b"b" * PART * 2)[1], 507)
        self.free += PART
        other = self.pair("phone")
        self.assertEqual(other.ask("POST", f"/v1/items/{key}/stop"), (200, {}))
        self.assertEqual(self.phone.ask("GET", f"/v1/items/{key}")[0], 200, "another phone cannot stop it")
        self.assertEqual(self.phone.ask("POST", f"/v1/items/{key}/stop"), (200, {}))
        self.assertEqual(os.listdir(self.store.path("partial")), [])
        self.assertEqual(self.phone.announce(b"b" * PART * 2)[1], 200)
        self.assertEqual(self.phone.part(key, data, 1)[0], 404)
        done, _, _ = self.phone.send(b"ready")
        self.assertEqual(self.phone.ask("POST", f"/v1/items/{done}/stop"), (200, {}))
        self.assertEqual([i["id"] for i in self.items()["items"]], [done], "what is ready stays")

    def test_the_phone_hears_that_the_mac_has_it(self):
        key, _, _ = self.phone.send(b"abc")
        self.assertEqual(self.phone.ask("GET", "/v1/sent")[1], {"taken": []})
        self.mac.ask("POST", f"/v1/items/{key}/taken")
        self.assertEqual(self.phone.ask("GET", "/v1/sent")[1], {"taken": [key]})
        self.assertEqual(self.pair("phone").ask("GET", "/v1/sent")[1], {"taken": []})

    def test_many_parts_at_once_as_through_a_proxy(self):
        data = os.urandom(PART * 120)
        key, _, _ = self.phone.announce(data)
        with ThreadPoolExecutor(100) as pool:
            self.assertEqual({s for s, _ in pool.map(lambda n: self.phone.part(key, data, n), range(120))}, {200})
        self.until(lambda: self.items()["items"])


class DeviceListTests(ServerCase):
    def test_the_mac_lists_and_removes_devices(self):
        rows = self.mac.ask("GET", "/v1/devices")[1]["devices"]
        self.assertEqual([(r["role"], r["you"]) for r in rows], [("phone", False), ("mac", True)])
        self.assertNotIn("token", rows[0])
        for method, path in (("GET", "/v1/devices"), ("POST", f"/v1/devices/{self.mac.id}/revoke")):
            self.assertEqual(self.phone.ask(method, path)[0], 403)
        self.assertEqual(self.mac.ask("POST", f"/v1/devices/{self.phone.id}/revoke"), (200, {}))
        self.assertEqual(self.phone.ask("GET", "/v1/projects")[0], 401)
        self.assertEqual(self.mac.ask("POST", f"/v1/devices/{self.phone.id}/revoke")[0], 404)

    def test_a_device_signs_itself_out(self):
        self.assertEqual(self.phone.ask("POST", "/v1/leave"), (200, {}))
        self.assertEqual(self.phone.ask("GET", "/v1/projects")[0], 401)
        self.assertEqual(self.mac.ask("GET", "/v1/status"), (200, {"free": self.free - 2 * 1024 ** 3, "backup": None}))

    def test_too_many_at_once_are_told_so(self):
        for _ in range(web.MAX_CONNECTIONS):
            self.assertTrue(self.server.slots.acquire(timeout=5))
        with socket.create_connection(("127.0.0.1", self.port), timeout=5) as line:
            self.assertIn(b"503", line.recv(200))
        self.server.slots.release(web.MAX_CONNECTIONS)


class OwnerTests(ServerCase):
    """There is one owner for now, but nothing may reach across once there are more."""

    def test_two_owners_never_meet(self):
        mine = os.urandom(PART * 2)
        key, _, _ = self.phone.send(mine)
        half, _, _ = self.phone.announce(os.urandom(PART * 2))
        wanted = str(uuid.uuid4())
        self.phone.ask("PUT", f"/v1/wanted/{wanted}", {"title": "Mine"})
        phone, mac = self.pair("phone"), self.pair("mac")
        with self.store.change() as db:
            db.execute("UPDATE devices SET owner='you' WHERE id IN (?,?)", (phone.id, mac.id))
        self.assertEqual(mac.ask("GET", "/v1/projects")[1], {"projects": [], "wanted": []})
        self.assertEqual(mac.ask("GET", "/v1/items")[1], {"items": [], "coming": []})
        self.assertEqual([d["id"] for d in mac.ask("GET", "/v1/devices")[1]["devices"]], [phone.id, mac.id])
        for method, path, body in (("GET", f"/v1/items/{key}/file", None), ("POST", f"/v1/items/{key}/taken", {}),
                                   ("POST", f"/v1/wanted/{wanted}/made", {"project": "x"}), ("POST", f"/v1/devices/{self.phone.id}/revoke", {})):
            self.assertEqual(mac.ask(method, path, body)[0], 404, path)
        self.assertEqual(phone.announce(mine, key=key, project="p1")[1], 409)
        self.assertEqual(phone.announce(mine)[1], 404, "not my project")
        self.assertEqual(phone.ask("PUT", f"/v1/wanted/{wanted}", {"title": "Mine"})[0], 409)
        self.assertEqual(phone.announce(mine, project=None, wanted=wanted)[1], 404)
        phone.ask("POST", f"/v1/items/{half}/stop")
        self.assertEqual(self.phone.ask("GET", f"/v1/items/{half}")[0], 200)
        self.assertEqual(mac.ask("PUT", "/v1/projects", {"projects": [{"id": "p1", "title": "Yours"}]})[0], 200)
        self.assertEqual(self.phone.ask("GET", "/v1/projects")[1]["projects"], [{"id": "p1", "title": "Coils"}])
        # Knowing a hash must not say that somebody else has the file.
        theirs, _, answer = phone.announce(mine)
        self.assertEqual(answer["state"], "receiving")
        for number in answer["missing"]:
            phone.part(theirs, mine, number)
        self.assertEqual(phone.ask("POST", f"/v1/items/{theirs}/finish")[1]["state"], "ready")
        self.store.remove(theirs)
        self.assertEqual(self.mac.ask("GET", f"/v1/items/{key}/file", raw=True), (200, mine))


class OldFolderTests(ServerCase):
    def test_a_folder_of_the_first_version_goes_on(self):
        folder, data = self.folder + "/old", b"first version"
        os.makedirs(f"{folder}/blobs/{sha(data)[:2]}")
        with open(f"{folder}/blobs/{sha(data)[:2]}/{sha(data)}", "wb") as file:
            file.write(data)
        db = sqlite3.connect(folder + "/inbox.sqlite3")
        db.executescript(OLD)
        db.execute("INSERT INTO devices VALUES('d1','Mac','mac',?,1,NULL,NULL)", (sha(b"t" * 43),))
        db.execute("INSERT INTO blobs VALUES(?,?)", (sha(data), len(data)))
        key = str(uuid.uuid4())
        db.execute("INSERT INTO items VALUES(?,'d0','a.mov','video',?,?,'p1',NULL,'ready',1,2,NULL)", (key, len(data), sha(data)))
        db.execute("INSERT INTO settings VALUES('wrong','2')")
        db.commit()
        db.close()
        for _ in range(2):
            store = Store(folder)
            mac = store.device("t" * 43)
            [item] = store.waiting(mac)["items"]
            self.assertEqual((item["id"], item["place"], store.item(mac, key)["owner"], store.setting("wrong")), (key, 0, "me", "2"))
            with open(store.blob("me", sha(data)), "rb") as file:
                self.assertEqual(file.read(), data)
            store.close()
        db = sqlite3.connect(folder + "/inbox.sqlite3")
        db.execute("PRAGMA user_version=99")
        db.close()
        with self.assertRaises(SystemExit):
            Store(folder)
