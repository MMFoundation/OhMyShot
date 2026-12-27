"""Fetch weights and configuration with curl, or verify a fetched model offline before conversion."""
import hashlib
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import time
from urllib.parse import quote


def digest(path, git_blob=False):
    # Hub metadata gives SHA-256 for LFS objects and the Git blob ID for ordinary files.
    hasher = hashlib.sha1(f"blob {path.stat().st_size}\0".encode()) if git_blob else hashlib.sha256()
    with path.open("rb") as file:
        while block := file.read(1 << 20):
            hasher.update(block)
    return hasher.hexdigest()


def publish(files):
    """Replace only the listed paths, with same-volume backups until every rename succeeds."""
    backups, undo = {}, []
    for source, target in files:
        if target.is_symlink() or (target.exists() and source.is_dir() != target.is_dir()):
            raise ValueError(f"Unexpected destination {target}")
    try:
        for source, target in files:
            target.parent.mkdir(parents=True, exist_ok=True)
            if target.exists():
                if target.parent not in backups:
                    backups[target.parent] = Path(tempfile.mkdtemp(prefix=".previous-", dir=target.parent))
                backup = backups[target.parent] / target.name
                os.replace(target, backup)
                undo.append((backup, target))
            os.replace(source, target)
            undo.append((target, source))
    except BaseException as failure:
        unrestored = []
        for moved, original in reversed(undo):
            try:
                os.replace(moved, original)
            except OSError:
                unrestored.append(str(moved))
        if unrestored:
            raise RuntimeError(f"Publication failed. Check retained backups: {', '.join(unrestored)}") from failure
        for folder in backups.values():
            folder.rmdir()
        raise
    for folder in backups.values():
        shutil.rmtree(folder)


def selected(name):
    return name.endswith((".json", ".safetensors", ".jinja", ".model", ".txt", ".yml", ".onnx")) or name.startswith("LICENSE") or name == "README.md"


def entry(folder, name):
    path = folder / name
    if not name or Path(name).is_absolute() or ".." in Path(name).parts or path.resolve() != path:
        raise ValueError(f"Invalid path or link in model folder: {name}")
    return path


def matches(path, size, expected):
    return path.is_file() and path.stat().st_size == size and digest(path, git_blob=len(expected) == 40) == expected


def validate(folder, files):
    if not files:
        raise ValueError("Missing model file list")
    for name, (size, expected) in files.items():
        entry(folder, name)
        if not selected(name) or size is None or size < 0 or not re.fullmatch(r"(?:[0-9a-f]{40}|[0-9a-f]{64})", expected or ""):
            raise ValueError(f"Missing or invalid Hub metadata for {name}. Re-run fetch.sh at the pinned revision.")
    # A leftover alternative config or weights file can override the selected files in from_pretrained.
    for path in folder.rglob("*"):
        name = path.relative_to(folder).as_posix()
        if path.is_file() and selected(name) and name not in files:
            raise ValueError(f"Unverified model file {path}. Use a clean destination.")


def verify_source(folder, repo, revision):
    folder = Path(folder).resolve()
    if not (folder / "REVISION").is_file() or not (folder / ".files").is_file():
        raise ValueError(f"Missing model metadata. Re-run fetch.sh {repo} {folder} {revision}")
    marker = (folder / "REVISION").read_text().split()
    lines = (folder / ".files").read_text().splitlines()
    if marker != [repo, revision] or not lines or lines[0] != revision:
        raise ValueError(f"{folder} is not {repo} at {revision}")
    files = {}
    for line in lines[1:]:
        name, size, expected = line.rsplit(" ", 2)
        files[name] = int(size), expected
    validate(folder, files)
    for name, (size, expected) in files.items():
        if not matches(folder / name, size, expected):
            raise ValueError(f"BAD size or digest for {folder / name}")
    return revision


def download(url, partial, size, expected):
    partial.parent.mkdir(parents=True, exist_ok=True)
    if size == 0:
        partial.touch(exist_ok=True)
    failures = 0
    while (have := partial.stat().st_size if partial.exists() else 0) < size:
        result = subprocess.run(["curl", "-sSfL", "-C", "-", "--connect-timeout", "30",
                                 "--speed-time", "30", "--speed-limit", "10000", "-o", str(partial),
                                 "-w", "%{http_code}", url], stdout=subprocess.PIPE, text=True)
        transient = result.returncode in (6, 7, 16, 18, 28, 52, 55, 56, 92) or (
            result.returncode == 22 and result.stdout in ("408", "429", "500", "502", "503", "504"))
        if result.returncode and not transient:
            result.check_returncode()
        current = partial.stat().st_size if partial.exists() else 0
        failures = failures + 1 if current == have else 0
        if failures >= 5:
            raise RuntimeError(f"No progress downloading {partial}")
        if current < size:
            time.sleep(2)
    if not matches(partial, size, expected):
        # Bad bytes cannot be a completed candidate on the next attempt. The old snapshot is untouched.
        partial.unlink(missing_ok=True)
        raise ValueError(f"BAD size or digest for {partial}")


def fetch(repo, destination, revision=None):
    from huggingface_hub import HfApi

    info = HfApi().model_info(repo, revision=revision, files_metadata=True)
    sha = info.sha
    if not re.fullmatch(r"[0-9a-f]{40}", sha) or (revision is not None and sha != revision):
        raise ValueError(f"Unexpected Hub revision {sha}")
    files = {item.rfilename: (item.size, item.lfs.sha256 if item.lfs else item.blob_id)
             for item in info.siblings if selected(item.rfilename)}
    folder = Path(destination).resolve()
    validate(folder, files)
    work = folder.with_name(f".{folder.name}.partial-{sha}")
    if work.is_symlink():
        raise ValueError(f"Unexpected staging link {work}")
    work.mkdir(parents=True, exist_ok=True)
    changes = []
    for name, (size, expected) in files.items():
        path = folder / name
        if matches(path, size, expected):
            continue
        partial = entry(work, name)
        download(f"https://huggingface.co/{repo}/resolve/{sha}/{quote(name)}", partial, size, expected)
        changes.append((partial, path))
    listing = sha + "\n" + "".join(f"{name} {size} {checksum}\n" for name, (size, checksum) in files.items())
    for name, body in ((".files", listing), ("REVISION", f"{repo} {sha}\n")):
        marker = entry(work, name)
        marker.write_text(body)
        changes.append((marker, folder / name))
    publish(changes)
    if not any(work.iterdir()):
        work.rmdir()
    print(f"done {repo} {sha}")


if __name__ == "__main__":
    if len(sys.argv) not in (3, 4):
        raise SystemExit("Usage: fetch.sh REPO DEST [REVISION]")
    try:
        fetch(*sys.argv[1:])
    except (OSError, ValueError, RuntimeError, subprocess.CalledProcessError) as error:
        raise SystemExit(str(error))
