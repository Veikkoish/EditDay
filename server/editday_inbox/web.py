"""The HTTP side. Listens on this machine only; HTTPS and the private network are in front of it."""
import contextlib
import http.server
import ipaddress
import json
import logging
import os
import re
import socket
import socketserver
import threading
import time

from .store import Refused

log = logging.getLogger("editday-inbox")
MAX_JSON = 2 * 1024 * 1024
MAX_CONNECTIONS = 32
CHUNK = 256 * 1024
REQUEST_SECONDS = 20
PART_SECONDS = 300
KEY = r"([0-9a-f-]{36})"


def local_address(host):
    """Only this machine: anything else would put the server on a network without encryption."""
    try:
        if ipaddress.ip_address(host).is_loopback:
            return host
    except ValueError:
        pass
    raise ValueError("the server only listens on 127.0.0.1; put `tailscale serve` in front of it")


class Handler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    server_version = "editday-inbox"
    sys_version = ""
    timeout = 60
    # Method, path, role (None: anyone with a device, "": nobody known yet), what to do.
    ROUTES = [
        ("POST", r"/v1/pair", "", "pair"),
        ("GET", r"/v1/projects", None, "projects"),
        ("PUT", r"/v1/projects", "mac", "set_projects"),
        ("PUT", rf"/v1/wanted/{KEY}", "phone", "want"),
        ("POST", rf"/v1/wanted/{KEY}/made", "mac", "made"),
        ("PUT", rf"/v1/items/{KEY}", "phone", "start"),
        ("GET", rf"/v1/items/{KEY}", "phone", "progress"),
        ("PUT", rf"/v1/items/{KEY}/parts/([0-9]{{1,6}})", "phone", "part"),
        ("POST", rf"/v1/items/{KEY}/finish", "phone", "finish"),
        ("GET", r"/v1/items", "mac", "waiting"),
        ("GET", rf"/v1/items/{KEY}/file", "mac", "file"),
        ("POST", rf"/v1/items/{KEY}/taken", "mac", "taken"),
    ]

    @property
    def store(self):
        return self.server.store

    def setup(self):
        super().setup()
        self.server.watch(self)

    def finish(self):
        self.server.forget(self)
        super().finish()

    def handle_one_request(self):
        # `timeout` starts again with every byte; this does not. It ends when the whole request has arrived.
        self.deadline = time.monotonic() + self.server.request_seconds
        super().handle_one_request()

    def handle_request(self):
        self.body_left = None
        self.answered = False
        self.device = None
        action = "-"
        try:
            path = self.path.split("?", 1)[0]
            self.body_left = self.announced_body()
            if self.body_left == 0:
                self.deadline = None
            found = [(route, m) for route in self.ROUTES for m in [re.fullmatch(route[1], path)] if m]
            # Who it is comes first: a stranger learns nothing about what exists.
            if not any(route[2] == "" and route[0] == self.command for route, _ in found):
                self.device = self.store.device(self.token())
            match = next(((route, m) for route, m in found if route[0] == self.command), None)
            if match is None:
                raise Refused(405 if found else 404, "unknown")
            (_, _, role, action), m = match
            if role and self.device["role"] != role:
                raise Refused(403, "not-allowed")
            answer = getattr(self, "do_" + action + "_action")(*m.groups())
            if answer is not None:
                self.reply(200, answer)
        except Refused as error:
            self.refuse(error.status, error.word)
        except (ConnectionError, socket.timeout):
            self.close_connection = True
        except Exception:
            log.exception("failed: %s", action)
            self.refuse(500, "server")
        log.info("%s %s %s", self.device["id"] if self.device else "-", action, getattr(self, "status", "-"))

    do_GET = do_PUT = do_POST = do_DELETE = do_HEAD = do_PATCH = do_OPTIONS = handle_request

    # Reading

    def announced_body(self):
        if self.headers.get("Transfer-Encoding") is not None or len(self.headers.get_all("Content-Length") or []) > 1:
            raise Refused(400, "bad-request")
        if self.headers.get("Origin") is not None:
            raise Refused(403, "not-allowed")  # no web page has any business here
        length = self.headers.get("Content-Length")
        if length is None:
            if self.command in ("PUT", "POST"):
                raise Refused(411, "bad-request")
            return 0
        if not re.fullmatch(r"[0-9]{1,15}", length):
            raise Refused(400, "bad-request")
        return int(length)

    def token(self):
        kind, _, token = (self.headers.get("Authorization") or "").partition(" ")
        if kind != "Bearer" or not 20 <= len(token) <= 200:
            raise Refused(401, "unknown-device")
        return token

    def body(self, most, seconds=None):
        if self.body_left > most:
            raise Refused(413, "too-large")
        self.deadline = time.monotonic() + (seconds or self.server.request_seconds)
        data = self.rfile.read(self.body_left)
        self.deadline = None
        if len(data) != self.body_left:
            raise ConnectionError("the body ended early")
        self.body_left = 0
        return data

    def json(self, most=MAX_JSON):
        try:
            value = json.loads(self.body(most) or b"{}")
        except (ValueError, RecursionError):
            raise Refused(400, "bad-request") from None
        if not isinstance(value, dict):
            raise Refused(400, "bad-request")
        return value

    # Answering

    def reply(self, status, value):
        data = json.dumps(value).encode()
        self.head(status, len(data), "application/json")
        self.wfile.write(data)

    def head(self, status, length, kind, extra=()):
        self.status, self.answered = status, True
        if self.body_left != 0:
            self.close_connection = True  # an unread body would be taken for the next request
        self.send_response(status)
        self.send_header("Content-Type", kind)
        self.send_header("Content-Length", str(length))
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Content-Type-Options", "nosniff")
        if self.close_connection:
            self.send_header("Connection", "close")
        for name, value in extra:
            self.send_header(name, value)
        self.end_headers()

    def refuse(self, status, word):
        if self.answered:
            self.close_connection = True
            return
        try:
            self.reply(status, {"error": word})
        except (ConnectionError, socket.timeout):
            self.close_connection = True

    def send_error(self, code, message=None, explain=None):
        """What the base class says about requests it cannot read, without its HTML."""
        self.body_left, self.close_connection = 0, True
        self.command = getattr(self, "command", None)
        self.answered = False
        self.requestline = getattr(self, "requestline", "")
        self.request_version = "HTTP/1.1"
        self.refuse(code, "bad-request")

    def log_message(self, *_):
        pass  # the base class logs addresses and paths

    # What can be asked

    def do_pair_action(self):
        wish = self.json(4096)
        return self.store.pair(wish.get("code"), wish.get("name"))

    def do_projects_action(self):
        return self.store.projects()

    def do_set_projects_action(self):
        self.store.set_projects(self.json().get("projects"))
        return {}

    def do_want_action(self, key):
        return self.store.want_project(self.device, key, self.json().get("title"))

    def do_made_action(self, key):
        return self.store.project_made(key, self.json().get("project"))

    def do_start_action(self, key):
        return self.store.start(self.device, key, self.json())

    def do_progress_action(self, key):
        return self.store.progress(self.device, key)

    def do_part_action(self, key, number):
        row = self.store.item(self.device, key)
        if self.body_left != self.store.part_length(row, int(number)):
            raise Refused(400, "bad-part")
        data = self.body(self.store.part_size, PART_SECONDS)
        self.store.put_part(self.device, key, int(number), data, self.headers.get("X-Part-SHA256") or "")
        return {}

    def do_finish_action(self, key):
        self.body(MAX_JSON)
        return self.store.finish(self.device, key)

    def do_waiting_action(self):
        return self.store.waiting()

    def do_taken_action(self, key):
        self.body(MAX_JSON)
        return self.store.take(self.device, key)

    def do_file_action(self, key):
        row = self.store.item(self.device, key)
        if row["state"] != "ready":
            raise Refused(404, "unknown")
        size, start = row["size"], 0
        asked = self.headers.get("Range")
        if asked is not None:
            m = re.fullmatch(r"bytes=([0-9]{1,15})-", asked)
            if m is None or int(m.group(1)) >= size:
                raise Refused(416, "bad-range")
            start = int(m.group(1))
        try:
            file = open(self.store.blob(row["sha256"]), "rb")
        except FileNotFoundError:
            raise Refused(410, "file-gone") from None
        with file:
            file.seek(start)
            extra = [("Content-Range", f"bytes {start}-{size - 1}/{size}")] if asked is not None else []
            self.head(206 if asked is not None else 200, size - start, "application/octet-stream", extra)
            left, sent = size - start, 0
            while left:
                chunk = file.read(min(CHUNK, left))
                if not chunk:
                    raise ConnectionError("the file is shorter than it was")
                self.wfile.write(chunk)
                left -= len(chunk)
                sent += len(chunk)
                if sent % (CHUNK * 32) == 0:
                    self.store.check(self.device)


class Server(http.server.ThreadingHTTPServer):
    daemon_threads = True
    request_queue_size = 64

    def __init__(self, store, port=0, host="127.0.0.1"):
        self.store = store
        self.request_seconds = REQUEST_SECONDS
        self.slots = threading.BoundedSemaphore(MAX_CONNECTIONS)
        self.open, self.open_lock = set(), threading.Lock()
        super().__init__((local_address(host), port), Handler)

    def watch(self, handler):
        handler.deadline = None
        with self.open_lock:
            self.open.add(handler)

    def forget(self, handler):
        with self.open_lock:
            self.open.discard(handler)

    def service_actions(self):
        """Several times a second: a request that drips in too slowly loses its connection, so it cannot keep others out."""
        now = time.monotonic()
        with self.open_lock:
            for handler in self.open:
                if handler.deadline is not None and handler.deadline < now:
                    with contextlib.suppress(OSError):
                        handler.connection.shutdown(socket.SHUT_RDWR)

    def server_bind(self):
        # The base class looks its own name up in DNS, which can take half a minute.
        socketserver.TCPServer.server_bind(self)
        self.server_name, self.server_port = self.server_address[:2]

    def process_request(self, request, address):
        if not self.slots.acquire(timeout=0.5):
            self.shutdown_request(request)
            return
        try:
            super().process_request(request, address)
        except BaseException:
            self.slots.release()
            raise

    def process_request_thread(self, request, address):
        try:
            super().process_request_thread(request, address)
        finally:
            self.slots.release()

    def handle_error(self, request, address):
        log.warning("a connection failed")
