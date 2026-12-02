#!/usr/bin/env python3
"""Run and validate the Xcode-hosted Quick Access focus test bundle."""

from __future__ import annotations

import datetime
import json
import os
import re
import signal
import subprocess
import sys
from pathlib import Path
from typing import Any


ROOT = Path(__file__).resolve().parents[1]
TEST_SOURCE = ROOT / "Packages/OhMyShotKit/Tests/OMSUITests/QuickAccessFocusTests.swift"
RUNS_DIR = ROOT / "Packages/OhMyShotKit/.build/hosted-focus-runs"
RUN_TIMEOUT_SECONDS = 600
PER_TEST_TIMEOUT_SECONDS = 90
ESCAPE_TEST = "escapeFromQuickLookReturnsKeyCommandsToVisibleCardStack"


def test_names() -> list[str]:
    names: list[str] = []
    pending_test = False
    for line in TEST_SOURCE.read_text(encoding="utf-8").splitlines():
        stripped = line.strip()
        pending_test = pending_test or stripped.startswith("@Test")
        if not pending_test:
            continue
        match = re.search(r"\bfunc\s+([A-Za-z_]\w*)", stripped)
        if match:
            names.append(match.group(1))
            pending_test = False
    validate_test_names(names)
    return names


def validate_test_names(names: list[str]) -> None:
    if not names:
        raise ValueError(f"No @Test functions found in {TEST_SOURCE}")
    if len(names) != len(set(names)):
        raise ValueError("QuickAccessFocusTests contains duplicate test names")


def tail(path: Path, count: int = 60) -> str:
    return "\n".join(path.read_text(encoding="utf-8", errors="replace").splitlines()[-count:])


def stop_process_group(process: subprocess.Popen[bytes]) -> None:
    try:
        os.killpg(process.pid, signal.SIGTERM)
    except ProcessLookupError:
        return
    try:
        process.wait(timeout=10)
    except subprocess.TimeoutExpired:
        try:
            os.killpg(process.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
        process.wait()


def run_xcodebuild(log_path: Path, result_path: Path) -> int:
    command = [
        "xcodebuild",
        "test",
        "-project",
        "OhMyShot.xcodeproj",
        "-scheme",
        "QuickAccessFocus",
        "-destination",
        "platform=macOS",
        "-parallel-testing-enabled",
        "NO",
        "-test-timeouts-enabled",
        "YES",
        "-maximum-test-execution-time-allowance",
        str(PER_TEST_TIMEOUT_SECONDS),
        "-resultBundlePath",
        str(result_path),
    ]
    print("XCODEBUILD_COMMAND=" + " ".join(command))
    with log_path.open("w", encoding="utf-8") as log:
        try:
            process = subprocess.Popen(
                command,
                cwd=ROOT,
                stdout=log,
                stderr=subprocess.STDOUT,
                start_new_session=True,
            )
        except OSError as error:
            print(f"XCODEBUILD_START_FAILED: {error}", file=sys.stderr)
            return 127
        try:
            status = process.wait(timeout=RUN_TIMEOUT_SECONDS)
        except subprocess.TimeoutExpired:
            stop_process_group(process)
            print(
                f"XCODEBUILD_TIMEOUT after {RUN_TIMEOUT_SECONDS}s; log={log_path}; result={result_path}",
                file=sys.stderr,
            )
            print(tail(log_path), file=sys.stderr)
            return 124
    if status != 0:
        print(f"XCODEBUILD_FAILED exit={status}; log={log_path}; result={result_path}", file=sys.stderr)
        print(tail(log_path), file=sys.stderr)
    return status


def xcresult_json(action: str, result_path: Path) -> Any:
    command = [
        "xcrun",
        "xcresulttool",
        "get",
        "test-results",
        action,
        "--path",
        str(result_path),
        "--format",
        "json",
    ]
    completed = subprocess.run(command, cwd=ROOT, capture_output=True, text=True, timeout=60)
    if completed.returncode != 0:
        raise RuntimeError(
            f"{' '.join(command)} failed ({completed.returncode}): {completed.stderr.strip()}"
        )
    return json.loads(completed.stdout)


def result_status(value: Any) -> str:
    if isinstance(value, str):
        return value.casefold()
    if isinstance(value, dict):
        for key in ("result", "status", "value"):
            if key in value:
                return result_status(value[key])
    return ""


def child_nodes(value: Any) -> Any:
    return value.values() if isinstance(value, dict) else value if isinstance(value, list) else ()


def walk_nodes(root: Any) -> Any:
    pending = [root]
    while pending:
        node = pending.pop()
        yield node
        pending.extend(child_nodes(node))


def node_outcome(value: Any) -> tuple[str, str] | None:
    if not isinstance(value, dict):
        return None
    name = value.get("name") or value.get("testName") or value.get("nodeIdentifier")
    status = result_status(value.get("result", value.get("status", value.get("nodeResult"))))
    if not isinstance(name, str) or not status:
        return None
    return name, status


def test_outcomes(value: Any) -> list[tuple[str, str]]:
    outcomes = (node_outcome(node) for node in walk_nodes(value))
    return [outcome for outcome in outcomes if outcome is not None]


def source_names_error(names: list[str]) -> str | None:
    if not names:
        return "source test list is empty"
    if len(names) != len(set(names)):
        return "source test list contains duplicates"
    if ESCAPE_TEST not in names:
        return f"{ESCAPE_TEST} is absent from the source suite"
    return None


def summary_counts(summary: Any) -> dict[str, int] | None:
    if not isinstance(summary, dict):
        return None
    try:
        return {
            key: int(summary[key])
            for key in ("totalTestCount", "passedTests", "failedTests", "skippedTests")
        }
    except (KeyError, TypeError, ValueError):
        return None


def summary_error(summary: dict[str, Any], counts: dict[str, int], names: list[str]) -> str | None:
    result = summary.get("result")
    if not isinstance(result, str) or result.casefold() != "passed":
        return f"xcresult summary is not Passed: {summary!r}"
    if counts["totalTestCount"] != len(names):
        return f"expected {len(names)} tests, got {counts['totalTestCount']}"
    if any((
        counts["passedTests"] != len(names),
        counts["failedTests"] != 0,
        counts["skippedTests"] != 0,
    )):
        return f"incomplete or failing suite: {summary!r}"
    return None


def outcomes_error(tests: Any, names: list[str]) -> str | None:
    outcomes = test_outcomes(tests)
    for name in names:
        matches = [status for recorded_name, status in outcomes if name in recorded_name]
        if not matches:
            return f"missing final result for {name}"
        if any(status != "passed" for status in matches):
            return f"{name} outcomes={matches!r}"
    return None


def validate_report(summary: Any, tests: Any, names: list[str]) -> tuple[dict[str, int] | None, str | None]:
    error = source_names_error(names)
    if error:
        return None, error
    counts = summary_counts(summary)
    if counts is None:
        return None, f"unexpected xcresult summary: {summary!r}"
    error = summary_error(summary, counts, names)
    if error:
        return None, error
    error = outcomes_error(tests, names)
    return (None, error) if error else (counts, None)


def validate_result(result_path: Path, log_path: Path) -> int:
    try:
        names = test_names()
        summary = xcresult_json("summary", result_path)
        tests = xcresult_json("tests", result_path)
    except (OSError, ValueError, RuntimeError, json.JSONDecodeError, subprocess.TimeoutExpired) as error:
        print(f"RESULT_VALIDATION_FAILED: {error}; log={log_path}; result={result_path}", file=sys.stderr)
        print(tail(log_path), file=sys.stderr)
        return 1

    counts, error = validate_report(summary, tests, names)
    if error:
        print(f"RESULT_VALIDATION_FAILED: {error}; summary={summary!r}", file=sys.stderr)
        print(tail(log_path), file=sys.stderr)
        return 1
    assert counts is not None

    print(
        f"HOSTED_FOCUS_TESTS=PASS total={counts['totalTestCount']} passed={counts['passedTests']} "
        f"failed={counts['failedTests']} skipped={counts['skippedTests']}"
    )
    print(f"ESCAPE_TEST=PASS {ESCAPE_TEST}")
    print(f"XCODEBUILD_LOG={log_path}")
    print(f"XCODE_RESULT_BUNDLE={result_path}")
    return 0


def main() -> int:
    if not (ROOT / "OhMyShot.xcodeproj").exists():
        print("Missing OhMyShot.xcodeproj; run Scripts/bootstrap.sh first", file=sys.stderr)
        return 2

    try:
        names = test_names()
    except (OSError, ValueError) as error:
        print(f"TEST_SOURCE_INVALID: {error}", file=sys.stderr)
        return 2
    if ESCAPE_TEST not in names:
        print(f"TEST_SOURCE_INVALID: missing required {ESCAPE_TEST}", file=sys.stderr)
        return 2

    RUNS_DIR.mkdir(parents=True, exist_ok=True)
    run_id = datetime.datetime.now().strftime("%Y%m%d-%H%M%S-%f")
    result_path = RUNS_DIR / f"QuickAccessFocus-{run_id}.xcresult"
    log_path = RUNS_DIR / f"QuickAccessFocus-{run_id}.xcodebuild.log"
    status = run_xcodebuild(log_path, result_path)
    if status != 0:
        if result_path.exists():
            validate_result(result_path, log_path)
        return status if 0 < status < 256 else 1
    return validate_result(result_path, log_path)


if __name__ == "__main__":
    raise SystemExit(main())
