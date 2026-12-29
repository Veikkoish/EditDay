import hashlib
import json
import os
import re
import signal
import stat
import subprocess
import sys
import uuid

from editday_inbox.store import Store
from tests.helpers import Device, ServerCase, sha


HERE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


class ProgramTests(ServerCase):
    """The real program."""

    def command(self, *words, text=None):
        return subprocess.run([sys.executable, "-B", "-m", "editday_inbox", "--data", self.folder + "/other", *words], cwd=HERE, input=text,
                              capture_output=True, text=True, timeout=30)

    def start(self, folder):
        server = subprocess.Popen([sys.executable, "-m", "editday_inbox", "--data", folder, "serve", "--port", "0"],
                                  cwd=HERE,
                                  stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        self.addCleanup(lambda: (server.poll() is None and server.kill(), server.wait(), server.stdout.close(), server.stderr.close()))
        return server, int(re.search(r":(\d+)", server.stdout.readline()).group(1))

    def test_it_can_end_with_whoever_started_it(self):
        server = subprocess.Popen([sys.executable, "-B", "-m", "editday_inbox", "--data", self.folder + "/other", "serve", "--port", "0", "--until-input-ends"],
                                  cwd=HERE, stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
        self.addCleanup(lambda: (server.poll() is None and server.kill(), server.wait(), server.stdout.close()))
        self.assertIn("listening", server.stdout.readline())
        server.stdin.close()
        self.assertEqual(server.wait(timeout=10), 0)

    def test_going_on_after_it_was_killed(self):
        folder = self.folder + "/other"
        store = Store(folder)
        store.set_projects(store.device(store.pair(store.pairing_code("mac"), "Mac")["token"]), [{"id": "p1", "title": "Secret title"}])
        code = store.pairing_code("phone")
        store.close()
        server, port = self.start(folder)
        with self.assertRaises(subprocess.CalledProcessError):
            subprocess.run([sys.executable, "-m", "editday_inbox", "--data", folder, "serve", "--port", "0"], check=True, capture_output=True,
                           cwd=HERE)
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
        with open(os.path.join(folder, "blobs", "me", sha(data)[:2], sha(data)), "rb") as file:
            self.assertEqual(hashlib.sha256(file.read()).hexdigest(), sha(data))
        server.send_signal(signal.SIGTERM)
        self.assertEqual(server.wait(10), 0)

    def test_the_commands_of_the_owner(self):
        self.assertIn("not known", self.command("pair", "phone").stdout)
        for bad in ("http://box.example", "box.example", "https://me@box.example", "https://box.example/path", "https://box.example?x"):
            self.assertEqual(self.command("address", bad).returncode, 1, bad)
        self.assertEqual(self.command("address", "https://box.example/").stdout, "https://box.example\n")
        said = self.command("pair", "mac").stdout
        self.assertRegex(said, r"^[A-Z2-9]{5}-[A-Z2-9]{5}   for one mac")
        self.assertIn(f"EditDay mac https://box.example {said[:11]}", said)
        self.assertIn("\u2588", self.command("pair", "phone").stdout)
        self.assertEqual(self.command("backup", "relative").returncode, 1)
        self.assertEqual(self.command("backup", self.folder + "/none").returncode, 1)
        self.assertIn("PROBLEM no backup", self.command("doctor", "--port", "1").stdout)
        self.assertEqual(stat.S_IMODE(os.stat(self.folder + "/other/inbox.sqlite3").st_mode), 0o600)

    def test_cleaning_asks_first_and_takes_only_what_the_mac_had_long(self):
        store = Store(self.folder + "/other")
        store.set_projects(store.device(store.pair(store.pairing_code("mac"), "Mac")["token"]), [{"id": "p1", "title": "a"}])
        phone = store.device(store.pair(store.pairing_code("phone"), "x")["token"])
        keys = [str(uuid.uuid4()) for _ in range(3)]
        for n, key in enumerate(keys):
            store.start(phone, key, {"name": "a.mov", "kind": "video", "size": 1, "sha256": sha(b"%d" % n), "project": "p1"})
            store.put_part(phone, key, 0, [b"%d" % n], sha(b"%d" % n))
            store.finish(phone, key)
        store.db.execute("UPDATE items SET taken=1 WHERE id=?", (keys[0],))
        store.db.execute("UPDATE items SET taken=? WHERE id=?", (store.clock(), keys[1]))
        store.close()
        self.assertNotIn("deleted", self.command("clean", text="n\n").stdout)
        self.assertEqual(self.command("items").stdout.count("a.mov"), 3)
        self.assertIn("deleted", self.command("clean", text="y\n").stdout)
        self.assertEqual([line.split()[0] for line in self.command("items").stdout.splitlines()], keys[1:])


class SharedMessages(ServerCase):
    """The same examples are read by the Swift tests."""

    def test_examples(self):
        path = os.path.join(os.path.dirname(os.path.abspath(__file__)), "messages.json")
        with open(path, encoding="utf-8") as file:
            examples = json.load(file)
        self.assertEqual(self.phone.ask("GET", "/v1/projects")[1].keys(), examples["projects"].keys())
        key, status, progress = self.phone.announce(b"x", **{k: v for k, v in examples["announce"].items() if k not in ("size", "sha256", "project")})
        self.assertEqual((status, progress.keys()), (200, examples["progress"].keys()))
        self.assertEqual(set(examples["announce"]), {"name", "kind", "size", "sha256", "project", "place"})
        self.phone.part(key, b"x", 0)
        self.phone.ask("POST", f"/v1/items/{key}/finish")
        self.assertEqual(self.waiting_item().keys(), examples["items"]["items"][0].keys())
        self.phone.announce(b"xy")
        answer = self.mac.ask("GET", "/v1/items")[1]
        self.assertEqual((answer.keys(), answer["coming"][0].keys()), (examples["items"].keys(), examples["items"]["coming"][0].keys()))
        self.assertEqual(self.mac.ask("GET", "/v1/devices")[1]["devices"][0].keys(), examples["devices"]["devices"][0].keys())
        self.assertEqual(self.mac.ask("GET", "/v1/status")[1].keys(), examples["status"].keys())
        self.assertEqual(self.phone.ask("GET", "/v1/sent")[1].keys(), examples["sent"].keys())

    def waiting_item(self):
        return self.mac.ask("GET", "/v1/items")[1]["items"][0]
