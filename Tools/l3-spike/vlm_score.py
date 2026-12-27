"""Score VLM output (from vlm_mlx.py).

vlm_score.py formula CORPUS_DIR RESULT.json        token error rate / exact / same render
vlm_score.py table   TABLES_DIR RESULT.json         cell accuracy (ocr-bench's rule: same row and column, content equal)
vlm_score.py text    BENCH_DIR RESULT.json          content CER (ocr-bench's Normalize.content), markup stripped
vlm_score.py chart   CHARTS_DIR RESULT.json         categories found, and their values: exact where the chart writes them
                                                    (charts.py's "labelled"), else the error against the axis's range
"""
import html, json, re, sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent))
import score

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from ocr_metrics import CONTENT_METRIC, cer, content

def strip_markup(text):
    text = re.sub(r"<(fcel|ecel|lcel|ucel|xcel|nl)>", " ", text)
    text = re.sub(r"</?[a-zA-Z][^>]*>", " ", text)          # HTML tags
    text = re.sub(r"^\s*\|?\s*:?-{3,}.*$", " ", text, flags=re.M)  # markdown table rules
    text = text.replace("|", " ")
    text = re.sub(r"^#+\s*", "", text, flags=re.M)
    text = text.replace("**", "").replace("$$", "")
    return html.unescape(text)

def parse_table(text):
    """Rows of cell strings from OTSL tokens, an HTML table, or a Markdown table."""
    if "<fcel>" in text or "<ecel>" in text:
        rows = []
        for line in text.split("<nl>"):
            cells = re.findall(r"<(fcel|ecel|lcel|ucel|xcel)>([^<]*)", line)
            if cells:
                rows.append([c[1].strip() if c[0] == "fcel" else "" for c in cells])
        return rows
    if "<tr" in text:
        rows = []
        for tr in re.findall(r"<tr[^>]*>(.*?)</tr>", text, flags=re.S):
            rows.append([html.unescape(re.sub(r"<[^>]+>", "", c)).strip() for c in re.findall(r"<t[dh][^>]*>(.*?)</t[dh]>", tr, flags=re.S)])
        return rows
    rows, bare_width = [], 0
    for line in text.splitlines():
        if "|" in line and not re.match(r"^\s*\|?\s*:?-{3,}", line):
            line = line.strip()
            # With no outer bars in the header, a boundary pipe may separate an empty cell.
            if not rows and not line.startswith("|") and not line.endswith("|"):
                bare_width = line.count("|") + 1
            if line.count("|") + 1 != bare_width:
                line = line.removeprefix("|").removesuffix("|")
            rows.append([c.strip() for c in line.split("|")])
    return rows

mode = sys.argv[1] if __name__ == "__main__" else None  # screen_score.py imports content() and strip_markup()
if mode == "formula":
    corpus, res = Path(sys.argv[2]), json.loads(Path(sys.argv[3]).read_text())
    preds = {}
    for k, v in res.items():
        t = v["text"].strip()
        t = re.sub(r"^\$\$|\$\$$", "", t).strip()
        t = re.sub(r"^\\\[|\\\]$", "", t).strip()
        preds[k] = t
    p = Path(sys.argv[3]).with_suffix(".latex.json")
    p.write_text(json.dumps(preds, ensure_ascii=False))
    sys.argv = ["score.py", str(corpus), str(p), "--render"] + (["--worst"] if "--worst" in sys.argv else [])
    score.main()
elif mode == "table":
    tables, res = Path(sys.argv[2]), json.loads(Path(sys.argv[3]).read_text())
    tot_c = tot_n = shapes = 0
    for k, v in sorted(res.items()):
        truth = json.loads((tables / f"{k.rsplit('_', 1)[0]}.json").read_text())
        rows = parse_table(v["text"])
        n = sum(len(r) for r in truth)
        c = sum(1 for i, r in enumerate(truth) for j, cell in enumerate(r)
                if i < len(rows) and j < len(rows[i]) and content(rows[i][j]) == content(cell))
        shape = len(rows) == len(truth) and all(len(a) == len(b) for a, b in zip(rows, truth))
        tot_c += c; tot_n += n; shapes += shape
        print(f"  {k}: cells {c}/{n}, shape {'ok' if shape else 'off'}")
    print(f"cells {100*tot_c/max(1,tot_n):.1f}% ({tot_c}/{tot_n}); shape {shapes}/{len(res)}")
elif mode == "text":
    bench, res = Path(sys.argv[2]), json.loads(Path(sys.argv[3]).read_text())
    rates = []
    for k, v in sorted(res.items()):
        truth = (bench / f"{k}.truth.txt").read_text()
        r = cer(content(strip_markup(v["text"])), content(truth))
        rates.append((k, r))
    for k, r in rates:
        print(f"  {k}: {100*r:.1f}%")
    print(f"mean content CER {100*sum(r for _, r in rates)/len(rates):.2f}% over {len(rates)} ({CONTENT_METRIC})")
elif mode == "chart":
    import math

    charts, res = Path(sys.argv[2]), json.loads(Path(sys.argv[3]).read_text())

    def number(cell):
        cell = cell.replace(",", "").replace("%", "").strip()
        try:
            return float(cell)
        except ValueError:
            return None

    found = rows_n = exact = labelled = 0
    errors = []
    for k, v in sorted(res.items()):
        name = k.rsplit("_", 1)[0]
        truth = json.loads((charts / f"{name}.json").read_text())
        if not truth["labelled"]:
            # Older copies of the weekly chart have the same 0–50 scale but omit it in JSON.
            span = truth.get("axis_range", 50 if name == "c-bars-unlabelled" else None)
            if not isinstance(span, (int, float)) or not math.isfinite(span) or span <= 0:
                raise SystemExit(f"Invalid or missing axis_range for {name}. Regenerate the chart with charts.py.")
        lines = [[c.strip() for c in line.split("|")] for line in v["text"].splitlines() if "|" in line]
        ok = vals = targets = 0
        for row in truth["rows"]:
            label, want = content(row[0]), [number(c) for c in row[1:]]
            match = next((line for line in lines if any(content(c) == label for c in line)), None)
            if truth["labelled"]:
                targets += len(want)
            if match is None:
                continue
            ok += 1
            got = [value for c in match if (value := number(c)) is not None and content(c) != label]
            for i, w in enumerate(want):
                g = got[i] if i < len(got) else None
                if truth["labelled"]:
                    vals += g is not None and abs(g - w) < 1e-6
                elif g is not None:
                    errors.append(abs(g - w) / span)
        found += ok
        rows_n += len(truth["rows"])
        exact += vals
        labelled += targets
        print(f"  {k}: categories {ok}/{len(truth['rows'])}"
              + (f", values {vals}/{targets}" if truth["labelled"] else ""))
    print(f"categories {found}/{rows_n}; written values {exact}/{labelled}"
          + (f"; unwritten values off by {100 * sum(errors) / len(errors):.1f}% of the axis range on average ({len(errors)})" if errors else ""))
