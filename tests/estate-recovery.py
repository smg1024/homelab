"""Exercise the forced backup command with synthetic ciphertext in a temporary directory."""
import hashlib
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time

tool = Path(__file__).resolve().parents[1] / "modules/aspects/_estate-tinder/archive.py"


def run(command, data=b"", code=0):
    result = subprocess.run([sys.executable, tool, command], input=data, capture_output=True, timeout=10)
    assert result.returncode == code, (command, result.returncode, result.stderr)
    assert not result.stderr and b"private" not in result.stdout
    return result.stdout


with tempfile.TemporaryDirectory() as workspace:
    os.chdir(workspace)
    keys = subprocess.run(["age-keygen"], check=True, capture_output=True).stdout
    recipient = subprocess.check_output(["age-keygen", "-y"], input=keys).decode().strip()
    encrypted = subprocess.check_output(["age", "-r", recipient], input=b"private fixture")
    digest = hashlib.sha256(encrypted).hexdigest()
    now = int(time.time())

    def frame(stamp, payload=encrypted, checksum=digest):
        return f"{stamp} {len(payload)} {checksum}\n".encode() + payload

    assert run("sweep", code=1) == b"offsite_missing\n"
    assert run("receive", frame(now)) == b"stored\n"
    assert run("receive", frame(now)) == b"stored\n"
    [archive] = list(Path(".").glob("*.age"))
    assert archive.read_bytes() == encrypted and archive.stat().st_mode & 0o777 == 0o600
    assert run("sweep") == b"offsite_recent\n"
    replacement = subprocess.check_output(["age", "-r", recipient], input=b"private fixture")
    assert run("receive", frame(now, replacement, hashlib.sha256(replacement).hexdigest()), 1) == b"rejected\n"
    assert archive.read_bytes() == encrypted
    for broken in (
        frame(now + 3600), frame(now - 7 * 86400), frame(now - 1)[:-1], frame(now - 1) + b"x",
        frame(now - 1, checksum="0"*64), b"../../private\n",
        frame(now - 1, b"private", hashlib.sha256(b"private").hexdigest()),
    ):
        assert run("receive", broken, 1) == b"rejected\n"
    assert list(Path(".").glob("*.age")) == [archive]
    archive.write_bytes(b"corrupt")
    assert run("sweep", code=1) == b"offsite_corrupt\n"
    assert run("receive", frame(now), 1) == b"rejected\n"
    assert archive.read_bytes() == b"corrupt"
    archive.unlink()
    assert run("receive", frame(now - 26 * 3600)) == b"stored\n"
    assert run("sweep", code=1) == b"offsite_overdue\n"
    [old] = list(Path(".").glob("*.age"))
    old.rename(f"{now - 7 * 86400}-{digest}.age")
    Path(".receiving-partial").write_bytes(b"partial")
    private = Path("unrelated")
    private.write_text("private")
    assert run("sweep", code=1) == b"offsite_missing\n"
    assert private.read_text() == "private" and not list(Path(".").glob("*.age"))
    assert not Path(".receiving-partial").exists()
    print("Offsite archive checks passed")
