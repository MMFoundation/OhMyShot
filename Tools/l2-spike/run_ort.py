"""PP-OCRv6 on ONNX Runtime over the benchmark corpus: time per image, CPU time, and content CER next
to L1's. Usage: run_ort.py SCRIPTS MODELS CORPUS L1_JSON OUT_JSON PROVIDER(cpu|coreml) SIZE(small|tiny)"""

import json
import os
import resource
import sys
import time
from pathlib import Path

sys.path.insert(0, sys.argv[1])
import cv2  # noqa: E402
import onnxruntime as ort  # noqa: E402

import ppocr  # noqa: E402

models, corpus, l1_json, out_json, provider, size = sys.argv[2:8]
cases = sorted(p.stem for p in Path(corpus).glob("*.png") if p.is_file())
if not cases:
    raise SystemExit(f"No PNG cases in {corpus}")
bench = json.loads(Path(l1_json).read_text())
l1_cases = next((run["cases"] for run in bench if run.get("engine", "l1") == "l1"), [])
l1 = {c["id"]: c for c in l1_cases}


def compare_l1(case, truth):
    run = l1.get(case, {})
    cer = (run.get("score") or {}).get("cerContent")
    if run.get("error") is not None or cer is None:
        return None, None, None
    # A failed run writes its diagnostic into the text file. Only use it for scored runs.
    text = run.get("output")
    saved = Path(corpus) / f"{case}.l1.txt"
    if text is None and saved.is_file():
        text = saved.read_text()
    return ppocr.content_cer(text, truth) if text is not None else None, cer, run.get("milliseconds")


def percent(rate):
    return "unavailable" if rate is None else f"{rate * 100:5.1f}%"


if provider == "coreml":
    providers = [("CoreMLExecutionProvider", {"ModelFormat": "MLProgram", "MLComputeUnits": "ALL", "RequireStaticInputShapes": "0"}), "CPUExecutionProvider"]
else:
    providers = ["CPUExecutionProvider"]

options = ort.SessionOptions()
if os.environ.get("ORT_VERBOSE"):
    options.log_severity_level = 0

load_started = time.perf_counter()
det = ort.InferenceSession(os.path.join(models, f"PP-OCRv6_{size}_det_onnx/inference.onnx"), options, providers=providers)
rec = ort.InferenceSession(os.path.join(models, f"PP-OCRv6_{size}_rec_onnx/inference.onnx"), options, providers=providers)
load_seconds = time.perf_counter() - load_started
decoder = ppocr.Decoder(os.path.join(models, f"PP-OCRv6_{size}_rec_onnx/inference.yml"))
pipeline = ppocr.Pipeline(lambda x: det.run(None, {"x": x})[0], lambda x: rec.run(None, {"x": x})[0], decoder)

# The first call compiles and warms up; timed apart.
first = cv2.imread(os.path.join(corpus, cases[0] + ".png"))
warm_started = time.perf_counter()
pipeline(first)
first_call = time.perf_counter() - warm_started

results = []
for case in cases:
    image = cv2.imread(os.path.join(corpus, case + ".png"))
    truth = (Path(corpus) / f"{case}.truth.txt").read_text()
    l1_python, l1_bench, l1_ms = compare_l1(case, truth)
    timings = {}
    usage = resource.getrusage(resource.RUSAGE_SELF)
    lines = pipeline(image, timings)
    after = resource.getrusage(resource.RUSAGE_SELF)
    text = ppocr.assemble(lines)
    results.append({
        "id": case,
        "size": [image.shape[1], image.shape[0]],
        "ms": timings["total"] * 1000,
        "det_ms": timings["det"] * 1000,
        "rec_ms": timings["rec"] * 1000,
        "post_ms": timings["post"] * 1000,
        "cpu_ms": ((after.ru_utime - usage.ru_utime) + (after.ru_stime - usage.ru_stime)) * 1000,
        "lines": timings["lines"],
        "cer_l2": ppocr.content_cer(text, truth),
        "cer_l1_python": l1_python,
        "cer_l1_bench": l1_bench,
        "l1_ms": l1_ms,
        "text": text,
    })
    print(f"{case:24} {results[-1]['ms']:7.0f} ms (det {results[-1]['det_ms']:5.0f}, rec {results[-1]['rec_ms']:5.0f}, cpu {results[-1]['cpu_ms']:6.0f}) "
          f"lines {timings['lines']:3}  CER L2 {percent(results[-1]['cer_l2'])}  L1 {percent(l1_python)} (bench {percent(l1_bench)})", flush=True)

report = {"provider": provider, "size": size, "load_s": load_seconds, "first_call_s": first_call,
          "content_metric": ppocr.CONTENT_METRIC, "cases": results}
Path(out_json).write_text(json.dumps(report, ensure_ascii=False, indent=1))
times = sorted(r["ms"] for r in results)
print(f"load {load_seconds*1000:.0f} ms, first call {first_call*1000:.0f} ms, p50 {times[len(times)//2]:.0f} ms, p95 {times[int(round(0.95*(len(times)-1)))]:.0f} ms")
