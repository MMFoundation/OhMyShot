"""Run one model's benchmarks and publish the new readings and scores together."""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile

TOOLS = Path(__file__).resolve().parent
sys.path.insert(0, str(TOOLS))
from model_sources import publish


def benchmark(root, kind, name):
    if kind not in ("vlm", "uocr") or not name or Path(name).name != name or name == "..":
        raise SystemExit("Expected a model folder name")
    vlm = kind == "vlm"
    if vlm and not name.startswith(("paddle", "glm")):
        raise SystemExit(f"No text prompt for {name}")
    model = root / ("mlx" if vlm else "models") / name
    corpus = root / "corpus"
    bench, tables, screens = corpus / "bench", corpus / "tables", corpus / "screens"
    jobs = {
        "text": (bench, sorted(p for p in bench.glob("*.png") if not p.name.startswith("table-"))),
        "table": (tables, sorted(tables.glob("*.png"))),
    }
    if not vlm:
        jobs["screen"] = screens, sorted(screens.glob("*.png"))
        jobs["tall"] = bench, [bench / "tall-page.png"]
    jobs["formula"] = corpus, sorted(corpus.glob("f*_*.png"))
    for task, (folder, pictures) in jobs.items():
        if not pictures or not all(p.is_file() for p in pictures):
            raise SystemExit(f"Missing {task} pictures in {folder}")

    destination = root / "out" / kind / name
    destination.mkdir(parents=True, exist_ok=True)
    prompts = {"text": "OCR:" if name.startswith("paddle") else "Text Recognition:",
               "table": "Table Recognition:", "formula": "Formula Recognition:"}
    with tempfile.TemporaryDirectory(dir=destination) as stage:
        stage = Path(stage)
        for task, (_, pictures) in jobs.items():
            output = stage / f"{task}.json"
            command = [root / "energy", "--", sys.executable, "-I", TOOLS / f"{kind}_mlx.py", model]
            if vlm:
                command.append(prompts[task])
            command.append(output)
            if task == "tall":
                command.extend(["--bands", "1128"])
            run = subprocess.run([*command, *pictures], capture_output=True, text=True)
            energy = []
            for line in run.stderr.splitlines():
                if line.startswith("[energy]"):
                    energy.append(line)
                else:
                    print(line, file=sys.stderr)
            run.check_returncode()
            summary = [line for line in run.stdout.splitlines() if line.startswith("[")]
            readings = json.loads(output.read_text()) if output.is_file() else None
            if not summary or not energy or not isinstance(readings, dict) or readings.keys() != {p.stem for p in pictures}:
                raise SystemExit(f"Incomplete {task} benchmark for {name}")
            (stage / f"{task}.summary").write_text("\n".join(summary) + "\n")
            (stage / f"{task}.energy").write_text("\n".join(energy) + "\n")
            if not vlm:
                (stage / f"{task}.log").write_text(run.stdout)

        report = []
        for task, (folder, _) in jobs.items():
            report.append((stage / f"{task}.summary").read_text())
            if task != "tall":
                report.append((stage / f"{task}.energy").read_text())
            scorer = [TOOLS / "screen_score.py"] if task == "screen" else [TOOLS / "vlm_score.py", "text" if task == "tall" else task]
            result = subprocess.run([sys.executable, "-I", *scorer, folder, stage / f"{task}.json"],
                                    stdout=subprocess.PIPE, text=True, check=True)
            if not result.stdout.strip():
                raise SystemExit(f"No {task} score for {name}")
            report.append(result.stdout if task == "formula" else result.stdout.splitlines()[-1] + "\n")
        files = list(stage.iterdir())
        report_file = stage / "report.txt"
        text = "".join(report)
        report_file.write_text(text)
        publish([(p, destination / p.name) for p in [*files, report_file]])
        print(text, end="")


if __name__ == "__main__":
    benchmark(Path(os.environ["L3"]).resolve(), *sys.argv[1:])
