"""pfetch.py URL DEST SIZE SHA256 [PARTS]: finish a download with parallel Range requests.
Keep DEST's existing prefix until the assembled file has the expected size and SHA-256."""
import hashlib
import http.client
import os
from pathlib import Path
import re
import shutil
import sys
import tempfile
import time
import urllib.error
import urllib.request
from concurrent.futures import ThreadPoolExecutor


def fetch_part(url, part, start, end, size):
    failures = 0
    while True:
        if part.is_symlink():
            raise ValueError(f"Unsafe partial file {part}")
        got = part.stat().st_size if part.exists() else 0
        first = start + got
        if first == end + 1:
            return part
        if first > end:
            raise ValueError(f"Oversized partial file {part}")
        request = urllib.request.Request(url, headers={"Range": f"bytes={first}-{end}", "User-Agent": "pfetch"})
        with part.open("ab") as file:
            try:
                with urllib.request.urlopen(request, timeout=30) as response:
                    expected = f"bytes {first}-{end}/{size}"
                    length = response.headers.get("Content-Length")
                    if (response.status != 206 or response.headers.get("Content-Range") != expected
                            or (length is not None and int(length) != end - first + 1)):
                        raise ValueError(f"Expected HTTP 206 with Content-Range {expected}")
                    remaining = end - first + 1
                    while block := response.read(min(1 << 20, remaining + 1)):
                        if len(block) > remaining:
                            file.truncate(got)
                            raise ValueError(f"Received more than {expected}")
                        file.write(block)
                        remaining -= len(block)
                    if remaining == 0:
                        return part
            except urllib.error.HTTPError as error:
                error.close()
                if error.code not in (408, 429, 500, 502, 503, 504):
                    raise
            except (urllib.error.URLError, ConnectionError, TimeoutError, http.client.HTTPException):
                pass  # A reset can leave a valid prefix. Local I/O errors must propagate.
        failures = failures + 1 if part.stat().st_size == got else 0
        if failures >= 5:
            raise RuntimeError(f"No progress downloading {part}")
        time.sleep(2)


def verify(path, size, sha):
    digest = hashlib.sha256()
    with path.open("rb") as file:
        while block := file.read(1 << 20):
            digest.update(block)
    if path.stat().st_size != size or digest.hexdigest() != sha:
        raise ValueError(f"BAD size or SHA-256 for {path}")


def download(url, dest, size, sha, parts=8):
    if parts <= 0 or size < 0 or not re.fullmatch(r"[0-9a-fA-F]{64}", sha):
        raise ValueError("Expected a nonnegative size, SHA-256 and a positive part count")
    sha = sha.lower()
    dest = Path(dest)
    dest.parent.mkdir(parents=True, exist_ok=True)
    if dest.is_symlink() or (dest.exists() and not dest.is_file()):
        raise ValueError(f"Expected a regular destination file {dest}")
    have = dest.stat().st_size if dest.exists() else 0
    if have > size:
        raise ValueError(f"Oversized destination {dest}")
    if have == size and dest.exists():
        verify(dest, size, sha)
        return 0

    identity = hashlib.sha256(f"{url}\n{size}\n{sha}".encode()).hexdigest()
    chunk = max(1, (size - have + parts - 1) // parts)

    def fetch(start):
        end = min(size, start + chunk) - 1
        part = dest.with_name(f".{dest.name}.part-{identity}-{start}-{end}")
        return fetch_part(url, part, start, end, size)

    with ThreadPoolExecutor(max_workers=min(parts, 32)) as executor:
        files = list(executor.map(fetch, range(have, size, chunk)))
    with tempfile.TemporaryDirectory(dir=dest.parent) as directory:
        joined = Path(directory) / "joined"
        with joined.open("wb") as output:
            for path in ([dest] if have else []) + files:
                with path.open("rb") as source:
                    shutil.copyfileobj(source, output, 1 << 20)
        verify(joined, size, sha)
        os.replace(joined, dest)
    for part in files:
        part.unlink()
    return size - have


if __name__ == "__main__":
    if len(sys.argv) not in (5, 6):
        raise SystemExit(__doc__)
    started = time.monotonic()
    try:
        count = download(sys.argv[1], sys.argv[2], int(sys.argv[3]), sys.argv[4], int(sys.argv[5]) if len(sys.argv) == 6 else 8)
    except (OSError, ValueError, RuntimeError) as error:
        raise SystemExit(str(error))
    print(f"ok {sys.argv[2]}: {count / 1e6:.0f} MB in {time.monotonic() - started:.0f} s")
