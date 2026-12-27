"""How much of a whole screen's known text a reading holds: the benchmark's real regions, found in a reading of the
whole capture they were cut from.

screen_score.py SCREENS_DIR READING...
SCREENS_DIR holds NAME.png and NAME.txt, the truths of the regions cut from it (Tools/ocr-bench/real). A READING is a
vlm_mlx.py or uocr_mlx.py result (.json, keyed by NAME), or a pattern with %s for NAME (ocr-bench --save's
"DIR/real-%s.l1.txt"). Each truth line is matched to the closest stretch of the whole reading (edit distance, the
stretch free to start and end anywhere, on vlm_score's content characters), so reading order and the rest of the
screen cost nothing. Recall is 1 - the lines' summed distance / their characters; a line is missed when its
distance is half its length or more.
"""
import json, sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent))
from vlm_score import content, strip_markup

def distances(lines, text):
    """Each line's least edit distance to any stretch of text (semi-global), all lines at once."""
    import numpy as np

    lens = np.array([len(l) for l in lines])
    width = lens.max()
    pattern = np.full((len(lines), width), -1)
    # A content character can span several Unicode code points.
    ids = {}
    for i, line in enumerate(lines):
        pattern[i, :len(line)] = [ids.setdefault(c, len(ids)) for c in line]
    rows, ar = np.arange(len(lines)), np.arange(width + 1)
    prev = np.tile(ar, (len(lines), 1))
    best = lens.copy()
    for c in text:
        base = np.empty_like(prev)
        base[:, 0] = 0
        base[:, 1:] = np.minimum(prev[:, :-1] + (pattern != ids.get(c, -2)), prev[:, 1:] + 1)
        prev = np.minimum.accumulate(base - ar, axis=1) + ar
        best = np.minimum(best, prev[rows, lens])
    return best, lens


def score_reading(screens, names, reading):
    structured = reading.endswith(".json")
    if structured:
        texts = json.loads(Path(reading).read_text())
    elif "%s" not in reading:
        print(f"{reading}: expected a reading pattern containing %s", file=sys.stderr)
        return False
    tot_d = tot_n = missed = count = matched = 0
    print(reading)
    for name in names:
        if structured:
            if name not in texts:
                print(f"  {name}: missing reading")
                continue
            text = strip_markup(texts[name]["text"])
        else:
            path = Path(reading.replace("%s", name))
            if not path.is_file():
                print(f"  {name}: missing reading")
                continue
            text = path.read_text()
        matched += 1
        lines = [c for c in (content(l) for l in (screens / f"{name}.txt").read_text().splitlines()) if c]
        if not lines:
            print(f"  {name}: no scorable truth lines")
            continue
        chars = content(text)
        d, n = distances(lines, chars)
        errors, length = sum(d), sum(n)
        misses = sum(2 * error >= size for error, size in zip(d, n))
        tot_d += errors
        tot_n += length
        missed += misses
        count += len(lines)
        print(f"  {name}: recall {100 * (1 - errors / length):.1f}%, {misses} of {len(lines)} lines missed, "
              f"reading {len(chars)} characters")
    coverage = f"matched {matched}/{len(names)} screens"
    if not tot_n:
        print(f"{reading}: no scorable lines ({coverage})", file=sys.stderr)
        return False
    print(f"recall {100 * (1 - tot_d / tot_n):.1f}%, {missed} of {count} lines missed, {coverage}")
    return True


if __name__ == "__main__":
    if len(sys.argv) < 3:
        raise SystemExit("Usage: screen_score.py SCREENS_DIR READING...")
    screens = Path(sys.argv[1])
    names = sorted(p.stem for p in screens.glob("*.png") if p.is_file())
    results = [score_reading(screens, names, reading) for reading in sys.argv[2:]]
    if not all(results):
        raise SystemExit(1)
