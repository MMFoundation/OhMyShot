"""Strict, offline-testable readers for top, footprint, and persisted latency notices."""
import argparse
from datetime import datetime, timezone
import json
import math
import os
from pathlib import Path
import re
import subprocess
import sys
import time


def positive(value):
    number = int(value)
    if number < 1:
        raise argparse.ArgumentTypeError("expected a positive integer")
    return number


def read(*command, timeout=15):
    return subprocess.run(command, capture_output=True, text=True, check=True, timeout=timeout,
                          env={**os.environ, 'LC_ALL': 'C'}).stdout


def process(name, pid):
    if pid is None:
        matches = read('/usr/bin/pgrep', '-x', re.escape(name)).split()
        if len(matches) != 1:
            raise ValueError('expected one process, specify --pid to disambiguate')
        pid = positive(matches[0])
    started = read('/bin/ps', '-p', str(pid), '-o', 'lstart=').strip()
    command = read('/bin/ps', '-p', str(pid), '-o', 'comm=').strip()
    if not started or not command or (name and Path(command).name != name):
        raise ValueError('process is missing or has a different name')
    return pid, started, command


def top_samples(output, pid, seconds, elapsed):
    # Explicit delta mode. The first row is a baseline and every later IDLEW
    # value counts only that interval. Missing intervals cannot be averaged away.
    rows = []
    expecting = False
    for line in output.splitlines():
        columns = line.split()
        if not columns:
            continue
        if columns == ['PID', '%CPU', 'IDLEW']:
            if expecting:
                raise ValueError('missing process row')
            expecting = True
        elif expecting:
            if (len(columns) != 3 or columns[0] != str(pid) or
                    not re.fullmatch(r'[0-9]+(?:\.[0-9]+)?', columns[1]) or not columns[2].isdigit()):
                raise ValueError('wrong PID or malformed CPU/wakeups')
            rows.append((float(columns[1]), int(columns[2])))
            expecting = False
    if expecting or len(rows) != seconds + 1 or not math.isfinite(elapsed) or elapsed < seconds:
        raise ValueError(f'incomplete top sample ({len(rows) - 1}/{seconds} intervals, {elapsed:.3f} s)')
    intervals = rows[1:]
    cpu = [row[0] for row in intervals]
    wakes = sum(row[1] for row in intervals)
    return dict(intervals=seconds, elapsed_seconds=round(elapsed, 3), cpu_average_percent=sum(cpu) / seconds,
                cpu_peak_percent=max(cpu), idle_wakeups=wakes, wakeups_per_interval=wakes / len(intervals),
                samples=[dict(cpu_percent=c, idle_wakeups=w) for c, w in intervals])


def footprint(output, pid):
    pattern = rf'\[{pid}\]:[^\n]*?\bFootprint:\s*([\d,]+(?:\.\d+)?)\s*(bytes|[KMGT]i?B|B)\b'
    found = re.findall(pattern, output, re.IGNORECASE)
    if len(found) != 1:
        raise ValueError('missing or ambiguous footprint for sampled PID')
    number, unit = found[0]
    value = float(number.replace(',', ''))
    if value <= 0 or not math.isfinite(value):
        raise ValueError('invalid footprint')
    return f'{number} {unit}'


def sample_power(args):
    name = args.name or (None if args.pid else 'OhMyShot Dev')
    initial = process(name, args.pid)
    pid = initial[0]
    result = dict(pid=pid, process=Path(initial[2]).name, started_utc=datetime.now(timezone.utc).isoformat())
    if not args.memory_only:
        start = time.monotonic()
        raw = read('/usr/bin/top', '-l', str(args.seconds + 1), '-s', '1', '-c', 'd',
                   '-stats', 'pid,cpu,idlew', '-pid', str(pid), timeout=args.seconds + 30)
        result.update(top_samples(raw, pid, args.seconds, time.monotonic() - start))
    result['footprint'] = footprint(read('/usr/bin/footprint', str(pid)), pid)
    if initial != process(name, args.pid):
        raise ValueError('process changed during sampling')
    if args.json:
        print(json.dumps(result))
    else:
        print(f"{result['process']} (pid {pid})")
        if not args.memory_only:
            print("CPU            average {cpu_average_percent:.2f}%, peak {cpu_peak_percent:.1f}%".format(**result))
            print("Idle wakeups   {idle_wakeups} in {intervals} intervals "
                  "({wakeups_per_interval:.2f} per interval, {elapsed_seconds:.3f} s elapsed)".format(**result))
        print("Footprint      {footprint}".format(**result))


def main():
    cli = argparse.ArgumentParser(description=__doc__)
    commands = cli.add_subparsers(required=True)
    power = commands.add_parser('power')
    power.add_argument('seconds', nargs='?', type=positive, default=60)
    power.add_argument('name', nargs='?')
    power.add_argument('--memory-only', action='store_true')
    power.set_defaults(run=sample_power)
    latency = commands.add_parser('latency')
    latency.add_argument('name')
    latency.add_argument('window', nargs='?', default='10m')
    latency.add_argument('subsystem', nargs='?', default='io.github.fzlzjerry.ohmyshot.dev')
    latency.add_argument('--minimum', type=positive, default=1, help='minimum number of successful samples')
    latency.set_defaults(run=sample_latency)
    for command in [power, latency]:
        command.add_argument('--pid', type=positive)
        command.add_argument('--json', action='store_true')
    args = cli.parse_args()
    try:
        args.run(args)
    except (ValueError, OSError, subprocess.SubprocessError) as error:
        sys.exit(f'Invalid sample: {error}')


def duration(value):
    if not isinstance(value, str) or not re.fullmatch(r'\d+(?:\.\d+)?', value):
        raise ValueError('invalid duration')
    number = float(value)
    if not math.isfinite(number):
        raise ValueError('non-finite duration')
    return number


def percentiles(values):
    # Nearest rank, including the last observation for a very small sample.
    ordered = sorted(values)
    return dict(p50=ordered[math.ceil(.50 * len(ordered)) - 1],
                p95=ordered[math.ceil(.95 * len(ordered)) - 1], maximum=ordered[-1])


def latency_report(raw, name, subsystem, pid, minimum):
    records = json.loads(raw)
    if not isinstance(records, list):
        raise ValueError('expected a log show JSON array')
    samples = []
    processes = set()
    hotkey = name.startswith('hotkey.')
    fields = ['visible', 'frozen', 'ready'] if hotkey else ['elapsed']
    if hotkey and name.endswith('.live'):
        fields.remove('frozen')
    for record in records:
        if not isinstance(record, dict) or record.get('subsystem') != subsystem:
            raise ValueError('unexpected log record or subsystem')
        process_id = record.get('processID')
        if not isinstance(process_id, int) or process_id <= 0 or (pid and pid != process_id):
            raise ValueError('missing or unexpected process ID')
        processes.add(process_id)
        message = record.get('eventMessage', '')
        parts = message.split() if isinstance(message, str) else []
        if parts[:2] != ['latency', name]:
            raise ValueError('unexpected probe')
        if hotkey:
            if len(parts) != 6 or parts[2] not in ('success', 'cancelled', 'failed'):
                raise ValueError('malformed hotkey outcome')
            sample = dict(outcome=parts[2])
            for key, value in zip(['visible', 'frozen', 'ready'], parts[3:]):
                if value != '-':
                    sample[key] = duration(value)
            if sample['outcome'] == 'success':
                if set(sample) != {'outcome', *fields} or max(sample[k] for k in fields) > sample['ready']:
                    raise ValueError('incomplete or out-of-order hotkey sample')
        elif len(parts) == 4 and parts[3] == 'ms':
            sample = dict(outcome='success', elapsed=duration(parts[2]))
        else:
            raise ValueError('malformed latency notice')
        samples.append(sample)
    if not samples:
        raise ValueError(f'no "{name}" measurements found')
    if len(processes) != 1:
        raise ValueError('mixed processes, select a PID with --pid')
    successes = [sample for sample in samples if sample['outcome'] == 'success']
    failed = sum(sample['outcome'] == 'failed' for sample in samples)
    cancelled = len(samples) - len(successes) - failed
    if len(successes) < minimum:
        raise ValueError(f'{len(successes)}/{minimum} successes, {cancelled} cancelled, {failed} failed')
    return dict(name=name, subsystem=subsystem, pid=processes.pop(), attempts=len(samples), success=len(successes),
                cancelled=cancelled, failed=failed, failure_rate=failed / len(samples),
                milliseconds={key: percentiles([s[key] for s in successes]) for key in fields}, samples=samples)


def sample_latency(args):
    if not all(re.fullmatch(r'[a-zA-Z0-9_.-]+', text) for text in [args.name, args.subsystem]):
        raise ValueError('invalid probe name or subsystem')
    if not re.fullmatch(r'[1-9]\d*[smhd]|boot', args.window):
        raise ValueError('expected a positive window such as 10m')
    predicate = f'subsystem == "{args.subsystem}" AND eventMessage BEGINSWITH "latency {args.name} "'
    if args.pid:
        predicate += f' AND processIdentifier == {args.pid}'
    raw = read('/usr/bin/log', 'show', '--style', 'json', '--last', args.window, '--predicate', predicate, timeout=120)
    result = latency_report(raw, args.name, args.subsystem, args.pid, args.minimum)
    result['window'] = args.window
    if args.json:
        print(json.dumps(result))
    else:
        print("{name} (pid {pid}): n={success}/{attempts} cancelled={cancelled} failed={failed} failure={failure_rate:.1%}".format(**result))
        for key, stats in result['milliseconds'].items():
            print(f"{key}: " + "p50={p50:.1f} ms  p95={p95:.1f} ms  max={maximum:.1f} ms".format(**stats))


if __name__ == '__main__':
    main()
