import hashlib
import json
import os
import random
import re
import signal
import subprocess
import sys
import threading
import uuid
from concurrent.futures import ThreadPoolExecutor

from editday_inbox.store import KEEP_FREE, Store
from tests.helpers import PART, Device, ServerCase, sha


class MediaTests(ServerCase):
    def waiting(self):
        return self.mac.ask("GET", "/v1/items")[1]["items"]

    def test_from_the_phone_to_the_mac(self):
        data = os.urandom(PART * 5 + 123)
        key, _, answer = self.phone.announce(data, name="Käsi 🎬.MOV")
        self.assertEqual((answer["state"], answer["missing"], answer["partSize"]), ("receiving", [0, 1, 2, 3, 4, 5], PART))
        numbers = answer["missing"]
        random.shuffle(numbers)
        with ThreadPoolExecutor(4) as pool:  # any order, several at once, some twice
            self.assertEqual({s for s, _ in pool.map(lambda n: self.phone.part(key, data, n), numbers + numbers[:3])}, {200})
        self.assertEqual(self.waiting(), [])
        self.assertEqual(self.phone.ask("POST", f"/v1/items/{key}/finish")[1]["state"], "ready")
        self.assertEqual(self.phone.ask("POST", f"/v1/items/{key}/finish")[1]["state"], "ready")
        [item] = self.waiting()
        self.assertEqual((item["name"], item["project"], item["sha256"]), ("Käsi 🎬.MOV", "p1", sha(data)))
        self.assertEqual(self.mac.ask("GET", f"/v1/items/{key}/file", raw=True), (200, data))
        self.assertEqual(self.mac.ask("GET", f"/v1/items/{key}/file", headers={"Range": "bytes=2500-"}, raw=True), (206, data[2500:]))
        for bad in (f"bytes={len(data)}-", "bytes=-5", "bytes=1-2", "x"):
            self.assertEqual(self.mac.ask("GET", f"/v1/items/{key}/file", headers={"Range": bad})[0], 416)
        self.assertEqual(self.mac.ask("POST", f"/v1/items/{key}/taken")[0], 200)
        self.assertEqual(self.waiting(), [])
        self.assertEqual(self.mac.ask("GET", f"/v1/items/{key}/file", raw=True), (200, data), "taken, but kept")
        self.assertEqual(os.listdir(self.store.path("partial")), [])

    def test_wrong_bytes_are_never_called_received(self):
        data = os.urandom(PART * 2)
        key, _, _ = self.phone.announce(data)
        piece = data[:PART]
        path = f"/v1/items/{key}/parts/0"
        self.assertEqual(self.phone.ask("PUT", path, piece, {"X-Part-SHA256": sha(b"other")})[0], 400)
        self.assertEqual(self.phone.ask("PUT", path, piece)[0], 400)
        self.assertEqual(self.phone.ask("PUT", path, piece[:-1], {"X-Part-SHA256": sha(piece[:-1])})[0], 400)
        self.assertEqual(self.phone.ask("PUT", f"/v1/items/{key}/parts/2", piece, {"X-Part-SHA256": sha(piece)})[0], 400)
        self.assertEqual(self.phone.ask("POST", f"/v1/items/{key}/finish"), (409, {"error": "parts-missing"}))
        # Every part arrives as it was sent, but together they are another file.
        for number in (0, 1):
            self.phone.part(key, b"z" * PART * 2, number)
        self.assertEqual(self.phone.ask("POST", f"/v1/items/{key}/finish"), (409, {"error": "wrong-hash"}))
        self.assertEqual(self.waiting(), [])
        self.assertEqual(self.phone.ask("GET", f"/v1/items/{key}")[1]["missing"], [0, 1])
        for number in (0, 1):
            self.phone.part(key, data, number)
        self.assertEqual(self.phone.ask("POST", f"/v1/items/{key}/finish")[0], 200)

    def test_one_file_in_two_projects(self):
        self.mac.ask("PUT", "/v1/projects", {"projects": [{"id": "p1", "title": "a"}, {"id": "p2", "title": "b"}]})
        data = os.urandom(PART + 1)
        first, _, _ = self.phone.send(data)
        second, _, answer = self.phone.announce(data, project="p2")
        self.assertEqual(answer["state"], "ready", "nothing to send again")
        self.assertEqual({i["project"] for i in self.waiting()}, {"p1", "p2"})
        self.assertTrue(self.store.remove(first))
        self.assertEqual(self.mac.ask("GET", f"/v1/items/{second}/file", raw=True), (200, data))
        self.assertTrue(self.store.remove(second))
        self.assertFalse(os.path.exists(self.store.blob(sha(data))))
        self.assertFalse(self.store.remove(second))
        self.assertEqual(self.phone.announce(data)[2]["state"], "receiving")

    def test_a_new_project_is_asked_for_once(self):
        key = str(uuid.uuid4())
        for _ in range(2):
            self.assertEqual(self.phone.ask("PUT", f"/v1/wanted/{key}", {"title": "Mug warmer"})[0], 200)
        self.assertEqual(self.phone.ask("PUT", f"/v1/wanted/{key}", {"title": "Other"})[0], 409)
        self.assertEqual(self.phone.ask("GET", "/v1/projects")[1]["wanted"], [{"id": key, "title": "Mug warmer"}])
        self.phone.send(b"abc", project=None, wanted=key)
        [item] = self.waiting()
        self.assertEqual((item["project"], item["wanted"], item["wantedTitle"]), (None, key, "Mug warmer"))
        self.assertEqual(self.mac.ask("POST", f"/v1/wanted/{key}/made", {"project": "mug-warmer"})[0], 200)
        self.assertEqual(self.waiting()[0]["project"], "mug-warmer")
        self.assertEqual(self.phone.ask("GET", "/v1/projects")[1]["wanted"], [])

    def test_a_project_that_went_away_keeps_its_media(self):
        self.phone.send(b"abc")
        self.mac.ask("PUT", "/v1/projects", {"projects": []})
        self.assertEqual(self.waiting()[0]["project"], "p1")
        self.assertEqual(self.phone.announce(b"def")[1:], (404, {"error": "unknown-project"}))

    def test_names_and_sizes_that_are_refused(self):
        for name in ("../../etc/passwd", "a/b", "a\\b", "..", ".hidden", "", " ", "a\nb", "a\0", "x" * 256, 7, None, "\ud800"):
            self.assertEqual(self.phone.announce(b"x", name=name)[1], 400, repr(name))
        for more in ({"size": 0}, {"size": -1}, {"size": 10 ** 15}, {"size": True}, {"size": "5"}, {"kind": "script"}, {"sha256": "x"},
                     {"sha256": "A" * 64}, {"project": None}, {"wanted": str(uuid.uuid4())}):
            self.assertEqual(self.phone.announce(b"x", **more)[1], 400, more)
        for key in ("../../../../../../../../../../../etc/pas", "x"):
            self.assertIn(self.phone.announce(b"x", key=key)[1], (400, 404))
        self.assertEqual(self.phone.announce(b"x", key="-" * 36)[1], 400)

    def test_a_full_disk_is_said_before_anything_is_sent(self):
        self.free = KEEP_FREE + PART * 3
        key, status, _ = self.phone.announce(b"a" * PART * 2)
        self.assertEqual(status, 200)
        # The first one still needs its room.
        self.assertEqual(self.phone.announce(b"b" * PART * 2)[1:], (507, {"error": "disk-full"}))
        self.free -= PART
        self.phone.part(key, b"a" * PART * 2, 0)
        self.assertEqual(self.phone.announce(b"c" * PART)[1], 200)

    def test_power_cut_between_the_file_and_the_database(self):
        data = os.urandom(PART * 2)
        key, _, _ = self.phone.announce(data)
        for number in (0, 1):
            self.phone.part(key, data, number)

        def cut():
            raise RuntimeError("power cut")
        self.store.placed = cut
        self.assertEqual(self.phone.ask("POST", f"/v1/items/{key}/finish")[0], 500)
        self.assertEqual(self.waiting(), [])
        del self.store.placed
        self.assertEqual(self.phone.ask("POST", f"/v1/items/{key}/finish")[1]["state"], "ready")
        self.assertEqual(self.mac.ask("GET", f"/v1/items/{key}/file", raw=True), (200, data))

    def test_finishing_and_announcing_at_once_does_not_get_stuck(self):
        data = os.urandom(PART)
        done = []

        def work():
            for _ in range(15):
                key, _, _ = self.phone.announce(data)
                threading.Thread(target=self.phone.announce, args=(data, key), daemon=True).start()
                self.phone.part(key, data, 0)
                done.append(self.phone.ask("POST", f"/v1/items/{key}/finish")[0])
        threads = [threading.Thread(target=work, daemon=True) for _ in range(4)]
        for thread in threads:
            thread.start()
        for thread in threads:
            thread.join(30)
        self.assertEqual(done, [200] * 60)


class KilledServerTests(ServerCase):
    """The real program, killed in the middle."""

    def start(self, folder):
        server = subprocess.Popen([sys.executable, "-m", "editday_inbox", "--data", folder, "serve", "--port", "0"],
                                  cwd=os.path.dirname(os.path.dirname(os.path.abspath(__file__))),
                                  stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        self.addCleanup(lambda: (server.poll() is None and server.kill(), server.wait(), server.stdout.close(), server.stderr.close()))
        return server, int(re.search(r":(\d+)", server.stdout.readline()).group(1))

    def test_going_on_after_it_was_killed(self):
        folder = self.folder + "/other"
        store = Store(folder)
        code = store.pairing_code("phone")
        store.set_projects([{"id": "p1", "title": "Secret title"}])
        store.close()
        server, port = self.start(folder)
        with self.assertRaises(subprocess.CalledProcessError):
            subprocess.run([sys.executable, "-m", "editday_inbox", "--data", folder, "serve", "--port", "0"], check=True, capture_output=True,
                           cwd=os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
        phone = Device(port, Device(port).ask("POST", "/v1/pair", {"code": code, "name": "Phone"})[1]["token"])
        part = 8 * 1024 * 1024
        data = os.urandom(part + 5)
        key, _, answer = phone.announce(data, name="private.mov")
        self.assertEqual(answer["missing"], [0, 1])
        self.assertEqual(phone.part(key, data, 0, part)[0], 200)
        server.send_signal(signal.SIGKILL)
        server.wait()
        log = server.stderr.read()
        for secret in ("private.mov", "Secret title", phone.token, code):
            self.assertNotIn(secret, log)
        self.assertIn("part 200", log)
        server, phone.port = self.start(folder)
        self.assertEqual(phone.announce(data, key=key, name="private.mov")[2]["missing"], [1])
        self.assertEqual(phone.part(key, data, 1, part)[0], 200)
        self.assertEqual(phone.ask("POST", f"/v1/items/{key}/finish")[1]["state"], "ready")
        with open(os.path.join(folder, "blobs", sha(data)[:2], sha(data)), "rb") as file:
            self.assertEqual(hashlib.sha256(file.read()).hexdigest(), sha(data))
        server.send_signal(signal.SIGTERM)
        self.assertEqual(server.wait(10), 0)


class SharedMessages(ServerCase):
    """The same examples are read by the Swift tests."""

    def test_examples(self):
        path = os.path.join(os.path.dirname(os.path.abspath(__file__)), "messages.json")
        with open(path, encoding="utf-8") as file:
            examples = json.load(file)
        self.assertEqual(self.phone.ask("GET", "/v1/projects")[1].keys(), examples["projects"].keys())
        key, status, progress = self.phone.announce(b"x", **{k: v for k, v in examples["announce"].items() if k not in ("size", "sha256", "project")})
        self.assertEqual((status, progress.keys()), (200, examples["progress"].keys()))
        self.assertEqual(set(examples["announce"]), {"name", "kind", "size", "sha256", "project"})
        self.phone.part(key, b"x", 0)
        self.phone.ask("POST", f"/v1/items/{key}/finish")
        self.assertEqual(self.waiting_item().keys(), examples["items"]["items"][0].keys())

    def waiting_item(self):
        return self.mac.ask("GET", "/v1/items")[1]["items"][0]
