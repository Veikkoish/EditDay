"""Limits, and what is accepted from outside."""
import hashlib
import os
import re

PART_SIZE = 8 * 1024 * 1024
MAX_SIZE = 50 * 1024 ** 3
KEEP_FREE = 2 * 1024 ** 3
MAX_PROJECTS = 5000
MAX_WAITING = 1000
CODE_LETTERS = "ABCDEFGHJKMNPQRSTUVWXYZ23456789"
CODE_SECONDS = 600
CODE_TRIES = 5
KINDS = ("photo", "video", "audio")
UUID = re.compile(r"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\Z")
SHA256 = re.compile(r"^[0-9a-f]{64}\Z")


class Refused(Exception):
    """A request that is not done, with the HTTP status and a short word the clients know."""

    def __init__(self, status, word):
        super().__init__(word)
        self.status = status
        self.word = word


def digest(text):
    return hashlib.sha256(text.encode("utf-8", "surrogatepass")).hexdigest()


def clean_text(value, longest, word):
    if not isinstance(value, str) or not value.strip() or len(value.encode("utf-8", "surrogatepass")) > longest:
        raise Refused(400, word)
    if any(ord(c) < 32 or ord(c) == 127 or 0xD800 <= ord(c) <= 0xDFFF for c in value):
        raise Refused(400, word)
    return value.strip()


def clean_name(value):
    name = clean_text(value, 255, "bad-name")
    if "/" in name or "\\" in name or name.startswith("."):
        raise Refused(400, "bad-name")
    return name


def clean_id(value):
    if not isinstance(value, str) or not UUID.match(value):
        raise Refused(400, "bad-id")
    return value


def sync_folder(path):
    handle = os.open(path, os.O_RDONLY)
    try:
        os.fsync(handle)
    finally:
        os.close(handle)
