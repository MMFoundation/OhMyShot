# L2 runtime spike

How the L2 decision was measured (Docs/ocr.md › L2 runtime): PP-OCRv6 small on ONNX Runtime, on ONNX
Runtime's Core ML provider, and as native Core ML, over the OCR benchmark's corpus. Nothing here is
built into the app; the models and the Python environment stay outside the repository.

## Setup

```sh
L2=/some/scratch/dir            # outside the repository
uv venv $L2/venv --python 3.13
uv pip install --python $L2/venv/bin/python --exclude-newer 2026-09-25 \
  torch==2.14.0 onnxruntime==1.30.0 opencv-python-headless==5.0.0.93 transformers==5.17.0 coremltools==9.0 \
  numpy pillow pyclipper pyyaml regex safetensors tokenizers "huggingface-hub<2"
```

The models, from the PaddlePaddle organization on Hugging Face (Apache-2.0), each repository in its
own folder under `$L2/models`: `PP-OCRv6_{small,tiny}_{det,rec}_onnx` (`inference.onnx`,
`inference.yml`) and `PP-OCRv6_small_{det,rec}_safetensors` (`model.safetensors`, `config.json`,
`preprocessor_config.json`). For the small model pack, fetch the four pinned snapshots. The converter reads
the ordered character dictionary from the recognizer's ONNX `inference.yml` and checks it against the pack catalog.

```sh
fetch_model() {
  PY="$L2/venv/bin/python" Tools/l3-spike/fetch.sh "PaddlePaddle/$1" "$L2/models/$1" "$2"
}
fetch_model PP-OCRv6_small_det_safetensors eae2ee920a39fb3087637d3dbb58df1896ec1f24
fetch_model PP-OCRv6_small_rec_safetensors fe049fb103f57443fe8840c54ed06b702f3c1de5
fetch_model PP-OCRv6_small_det_onnx 28fe5895c24fd108c19eb3e8479f4ab385fbfc62
fetch_model PP-OCRv6_small_rec_onnx b8f84f0b80c529de40b4fbb3544b84fa7233a513
```

The fetcher reuses files matching Hub metadata. Running it again upgrades older local folders with the checksums
needed for offline conversion. Keep `ppocr.sources.json` beside the converted files in OUT for assembly.

The corpus with ground truth and L1's output:

```sh
swift run -c release --package-path Tools/ocr-bench ocr-bench --engine l1 [--real DIR] --save $L2/corpus --json $L2/l1.json
```

## Runs

Run Python with `-I`, from outside the models folder:

```sh
P="$L2/venv/bin/python -I"; T=Tools/l2-spike
$P $T/run_ort.py $T $L2/models $L2/corpus $L2/l1.json out.json cpu small      # or coreml, or tiny
$P $T/convert_coreml.py $L2/models $L2/coreml                                 # fp16 ML programs
$P $T/run_coreml.py $T $L2/models $L2/coreml $L2/corpus out.json enum cpu_ne  # range|enum, all|cpu_ne|cpu
swiftc -O -o $L2/probe $T/probe.swift && $L2/probe $L2/coreml/det_small_enum.mlpackage $L2/compiled cpu_ne 1x3x736x1280
```

`DET_LIMIT=736` makes detection upscale the shorter side to 736, as transformers' preprocessor does
(the default here is 64, as PaddleX does for PP-OCRv5 and v6).
For `ppocr_pack.py assemble`, use `DET_LIMIT=736` and `range cpu_ne` for the reference run on the same cases,
and the default `ppocr_pack.py check` settings for the shipping score.

Append case prefixes to `run_coreml.py` to select a subset. The first supported case warms up the models.
The report lists skipped shapes and their case IDs under `skipped`. A selection with no runnable cases exits
with an error. Each conversion rebuilds both detector and recognizer variants. The native probe creates
the compiled directory on first use and reuses compiled models by package contents. Changing the weights
or model definition starts a cold run even if the package name stays the same. Its optional final
argument is the number of warm predictions (at least one, default 20).

## Notes

- L2 and L3 use the same `content-v2` metric from `Tools/ocr_metrics.py`. It counts grapheme clusters, retains
  supplementary Han characters and removes whole emoji sequences. Recompute both sides when comparing
  against historical runs. `run_ort.py` reports missing L1 measurements as unavailable.
- coremltools 9.0 is tested with torch 2.7 and fails on NumPy 2.5 when it folds a one-element cast;
  `convert_coreml.py` imports the shared workaround in `Tools/l3-spike/ctfix.py`.
- On macOS 27.2 beta, Core ML's GPU path asserts on these models (`shape for TensorData is not
  static`), with flexible and enumerated sizes alike: use `.cpuAndNeuralEngine` or `.cpuOnly`, never
  `.all`.
- The Neural Engine compiles every enumerated size when a model is first loaded (15 s for the
  detector's 24 sizes, 6 s for the recognizer's 11) and the system keeps the result for that compiled
  model's path: a second process loads in 40 ms. coremltools compiles to a new temporary path on each
  load, so its loads never hit that cache; `probe.swift` loads as the app would.
- The pipeline orders boxes top to bottom, left to right, so vertical Chinese comes out in reverse
  column order; its text is right.
