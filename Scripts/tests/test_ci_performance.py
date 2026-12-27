import contextlib
import importlib.util
import io
import json
from pathlib import Path
import subprocess
from types import SimpleNamespace
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location('performance', ROOT / 'Scripts/performance.py')
perf = importlib.util.module_from_spec(spec)
spec.loader.exec_module(perf)

HEADER = 'PID    %CPU IDLEW\n'
TOP = ''.join(HEADER + row + '\n' for row in ['123 12.5 100', '123 0.0 2', '123 0.4 1'])
FOOTPRINT = 'Example App [123]: 64-bit    Footprint: 15.4 MB (16384 bytes per page)'
IDENTITY = (123, 'Sun Dec 20 11:48:14 2026', '/tmp/Example App')


class PowerChecks(unittest.TestCase):
    def test_baseline_is_discarded_and_per_interval_wakeups_are_added(self):
        report = perf.top_samples(TOP, 123, 2, 2.05)
        self.assertEqual(report['cpu_average_percent'], .2)
        self.assertEqual(report['idle_wakeups'], 3)
        self.assertEqual(report['wakeups_per_interval'], 1.5)
        self.assertEqual(perf.footprint(FOOTPRINT, 123), '15.4 MB')
        self.assertEqual(perf.footprint(FOOTPRINT.replace('15.4 MB', '984 KB'), 123), '984 KB')

    def test_delayed_samples_report_intervals_separately_from_elapsed_time(self):
        for as_json in (False, True):
            args = SimpleNamespace(seconds=2, name='Example App', pid=123, memory_only=False, json=as_json)
            output = io.StringIO()
            with patch.object(perf, 'process', return_value=IDENTITY), patch.object(perf, 'read', side_effect=[TOP, FOOTPRINT]), \
                    patch.object(perf.time, 'monotonic', side_effect=[9, 13.5]), contextlib.redirect_stdout(output):
                perf.sample_power(args)
            if as_json:
                report = json.loads(output.getvalue())
                self.assertEqual(report['elapsed_seconds'], 4.5)
                self.assertEqual(report['wakeups_per_interval'], 1.5)
                self.assertNotIn('wakeups_per_second', report)
            else:
                self.assertIn('3 in 2 intervals (1.50 per interval, 4.500 s elapsed)', output.getvalue())

    def test_truncated_early_and_malformed_samples_fail(self):
        for text, elapsed in [(TOP, 1.2), (TOP.rsplit(HEADER, 1)[0], 2.1),
                              (TOP.replace('123 0.0 2', ''), 2.2), (TOP.replace('123 0.0', '321 0.0'), 2.2),
                              (TOP.replace('123 0.0 2', '123 - 2'), 2.2), (TOP.replace('0.4 1', '0.4 -1'), 2.2)]:
            with self.subTest(text=text, elapsed=elapsed), self.assertRaises(ValueError):
                perf.top_samples(text, 123, 2, elapsed)
        for text in ['', 'Footprint: 12 MB', FOOTPRINT.replace('123', '456'), FOOTPRINT.replace('15.4 MB', '0 KB')]:
            with self.subTest(text=text), self.assertRaises(ValueError):
                perf.footprint(text, 123)

    def test_pid_reuse_and_missing_footprint_never_print_partial_results(self):
        args = SimpleNamespace(seconds=2, name='Example App', pid=123, memory_only=False, json=True)
        for end, memory in [((123, 'later', IDENTITY[2]), FOOTPRINT), ((124, *IDENTITY[1:]), FOOTPRINT),
                            (IDENTITY, ''), (IDENTITY, subprocess.CalledProcessError(1, 'footprint'))]:
            output = io.StringIO()
            with self.subTest(end=end, memory=memory), patch.object(perf, 'process', side_effect=[IDENTITY, end]), \
                    patch.object(perf, 'read', side_effect=[TOP, memory]), \
                    patch.object(perf.time, 'monotonic', side_effect=[9, 11.1]), contextlib.redirect_stdout(output):
                with self.assertRaises((ValueError, subprocess.CalledProcessError)):
                    perf.sample_power(args)
                self.assertEqual(output.getvalue(), '')

    def test_pid_and_name_must_agree_and_ambiguous_names_require_a_pid(self):
        with patch.object(perf, 'read', return_value='100\n101\n'), self.assertRaises(ValueError):
            perf.process('Example App', None)
        with patch.object(perf, 'read', side_effect=['date', '/tmp/App2']), self.assertRaises(ValueError):
            perf.process('Example App', 123)


class LatencyChecks(unittest.TestCase):
    def report(self, lines, name='hotkey.area.frozen', minimum=1, pid=None):
        raw = json.dumps([{'eventMessage': f'latency {name} {line}', 'subsystem': 'test', 'processID': process}
                          for line, process in lines])
        return perf.latency_report(raw, name, 'test', pid, minimum)

    def test_known_intervals_are_separate_from_cancelled_and_failed_attempts(self):
        report = self.report([('success 11 87 125', 3), ('cancelled 13 - -', 3), ('failed - - -', 3)])
        self.assertEqual([report[k] for k in ('attempts', 'success', 'cancelled', 'failed')], [3, 1, 1, 1])
        self.assertEqual(report['milliseconds']['ready']['p95'], 125)
        self.assertEqual(report['milliseconds']['frozen']['p95'], 87)
        self.assertEqual(report['milliseconds']['visible']['p95'], 11)
        self.assertEqual(report['failure_rate'], 1 / 3)

    def test_live_selection_and_legacy_probes_use_only_available_milestones(self):
        report = self.report([('success 12 - 24', 3)], 'hotkey.allInOne.live')
        self.assertEqual(set(report['milliseconds']), {'visible', 'ready'})
        report = self.report([(f'{index}.00 ms', 3) for index in range(1, 51)], 'ocr.recognize')
        self.assertEqual(report['milliseconds']['elapsed'], {'p50': 25, 'p95': 48, 'maximum': 50})

    def test_no_percentile_for_bad_incomplete_or_mixed_runs(self):
        good = 'success 10 20 30'
        for lines in [[], [('failed - - -', 4)], [(good, 3), (good, 4)], [('success 10 - 20', 3)],
                      [('success 10 20 9', 3)], [('success 10 nan 24', 3)], [('redacted', 3)]]:
            with self.subTest(lines=lines), self.assertRaises(ValueError):
                self.report(lines)
        with self.assertRaises(ValueError):
            self.report([(good, 3)], minimum=50)
        with self.assertRaises(ValueError):
            self.report([(good, 3)], pid=4)

    def test_untrusted_predicate_text_is_rejected_before_the_log_is_read(self):
        args = SimpleNamespace(name='other"', subsystem='test', pid=None, window='10m', minimum=1, json=False)
        with patch.object(perf, 'read') as read, self.assertRaises(ValueError):
            perf.sample_latency(args)
        read.assert_not_called()
