import importlib.util
from io import StringIO
from pathlib import Path
import subprocess
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location('ci_swift', ROOT / 'Scripts/ci-swift-tests.py')
ci = importlib.util.module_from_spec(spec)
spec.loader.exec_module(ci)


class SwiftSuiteChecks(unittest.TestCase):
    def report(self, suites, status=''):
        names = (suite if '.' in suite else f'OMSCoreTests.{suite}' for suite in suites)
        cases = [f'<testcase classname="{name}" name="example()">{status}</testcase>' for name in names]
        return StringIO('<testsuites><testsuite>' + ''.join(cases) + '</testsuite></testsuites>')

    def test_every_configured_suite_must_execute(self):
        counts = ci.verify(self.report(ci.SUITES))
        self.assertEqual(len(counts), len(ci.SUITES))
        for required in ('ActiveResourcesTests', 'DisplayLayoutTests', 'CardCloseScheduleTests',
                         'CaptionSettingsTests', 'CaptureLoupeSizeSettingTests', 'OMSRecordingTests.CaptionPausesTests',
                         'OMSCaptureTests.ScreenshotRequestTests'):
            self.assertGreater(counts[required], 0)

    def test_live_checks_require_the_live_module_and_every_selected_suite(self):
        report = self.report(ci.LIVE_SUITES).getvalue().replace('OMSCoreTests.', 'OMSLiveTests.')
        counts = ci.verify(StringIO(report), ci.LIVE_SUITES, 'OMSLiveTests')
        self.assertEqual(set(counts), set(ci.LIVE_SUITES))
        for required in ('LiveInputConcurrencyTests', 'LiveMuteBoundaryTests', 'LivePublisherLifecycleTests',
                         'LivePublisherTests', 'RTMPMediaRecoveryTests', 'RTMPCreditTests', 'RTMPSessionTests'):
            self.assertGreater(counts[required], 0)
        with self.assertRaises(ValueError):
            ci.verify(StringIO(report), ci.LIVE_SUITES)
        with patch.object(ci, 'run_package') as run:
            ci.run(True)
        self.assertEqual([c.args[0] for c in run.call_args_list], ['OhMyShotKit', 'OhMyShotLive'])

    def test_zero_cases_missing_or_unexpected_suite_fails(self):
        for suites in [(), ci.SUITES[1:], (*ci.SUITES, 'OtherTests')]:
            with self.subTest(suites=suites), self.assertRaises(ValueError):
                ci.verify(self.report(suites))

    def test_failed_or_skipped_tests_do_not_count_as_success(self):
        for status in ['<failure/>', '<error/>', '<skipped/>']:
            with self.subTest(status=status), self.assertRaises(ValueError):
                ci.verify(self.report(ci.SUITES, status))

    def test_timeout_and_failed_process_propagate(self):
        for error in (subprocess.TimeoutExpired('swift', 2), subprocess.CalledProcessError(1, 'swift')):
            with patch.object(ci.subprocess, 'run', side_effect=error) as command, self.assertRaises(type(error)):
                ci.run()
            self.assertTrue(command.call_args.kwargs['check'])
            self.assertLess(command.call_args.kwargs['timeout'], 25 * 60)
            self.assertNotIn('--skip-build', command.call_args.args[0])
