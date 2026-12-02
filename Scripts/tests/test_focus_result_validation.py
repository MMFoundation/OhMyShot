from __future__ import annotations

import sys
import unittest
from pathlib import Path
from typing import Any


sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from run_focus_tests import ESCAPE_TEST, validate_report


class FocusResultValidationTests(unittest.TestCase):
    names = ["quickLookOpeningVisibilityCyclePreservesSessionUntilFinished", ESCAPE_TEST]

    def summary(self, **overrides: Any) -> dict[str, Any]:
        result = {
            "result": "Passed",
            "totalTestCount": 2,
            "passedTests": 2,
            "failedTests": 0,
            "skippedTests": 0,
        }
        result.update(overrides)
        return result

    def nodes_for_tests(self, escape_result: str | None = "Passed") -> dict[str, Any]:
        nodes = [
            {"nodeType": "Test Case", "name": f"QuickAccessFocusTests/{self.names[0]}()", "result": "Passed"}
        ]
        if escape_result is not None:
            nodes.append(
                {"nodeType": "Test Case", "name": f"QuickAccessFocusTests/{ESCAPE_TEST}()", "result": escape_result}
            )
        return {"testNodes": nodes}

    def test_complete_report_requires_every_test_and_escape_verdict(self) -> None:
        counts, error = validate_report(self.summary(), self.nodes_for_tests(), self.names)

        self.assertIsNone(error)
        self.assertEqual(counts["totalTestCount"], 2)

    def test_zero_test_result_fails(self) -> None:
        counts, error = validate_report(
            self.summary(totalTestCount=0, passedTests=0), {"testNodes": []}, self.names
        )

        self.assertIsNone(counts)
        self.assertIn("expected 2 tests, got 0", error)

    def test_early_exit_with_partial_test_count_fails(self) -> None:
        counts, error = validate_report(
            self.summary(totalTestCount=1, passedTests=1), self.nodes_for_tests(escape_result=None), self.names
        )

        self.assertIsNone(counts)
        self.assertIn("expected 2 tests, got 1", error)

    def test_missing_escape_result_fails(self) -> None:
        counts, error = validate_report(self.summary(), self.nodes_for_tests(escape_result=None), self.names)

        self.assertIsNone(counts)
        self.assertIn(f"missing final result for {ESCAPE_TEST}", error)

    def test_skipped_escape_fails(self) -> None:
        summary = self.summary(passedTests=1, skippedTests=1)
        counts, error = validate_report(summary, self.nodes_for_tests(escape_result="Skipped"), self.names)

        self.assertIsNone(counts)
        self.assertIn("incomplete or failing suite", error)


if __name__ == "__main__":
    unittest.main()
