"""Run inside the dedicated inbox. The SSH client has no filename or cleanup option."""
import fcntl
from contextlib import nullcontext
import hashlib
import os
from pathlib import Path
import re
import shutil
import sys
import tempfile
import time

WEEK = 7 * 86400
MAX_BYTES = 4 * 1024**3
MAGIC = b"age-encryption.org/v1\n"


def receive(now):
    stream = sys.stdin.buffer
    header = re.fullmatch(rb"([0-9]{10}) ([0-9]{1,10}) ([0-9a-f]{64})\n", stream.readline(128))
    if not header:
        raise ValueError
    stamp, size, digest = header.groups()
    stamp, size, digest = int(stamp), int(size), digest.decode()
    if not now - WEEK < stamp <= now or not 0 < size <= MAX_BYTES:
        raise ValueError
    final = Path(f"{stamp}-{digest}.age")
    existing = list(Path(".").glob(f"{stamp}-*.age"))
    if existing and (existing != [final] or final.is_symlink() or not final.is_file()):
        return "offsite_conflict"
    # Seven daily slots plus one boundary overlap. Keep space for the ledger.
    if not existing and (
        len(list(Path(".").glob("*.age"))) >= 8 or shutil.disk_usage(".").free < size + 2 * 1024**3
    ):
        return "offsite_full"
    target = nullcontext() if existing else tempfile.NamedTemporaryFile(dir=".", prefix=".receiving-")
    with target as staged:
        checksum = hashlib.sha256()
        pending = size
        while pending:
            chunk = stream.read(min(pending, 1024**2))
            if not chunk or (pending == size and not chunk.startswith(MAGIC)):
                raise ValueError
            if staged is not None:
                staged.write(chunk)
            checksum.update(chunk)
            pending -= len(chunk)
        if stream.read(1) or checksum.hexdigest() != digest or time.time() >= stamp + WEEK:
            raise ValueError
        if staged is not None:
            staged.flush()
            os.fsync(staged.fileno())
            os.link(staged.name, final)
        else:
            with final.open("rb") as prior:
                if hashlib.file_digest(prior, "sha256").hexdigest() != digest:
                    raise ValueError
    if time.time() >= stamp + WEEK:
        raise ValueError
    return "stored"


def sweep(now):
    latest = 0
    damaged = False
    for path in Path(".").iterdir():
        if path.is_symlink() or not path.is_file():
            continue
        match = re.fullmatch(r"([0-9]{10})-[0-9a-f]{64}\.age", path.name)
        if match:
            stamp = int(match[1])
            if stamp <= now - WEEK:
                path.unlink()
            elif stamp <= now:
                with path.open("rb") as archive:
                    if archive.read(len(MAGIC)) != MAGIC:
                        damaged = True
                    else:
                        latest = max(latest, stamp)
    if damaged:
        return "offsite_corrupt"
    if not latest:
        return "offsite_missing"
    return "offsite_overdue" if latest <= now - 26 * 3600 else "offsite_recent"


def main():
    try:
        with open(".archive.lock", "a") as lock:
            # Serialize senders and partial cleanup only. Published files are immutable.
            try:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                if sys.argv[1:] == ["receive"]:
                    raise
            else:
                for partial in Path(".").glob(".receiving-*"):
                    partial.unlink()
            now = int(time.time())
            if sys.argv[1:] == ["receive"]:
                status = receive(now)
            elif sys.argv[1:] in (["sweep"], ["sweep", "--monitor"]):
                try:
                    status = sweep(now)
                except OSError:
                    status = "offsite_expiry_failed"
                if "--monitor" in sys.argv:
                    space = shutil.disk_usage(".")
                    if space.used >= space.total * 0.8:
                        print("offsite_disk_high")
                        if status == "offsite_recent":
                            status = "offsite_capacity_alert"
            else:
                raise ValueError
            directory = os.open(".", os.O_RDONLY)
            try:
                os.fsync(directory)
            finally:
                os.close(directory)
    except (ValueError, OSError):
        status = "rejected"
    print(status)
    return 0 if status in ("stored", "offsite_recent") else 1


if __name__ == "__main__":
    sys.exit(main())
