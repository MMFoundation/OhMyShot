import argparse
import re
from pathlib import Path

DIAGNOSTIC = re.compile(
    r"^(?P<path>.+\.(?:swift|m|mm|c|cc|cpp|h|hpp|metal)):(?P<line>\d+):(?P<column>\d+): error: (?P<message>.*)$"
)
ANSI_ESCAPE = re.compile(r"\x1b\[[0-?]*[ -/]*[@-~]")
GENERATED_DIRECTORIES = {".build", "build", "DerivedData"}


def repository_source_path(raw_path: str, root: Path) -> Path | None:
    source_path = Path(raw_path)
    if not source_path.is_absolute():
        source_path = root / source_path
    try:
        relative_path = source_path.resolve().relative_to(root)
    except ValueError:
        return None
    if any(part in GENERATED_DIRECTORIES for part in relative_path.parts):
        return None
    return relative_path


def source_diagnostics(log_path: Path, repository_root: Path) -> list[str]:
    root = repository_root.resolve()
    if not log_path.is_file():
        return []

    diagnostics = []
    with log_path.open(encoding="utf-8", errors="replace") as log:
        for raw_line in log:
            line = ANSI_ESCAPE.sub("", raw_line.rstrip("\r\n"))
            match = DIAGNOSTIC.match(line)
            if not match:
                continue

            relative_path = repository_source_path(match.group("path"), root)
            if relative_path is None:
                continue

            message = match.group("message").strip()
            if not message:
                continue
            diagnostic = (
                f"{relative_path.as_posix()}:{match.group('line')}:{match.group('column')}: error: {message}"
            )
            if diagnostic not in diagnostics:
                diagnostics.append(diagnostic)
    return diagnostics


def main(argv=None) -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("log_path", type=Path)
    parser.add_argument("--root", type=Path, default=Path(__file__).resolve().parents[1])
    args = parser.parse_args(argv)

    diagnostics = source_diagnostics(args.log_path, args.root)
    if diagnostics:
        for diagnostic in diagnostics:
            print(diagnostic)
    else:
        print("No repository source-located compiler diagnostics.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
