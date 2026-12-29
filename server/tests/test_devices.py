import http.client
import os
import socket
import stat
import time
import uuid

from editday_inbox.words import CODE_SECONDS
from editday_inbox.web import local_address
from tests.helpers import PART, Device, ServerCase, sha


class DeviceTests(ServerCase):
    def test_only_this_machine(self):
        self.assertEqual(local_address("127.0.0.1"), "127.0.0.1")
        for host in ("0.0.0.0", "", "::", "192.168.1.5", "100.64.0.1", "localhost.example"):
            with self.assertRaises(ValueError):
                local_address(host)

    def test_a_code_works_once_and_not_for_long(self):
        code = self.store.pairing_code("mac")
        stranger = Device(self.port)
        self.assertEqual(stranger.ask("POST", "/v1/pair", {"code": f" {code[:5].lower()}-{code[5:]}", "name": "Mac"})[0], 200)
        self.assertEqual(stranger.ask("POST", "/v1/pair", {"code": code, "name": "Mac"}), (403, {"error": "wrong-code"}))
        code = self.store.pairing_code("mac")
        self.now += CODE_SECONDS + 1
        self.assertEqual(stranger.ask("POST", "/v1/pair", {"code": code, "name": "Mac"})[0], 403)

    def test_guessing_voids_the_code(self):
        code = self.store.pairing_code("phone")
        stranger = Device(self.port)
        for guess in ("AAAAAAAAAA", "", None, 7, "x"):
            self.assertEqual(stranger.ask("POST", "/v1/pair", {"code": guess, "name": "x"})[0], 403)
        self.assertEqual(stranger.ask("POST", "/v1/pair", {"code": code, "name": "x"})[0], 403)

    def test_nobody_without_a_token_learns_anything(self):
        for device in (Device(self.port), Device(self.port, "x" * 43)):
            for method, path in (("GET", "/v1/projects"), ("GET", "/v1/items"), ("GET", "/nothing"), ("GET", "/v1/pair"), ("DELETE", "/v1/items")):
                self.assertEqual(device.ask(method, path), (401, {"error": "unknown-device"}))
        with open(self.store.path("inbox.sqlite3"), "rb") as file:
            self.assertNotIn(self.phone.token.encode(), file.read())

    def test_each_device_does_only_its_part(self):
        key, status, _ = self.phone.send(b"x" * 10)
        self.assertEqual(status, 200)
        for method, path in (("GET", "/v1/items"), ("GET", f"/v1/items/{key}/file"), ("POST", f"/v1/items/{key}/taken"), ("PUT", "/v1/projects")):
            self.assertEqual(self.phone.ask(method, path)[0], 403, path)
        for method, path in (("PUT", f"/v1/items/{key}"), ("PUT", f"/v1/wanted/{key}"), ("PUT", f"/v1/items/{key}/parts/0")):
            self.assertEqual(self.mac.ask(method, path)[0], 403, path)
        self.assertEqual(self.phone.ask("DELETE", f"/v1/items/{key}")[0], 405)
        other = self.pair("phone")
        self.assertEqual(other.ask("GET", f"/v1/items/{key}")[0], 404)
        self.assertEqual(other.announce(b"y" * 10, key=key)[1], 409)

    def test_a_removed_device_is_out_at_once_also_halfway(self):
        data = os.urandom(PART * 2)
        key, _, _ = self.phone.announce(data)
        self.assertEqual(self.phone.part(key, data, 0)[0], 200)
        body, digest = data[PART:], sha(data[PART:])
        with socket.create_connection(("127.0.0.1", self.port)) as line:
            line.sendall(f"PUT /v1/items/{key}/parts/1 HTTP/1.1\r\nHost: x\r\nAuthorization: Bearer {self.phone.token}\r\n"
                         f"X-Part-SHA256: {digest}\r\nContent-Length: {PART}\r\n\r\n".encode() + body[:500])
            time.sleep(0.3)
            self.assertTrue(self.store.revoke(self.phone.id))
            line.sendall(body[500:])
            self.assertIn(b"401", line.recv(100))
        self.assertEqual(self.phone.ask("GET", "/v1/projects")[0], 401)
        self.assertFalse(self.store.revoke(self.phone.id))

    def test_a_phone_connected_again_goes_on(self):
        data, wanted = os.urandom(PART * 2), str(uuid.uuid4())
        self.phone.ask("PUT", f"/v1/wanted/{wanted}", {"title": "New"})
        key, _, _ = self.phone.announce(data, project=None, wanted=wanted)
        self.phone.part(key, data, 0)
        self.store.revoke(self.phone.id)
        phone = self.pair("phone")
        self.assertEqual(phone.ask("PUT", f"/v1/wanted/{wanted}", {"title": "New"})[0], 200)
        self.assertEqual(phone.announce(data, key=key, project=None, wanted=wanted)[2]["missing"], [1])
        phone.part(key, data, 1)
        self.assertEqual(phone.ask("POST", f"/v1/items/{key}/finish")[1]["state"], "ready")

    def test_what_is_stored_is_for_the_owner_only(self):
        self.phone.send(b"secret")
        for folder, _, files in os.walk(self.store.folder):
            self.assertEqual(stat.S_IMODE(os.stat(self.store.folder).st_mode), 0o700)
            for name in files:
                if name == "inbox.sqlite3" or "blobs" in folder:
                    self.assertEqual(stat.S_IMODE(os.stat(os.path.join(folder, name)).st_mode), 0o600, name)


class BrokenRequestTests(ServerCase):
    def raw(self, text):
        with socket.create_connection(("127.0.0.1", self.port), timeout=10) as line:
            line.sendall(text.replace("TOKEN", self.phone.token).replace("\n", "\r\n").encode())
            got = b""
            while True:
                more = line.recv(4096)
                if not more:
                    return got
                got += more

    def test_requests_that_make_no_sense_end_the_connection(self):
        key, start = uuid.uuid4(), "Host: x\nAuthorization: Bearer TOKEN\n"
        for text, status in ((f"PUT /v1/items/{key} HTTP/1.1\n{start}\n", b"411"),
                             (f"PUT /v1/items/{key} HTTP/1.1\n{start}Transfer-Encoding: chunked\n\n0\n\n", b"400"),
                             (f"PUT /v1/items/{key} HTTP/1.1\n{start}Content-Length: 2\nContent-Length: 3\n\n{{}}", b"400"),
                             (f"PUT /v1/items/{key} HTTP/1.1\n{start}Content-Length: -5\n\n", b"400"),
                             (f"PUT /v1/items/{key} HTTP/1.1\n{start}Content-Length: 99999999999\n\n", b"413"),
                             (f"GET /v1/projects HTTP/1.1\n{start}Origin: https://evil.example\nConnection: close\n\n", b"403"),
                             ("nonsense\n\n", b"400")):
            got = self.raw(text)
            self.assertIn(status, got.split(b"\r\n")[0], text)
            self.assertNotIn(b"<html", got.lower())
        # A refused body is never read as the next request.
        smuggled = "GET /v1/projects HTTP/1.1\nHost: x\nAuthorization: Bearer TOKEN\n\n"
        got = self.raw(f"PUT /v1/items/{key}/parts/0 HTTP/1.1\n{start}Content-Length: {len(smuggled) + 110}\n\n{smuggled}")
        self.assertEqual(got.count(b"HTTP/1.1"), 1)

    def test_dripping_connections_do_not_keep_the_others_out(self):
        self.server.request_seconds = 1
        lines = [socket.create_connection(("127.0.0.1", self.port)) for _ in range(40)]
        for n, line in enumerate(lines):
            line.sendall(b"POST /v1/pair HTTP/1.1\r\nHost: x\r\nContent-Length: 4000\r\n\r\n" if n % 2 else b"GET /v1/pro")
        deadline = time.time() + 8
        status = None
        while status != 200 and time.time() < deadline:
            for line in lines:
                try:
                    line.sendall(b"x")
                except OSError:
                    pass
            try:
                status = self.mac.ask("GET", "/v1/items")[0]
            except OSError:
                time.sleep(0.1)
        self.assertEqual(status, 200)
        for line in lines:
            line.close()

    def test_bodies_that_are_not_what_they_should_be(self):
        key = uuid.uuid4()
        for body in (b"[]", b"{", b"\xff", b"[" * 100000, b"null"):
            self.assertEqual(self.phone.ask("PUT", f"/v1/items/{key}", body)[0], 400)
        self.assertEqual(self.phone.ask("GET", "/v1/projects")[0], 200)

    def test_one_connection_serves_several_requests(self):
        line = http.client.HTTPConnection("127.0.0.1", self.port, timeout=10)
        for _ in range(3):
            line.request("GET", "/v1/projects", headers={"Authorization": f"Bearer {self.phone.token}"})
            answer = line.getresponse()
            self.assertEqual((answer.status, answer.will_close), (200, False))
            answer.read()
        line.close()
