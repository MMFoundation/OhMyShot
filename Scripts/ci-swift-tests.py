"""Run the macOS suites that need no capture permission, live hardware or external service."""
import argparse
from collections import Counter
from pathlib import Path
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[1]
SUITES = (
    'ActiveResourcesTests', 'DisplayLayoutTests', 'CardCloseScheduleTests', 'RememberedAreaTests',
    'CaptureRevisionTests', 'ReplayDisplaySelectionTests', 'AutomationURLParserTests',
    'AutomationRegionTests', 'HotkeyLatencyTests', 'HistoryImageBatchTests',
    'CaptionSettingsTests', 'CaptureLoupeSizeSettingTests',
    # These run with synthetic callbacks, samples and timestamps. No screen or microphone access.
    'OMSRecordingTests.CaptionPausesTests', 'OMSCaptureTests.ScreenshotRequestTests',
)


LIVE_SUITES = (
    'LiveFormatTests', 'LiveDeskTests', 'LiveProfileTests', 'LiveTimelineTests', 'LiveMixerTests', 'LiveEffectsTests',
    'LiveInputPrivacyTests', 'LiveInputSnapshotTests', 'LiveInputLifecycleTests', 'LiveInputAudioTests',
    'LiveInputConcurrencyTests', 'LiveMuteBoundaryTests', 'LiveProfileAdviceTests',
    # Local TCP test peers and synthetic packets need neither an encoder nor external network access.
    'LivePublishTransportTests', 'LivePublisherLifecycleTests', 'LivePublisherTests',
    'RTMPWireTests', 'RTMPCreditTests', 'RTMPFlowTests', 'RTMPMediaRecoveryTests', 'RTMPSessionTests',
)


def verify(report, suites=SUITES, module='OMSCoreTests'):
    counts = Counter()
    for node in ET.parse(report).iter():
        if node.tag == 'testsuite' and any(int(node.get(key, 0)) for key in ('failures', 'errors', 'skipped')):
            raise ValueError('a Swift suite failed or skipped tests')
        if node.tag in ('failure', 'error', 'skipped'):
            raise ValueError(f'unexpected {node.tag} in Swift tests')
        if node.tag != 'testcase':
            continue
        suite = node.get('classname', '').removeprefix(module + '.')
        if suite not in suites or not node.get('name'):
            raise ValueError(f'unexpected test case: {node.attrib}')
        counts[suite] += 1
    missing = set(suites) - counts.keys()
    if missing:
        raise ValueError('required suites did not run: ' + ', '.join(sorted(missing)))
    return counts


def run_package(package, suites, module, skip_build):
    with tempfile.TemporaryDirectory(prefix='ohmyshot-ci-') as directory:
        report = Path(directory) / 'results.xml'
        command = ['swift', 'test', '--package-path', f'Packages/{package}', '--disable-automatic-resolution',
                   '--filter', '|'.join(suites), '--xunit-output', str(report)]
        if skip_build:
            command.append('--skip-build')
        subprocess.run(command, cwd=ROOT, check=True, timeout=24 * 60)
        # SwiftPM may give XCTest the requested path and Swift Testing a sibling file.
        swift_testing = report.with_name('results-swift-testing.xml')
        counts = verify(swift_testing if swift_testing.exists() else report, suites, module)
        print(f'Passed {sum(counts.values())} tests across {len(counts)} required suites.')
        for suite in suites:
            print(f'  {suite}: {counts[suite]}')


def run(skip_build=False):
    run_package('OhMyShotKit', SUITES, 'OMSCoreTests', skip_build)
    run_package('OhMyShotLive', LIVE_SUITES, 'OMSLiveTests', skip_build)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--skip-build', action='store_true', help='Use locally built tests. CI always builds.')
    try:
        run(parser.parse_args().skip_build)
    except (OSError, subprocess.SubprocessError, ET.ParseError, ValueError) as error:
        sys.exit(f'Swift test check failed: {error}')
