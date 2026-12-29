import hashlib
import http.client
import json
import shutil
import tempfile
import threading
import time
import unittest
import uuid

from editday_inbox.store import Store
from editday_inbox.web import Server

PART = 1000


def sha(data):
    return hashlib.sha256(data).hexdigest()


class Device:
    """Talks to a server on this machine the way the phone and the Mac do."""

    def __init__(self, port, token=None):
        self.port, self.token = port, token

    def ask(self, method, path, body=None, headers=None, raw=False):
        connection = http.client.HTTPConnection("127.0.0.1", self.port, timeout=20)
        try:
            data = body if isinstance(body, bytes) else json.dumps(body).encode() if body is not None else (b"" if method in ("PUT", "POST") else None)
            all_headers = {"Authorization": f"Bearer {self.token}"} if self.token else {}
            all_headers.update(headers or {})
            connection.request(method, path, body=data, headers=all_headers)
            answer = connection.getresponse()
            content = answer.read()
            return answer.status, content if raw else json.loads(content)
        finally:
            connection.close()

    def announce(self, data, key=None, project="p1", **more):
        key = key or str(uuid.uuid4())
        wish = {"name": "IMG_1.MOV", "kind": "video", "size": len(data), "sha256": sha(data), "project": project}
        wish.update(more)
        return key, *self.ask("PUT", f"/v1/items/{key}", {k: v for k, v in wish.items() if v is not None})

    def part(self, key, data, number, part=PART):
        piece = data[number * part:(number + 1) * part]
        return self.ask("PUT", f"/v1/items/{key}/parts/{number}", piece, {"X-Part-SHA256": sha(piece)})

    def send(self, data, **more):
        key, status, answer = self.announce(data, **more)
        assert status == 200, answer
        for number in answer["missing"]:
            assert self.part(key, data, number)[0] == 200
        return key, *self.ask("POST", f"/v1/items/{key}/finish")


class ServerCase(unittest.TestCase):
    def setUp(self):
        self.folder = tempfile.mkdtemp(prefix="inbox-")
        self.addCleanup(shutil.rmtree, self.folder, True)
        self.now = 1_000_000.0
        self.free = 10 ** 13
        self.store = Store(self.folder + "/data", part_size=PART, free=lambda: self.free, clock=lambda: self.now)
        self.server = Server(self.store)
        self.port = self.server.server_address[1]
        thread = threading.Thread(target=self.server.serve_forever, args=(0.02,), daemon=True)
        thread.start()
        self.addCleanup(self.store.close)
        self.addCleanup(self.server.server_close)
        self.addCleanup(self.server.shutdown)
        self.phone, self.mac = self.pair("phone"), self.pair("mac")
        self.assertEqual(self.mac.ask("PUT", "/v1/projects", {"projects": [{"id": "p1", "title": "Coils"}]})[0], 200)

    def pair(self, role):
        status, answer = Device(self.port).ask("POST", "/v1/pair", {"code": self.store.pairing_code(role), "name": "Test " + role})
        self.assertEqual((status, answer["role"]), (200, role))
        device = Device(self.port, answer["token"])
        device.id = answer["device"]
        return device

    def by_hand(self):
        """The server does not finish files itself, as when it stops right after the last part."""
        self.server.settle = lambda key: None

    def until(self, true, seconds=10):
        deadline = time.time() + seconds
        while not true() and time.time() < deadline:
            time.sleep(0.02)
        self.assertTrue(true())
