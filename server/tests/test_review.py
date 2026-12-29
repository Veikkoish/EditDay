"""What the security review of 2026-12-24 found in the server itself; backup and restore are in test_backup.py."""
import hashlib
import http.client
import json
import os
import socket
import threading
import time
import unittest
import uuid

from editday_inbox.words import KEEP_FREE, Refused
from tests.helpers import PART, Device, ServerCase, sha


class ReviewTests(ServerCase):
    def held(self, device, method, path, body, meanwhile):
        """A request whose last byte comes only after `meanwhile`."""
        connection = http.client.HTTPConnection("127.0.0.1", self.port, timeout=10)
        self.addCleanup(connection.close)
        connection.putrequest(method, path)
        connection.putheader("Authorization", f"Bearer {device.token}")
        connection.putheader("Content-Length", str(len(body)))
        connection.endheaders(body[:-1])
        time.sleep(0.1)
        meanwhile()
        connection.send(body[-1:])
        return connection.getresponse().status

    def test_a_request_begun_before_the_revoke_does_nothing_after_it(self):
        key, _, _ = self.phone.announce(b"half")
        done, _, _ = self.phone.send(b"whole")
        wanted = str(uuid.uuid4())
        self.phone.ask("PUT", f"/v1/wanted/{wanted}", {"title": "Mug"})
        for role, method, path, body in (("mac", "POST", f"/v1/devices/{self.phone.id}/revoke", {}), ("mac", "PUT", "/v1/projects", {"projects": []}),
                                         ("mac", "POST", f"/v1/items/{done}/taken", {}), ("mac", "POST", f"/v1/wanted/{wanted}/made", {"project": "p1"}),
                                         ("phone", "PUT", f"/v1/wanted/{uuid.uuid4()}", {"title": "New"})):
            thief = self.pair(role)
            self.assertEqual(self.held(thief, method, path, json.dumps(body).encode(), lambda: self.store.revoke(thief.id)), 401, path)
        self.assertEqual(self.phone.ask("GET", "/v1/projects")[1]["projects"], [{"id": "p1", "title": "Coils"}])
        self.assertEqual([row["id"] for row in self.store.all("SELECT id FROM wanted WHERE project IS NULL")], [wanted])
        self.assertEqual(self.mac.ask("GET", "/v1/items")[1]["items"][0]["id"], done)
        self.assertEqual(self.held(self.phone, "POST", f"/v1/items/{key}/stop", b"{}", lambda: self.store.revoke(self.phone.id)), 401)
        self.assertIsNotNone(self.store.one("SELECT 1 FROM items WHERE id=?", key))

    def test_every_change_asks_again_inside_itself(self):
        row = self.store.device(self.mac.token)
        self.store.revoke(self.mac.id)
        for change in (lambda: self.store.set_projects(row, []), lambda: self.store.revoke(self.phone.id, row),
                       lambda: self.store.want_project(row, str(uuid.uuid4()), "x"), lambda: self.store.project_made(row, str(uuid.uuid4()), "x")):
            with self.assertRaises(Refused) as caught:
                change()
            self.assertEqual(caught.exception.status, 401)

    def test_a_stored_file_that_went_bad_is_sent_again(self):
        data = os.urandom(PART + 1)
        self.phone.send(data)
        path = self.store.blob("me", sha(data))
        with open(path, "r+b") as file:
            file.write(b"rotten")
        key, _, _ = self.phone.announce(data)
        self.until(lambda: self.phone.ask("GET", f"/v1/items/{key}")[1]["missing"] == [0, 1])
        for number in (0, 1):
            self.phone.part(key, data, number)
        self.assertEqual(self.phone.ask("POST", f"/v1/items/{key}/finish")[1]["state"], "ready")
        with open(path, "rb") as file:
            self.assertEqual(hashlib.sha256(file.read()).hexdigest(), sha(data))
        self.assertEqual(os.listdir(os.path.dirname(path)), [sha(data)], "nothing of it stays behind")

    @unittest.skipIf(os.geteuid() == 0, "root can read everything")
    def test_a_stored_file_that_cannot_be_read_stays(self):
        data = os.urandom(PART)
        first, _, _ = self.phone.send(data)
        path = self.store.blob("me", sha(data))
        os.chmod(path, 0)
        key, _, _ = self.phone.announce(data)
        self.until(lambda: self.phone.ask("GET", f"/v1/items/{key}")[1]["missing"] == [0])
        os.chmod(path, 0o600)
        self.assertEqual(self.mac.ask("GET", f"/v1/items/{first}/file", raw=True), (200, data))

    def test_what_the_owner_removes_while_it_arrives_is_gone(self):
        self.by_hand()
        data = os.urandom(PART)
        key, _, _ = self.phone.announce(data)
        real = self.store.copy_part
        def removed_meanwhile(*where):
            real(*where)
            self.store.remove(key)
        self.store.copy_part = removed_meanwhile
        self.assertEqual(self.phone.part(key, data, 0)[0], 404)
        self.store.copy_part = real
        self.assertEqual(os.listdir(self.store.path("partial")), [])
        self.assertEqual(self.phone.announce(data, key=key)[2]["missing"], [0])

    def test_settling_goes_on_after_a_thread_that_did_not_start(self):
        data = os.urandom(PART)
        first, _, _ = self.phone.announce(data)
        self.by_hand()
        self.phone.part(first, data, 0)
        del self.server.settle
        real = threading.Thread
        def none(*_, **__):
            raise RuntimeError("can't start new thread")
        threading.Thread = none
        try:
            with self.assertLogs("editday-inbox", "ERROR"):
                self.server.settle(first)
        finally:
            threading.Thread = real
        self.server.settle(str(uuid.uuid4()))
        self.until(lambda: self.mac.ask("GET", "/v1/items")[1]["items"])

    def test_files_of_a_phone_that_is_back_need_room_too(self):
        self.free, size = KEEP_FREE + 6_000_000, 5_000_000
        keys = []
        for n in range(2):
            phone = self.pair("phone")
            keys.append(phone.announce(b"%d" % n, size=size)[0])
            self.store.revoke(phone.id)
        back = self.pair("phone")
        self.assertEqual([back.announce(b"%d" % n, key=keys[n], size=size)[1] for n in range(2)], [200, 507])

    def test_the_same_part_again_and_again_is_one_check(self):
        began, go, running, most = threading.Event(), threading.Event(), [0], [0]
        def slow(key, asked=None):
            running[0] += 1
            most[0] += 1
            began.set()
            go.wait(10)
            running[0] -= 1
        real, self.store.settle = self.store.settle, slow
        data = os.urandom(PART)
        key, _, _ = self.phone.announce(data)
        before = threading.active_count()
        for _ in range(30):
            self.assertEqual(self.phone.part(key, data, 0)[0], 200)
        self.assertTrue(began.wait(5))
        self.until(lambda: threading.active_count() <= before + 2)
        go.set()
        self.until(lambda: not self.server.settler)
        self.assertLessEqual(most[0], 2)
        self.store.settle = real

    def test_a_device_that_was_shut_out_holds_no_room_and_goes_on_when_it_is_back(self):
        self.free, big = KEEP_FREE + 6_000_000, 5_000_000
        key, status, _ = self.phone.announce(b"x", size=big)
        self.assertEqual(status, 200)
        other = self.pair("phone")
        self.assertEqual(other.announce(b"y", size=big)[1], 507)
        self.store.revoke(self.phone.id)
        self.assertEqual(self.mac.ask("GET", "/v1/items")[1]["coming"], [])
        self.assertEqual(other.announce(b"y", size=big)[1], 200)
        self.store.revoke(other.id)
        self.assertEqual(self.pair("phone").announce(b"x", key=key, size=big)[1], 200)

    def test_tidying_survives_a_file_that_goes_away(self):
        self.by_hand()
        keys = []
        for n in range(2):
            data = b"%d" % n * PART
            keys.append(self.phone.announce(data)[0])
            self.phone.part(keys[-1], data, 0)
        real, first = self.store.settle, []
        def settle(key, asked=None):
            if not first:
                first.append(key)
                raise FileNotFoundError(key)
            real(key, asked)
        self.store.settle = settle
        with self.assertLogs("editday-inbox", "ERROR"):
            self.store.tidy()
        self.assertEqual(len(self.mac.ask("GET", "/v1/items")[1]["items"]), 1)
        os.symlink("/nowhere", self.store.path("partial", "a.new"))
        self.store.sweep()

    def test_a_phone_that_is_back_with_everything_sent_needs_no_room(self):
        self.by_hand()
        data = os.urandom(PART * 2)
        key, _, _ = self.phone.announce(data)
        for number in range(2):
            self.phone.part(key, data, number)
        self.store.revoke(self.phone.id)
        self.free = KEEP_FREE - 1
        back = self.pair("phone")
        self.assertEqual(back.announce(data, key=key)[1], 200)
        self.assertEqual(back.ask("POST", f"/v1/items/{key}/finish")[1]["state"], "ready")

    def test_the_phone_hears_why_a_part_is_refused(self):
        """The answer came while the part was still being sent, and was lost with the connection."""
        data = os.urandom(8 << 20)
        self.store.part_size = len(data)
        key, _, _ = self.phone.announce(data)
        os.chmod(self.store.path("partial"), 0o500)
        self.addCleanup(os.chmod, self.store.path("partial"), 0o700)
        if os.geteuid() == 0:
            self.skipTest("root can write everywhere")
        for _ in range(20):
            self.assertEqual(self.phone.part(key, data, 0, len(data)), (507, {"error": "disk-full"}))

    def test_head_has_no_body(self):
        with socket.create_connection(("127.0.0.1", self.port), 5) as connection:
            connection.sendall(b"HEAD /v1/status HTTP/1.1\r\nHost: x\r\n\r\nGET /v1/status HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
            answer = b""
            while True:
                more = connection.recv(4096)
                if not more:
                    break
                answer += more
        self.assertEqual(answer.count(b"HTTP/1.1 401"), 2)
        self.assertEqual(answer.count(b"unknown-device"), 1)

    def test_strange_codes_and_ids_leave_nothing_behind(self):
        self.store.pairing_code("phone")
        body = b'{"code":"\\ud800","name":"x"}'
        self.assertEqual(Device(self.port).ask("POST", "/v1/pair", body), (403, {"error": "wrong-code"}))
        for _ in range(20):
            self.assertEqual(self.phone.ask("POST", f"/v1/items/{uuid.uuid4()}/stop")[0], 200)
        self.assertEqual(self.store.item_locks, {})
