"""Shared input checks and publication of pictures with their benchmark truths."""
from contextlib import contextmanager
import json
from pathlib import Path
import subprocess
import tempfile

from model_sources import publish


def check_images(images):
    if not images:
        raise SystemExit("Expected at least one image")
    seen = {}
    for path in images:
        name = Path(path).stem
        if name in seen:
            raise SystemExit(f"Duplicate image stem {name!r}: {seen[name]} and {path}")
        seen[name] = path


def formula_images(corpus, pattern):
    try:
        pictures = sorted(p for p in corpus.glob(pattern) if p.is_file())
    except (ValueError, NotImplementedError) as error:
        raise SystemExit(f"Invalid pattern {pattern!r} in {corpus}: {error}")
    if not pictures:
        raise SystemExit(f"No pictures matching {pattern!r} in {corpus}")
    check_images(pictures)
    return pictures


def require_picture(path):
    if path.is_symlink() or not path.is_file() or not path.stat().st_size:
        raise ValueError(f"Renderer produced no picture at {path}")


@contextmanager
def staged_case(folder, name, truth):
    """Keep the previous image(s) and JSON together until all new scales succeed."""
    folder.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=folder) as work:
        work = Path(work)
        yield work
        files = list(work.iterdir())
        reference = work / f"{name}.json"
        reference.write_text(json.dumps(truth, ensure_ascii=False))
        publish([(path, folder / path.name) for path in [*files, reference]])


def shoot(name, page, folder, bg, truth, size="760,420"):
    chrome = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
    with staged_case(folder, name, truth) as work:
        html = work / f"{name}.html"
        html.write_text(page)
        for scale in (1, 2):
            raw = work / f"{name}_{scale}x.raw.png"
            png = work / f"{name}_{scale}x.png"
            subprocess.run([chrome, "--headless", "--disable-gpu", "--hide-scrollbars",
                            f"--force-device-scale-factor={scale}", f"--window-size={size}",
                            f"--screenshot={raw}", html.as_uri()], check=True, capture_output=True, timeout=60)
            require_picture(raw)
            subprocess.run(["magick", str(raw), "-trim", "-bordercolor", bg, "-border", str(10 * scale),
                            "+repage", str(png)], check=True)
            require_picture(png)
            raw.unlink()
