"""Read images with a document VLM on MLX (mlx-vlm), greedy.

vlm_mlx.py MODEL_PATH PROMPT OUT.json IMAGE...
Records per image: text, prompt tokens, generated tokens, prefill and decode speed, wall time.
"""
import json, sys, time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent))
from l3_corpus import check_images

model_path, task, out = sys.argv[1], sys.argv[2], Path(sys.argv[3])
images = sys.argv[4:]
check_images(images)

import mlx.core as mx
from mlx_vlm import load, generate
from mlx_vlm.prompt_utils import apply_chat_template
from usage import report_mlx

t = time.perf_counter()
model, processor = load(model_path)
load_s = time.perf_counter() - t
config = model.config
prompt = apply_chat_template(processor, config, task, num_images=1)
results = {}
peak_bytes = 0
# One unscored warm-up so the first image doesn't carry Metal's kernel compilation.
generate(model, processor, prompt, image=[images[0]], max_tokens=8, temperature=0.0, verbose=False)
for path in images:
    mx.reset_peak_memory()
    t = time.perf_counter()
    r = generate(model, processor, prompt, image=[path], max_tokens=2048, temperature=0.0, verbose=False)
    wall = time.perf_counter() - t
    peak = mx.get_peak_memory()
    peak_bytes = max(peak_bytes, peak)
    results[Path(path).stem] = {"text": r.text, "prompt_tokens": r.prompt_tokens, "tokens": r.generation_tokens,
                                "prefill_tps": r.prompt_tps, "decode_tps": r.generation_tps, "wall": wall,
                                "peak_gb": peak / 1e9}
    print(f"{Path(path).stem}: {wall:.2f} s, prompt {r.prompt_tokens} tok at {r.prompt_tps:.0f}/s, "
          f"{r.generation_tokens} tok at {r.generation_tps:.0f}/s: {r.text[:120]!r}", flush=True)
out.write_text(json.dumps(results, ensure_ascii=False, indent=0))
report_mlx(f"{Path(model_path).name} {task}", results, load_s, peak_bytes)
