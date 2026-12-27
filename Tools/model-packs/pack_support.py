"""Shared, offline checks and publication for the model pack builders."""
from contextlib import contextmanager
import json
import os
from pathlib import Path
import shutil
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "l3-spike"))
from model_sources import digest, publish, verify_source  # noqa: E402

PADDLEOCR_LICENSE = "https://github.com/PaddlePaddle/PaddleOCR/blob/dab3fe35379033fdcb2d0e9572fac0b36c9a9ebf/LICENSE"


def versions():
    import coremltools
    import torch
    import transformers
    return {"coremltools": coremltools.__version__, "torch": torch.__version__, "transformers": transformers.__version__}


def checked_source(models, repo, revision):
    folder = Path(models) / f"PaddlePaddle_{repo}"
    if not folder.is_dir():
        folder = Path(models) / repo
    verify_source(folder, f"PaddlePaddle/{repo}", revision)
    return folder


def inventory(root, names):
    listing = []

    def visit(path):
        if path.is_symlink():
            raise ValueError(f"Unexpected link in pack: {path}")
        if path.is_dir():
            for child in path.iterdir():
                visit(child)
        elif path.is_file() and path.stat().st_size:
            listing.append({"path": path.relative_to(root).as_posix(), "size": path.stat().st_size, "sha256": digest(path)})
        else:
            raise ValueError(f"Missing or empty pack file: {path}")

    for name in names:
        count = len(listing)
        visit(root / name)
        if len(listing) == count:
            raise ValueError(f"Empty package: {root / name}")
    return sorted(listing, key=lambda item: item["path"])


def record_conversion(out, name, revisions, artifacts):
    record = {"upstream": revisions, "files": inventory(Path(out), artifacts)}
    (Path(out) / f"{name}.sources.json").write_text(json.dumps(record, indent=2))


def verified_conversion(out, name, revisions, artifacts):
    path = Path(out) / f"{name}.sources.json"
    if not path.is_file():
        raise ValueError(f"Missing {path}. Re-run the pinned conversion.")
    record = json.loads(path.read_text())
    if record["upstream"] != revisions or record["files"] != inventory(Path(out), artifacts):
        raise ValueError(f"{name} source revisions or converted files have changed")
    return record["upstream"]


def contains(root, path):
    # resolve() follows links, but on a case-insensitive volume Foo and FOO can still be the same item.
    return path.is_relative_to(root) or (root.exists() and any(
        part.exists() and root.samefile(part) for part in (path, *path.parents)))


@contextmanager
def staged_pack(out, pack, inputs, other_inputs):
    """Copy into a fresh tree. Keep both the previous pack and OUT/files.json on a failed build."""
    out, pack = Path(out).resolve(strict=True), Path(pack).resolve()
    listing = out / "files.json"
    uses_manifest = any(p.name.casefold() == "files.json" and p.parent.exists() and p.parent.samefile(out)
                        for p in (pack, *pack.parents))
    if contains(pack, out) or uses_manifest or os.path.lexists(pack / "Compiled"):
        raise ValueError(f"Expected a separate, uncompiled pack destination: {pack}")
    sources = {name: Path(path).resolve(strict=True) for name, path in inputs.items()}
    for source in [*sources.values(), *(Path(path).resolve(strict=True) for path in other_inputs)]:
        if contains(pack, source) or contains(source, pack) or contains(source, listing):
            raise ValueError(f"Input {source} overlaps the destination")
    for name, source in sources.items():
        if not (source.is_dir() if name.endswith(".mlpackage") else source.is_file()):
            raise ValueError(f"Invalid source for {name}: {source}")

    pack.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=pack.parent) as work, tempfile.TemporaryDirectory(dir=out) as metadata:
        stage = Path(work)
        for name, source in sources.items():
            if source.is_dir():
                shutil.copytree(source, stage / name, symlinks=True)
            else:
                shutil.copyfile(source, stage / name)
        yield stage
        children = sorted(stage.iterdir())
        files = inventory(stage, [child.name for child in children])
        manifest = Path(metadata) / "files.json"
        manifest.write_text(json.dumps(files, indent=2))
        publish([(child, pack / child.name) for child in children] + [(manifest, listing)])
    for item in files:
        print(f"{item['size']:>10}  {item['sha256']}  {item['path']}")
    print(f"{sum(i['size'] for i in files)} bytes in {len(files)} files")
