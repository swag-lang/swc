#!/usr/bin/env python3
"""Replay Prism host scheduling and compare the same work in each mode."""

import argparse
import math
import os
from pathlib import Path
from statistics import median
import subprocess

HERE = Path(__file__).resolve().parent
REPO = HERE.parents[2]
MODES = ('standalone', 'shared-1', 'shared-2', 'shared-auto', 'shared-background')
TIMINGS = ('animation delay', 'physics delay', 'simulation', 'render tail', 'whole tick')


def build(compiler, output, scenario):
    module = REPO / 'std/modules/prism'
    command = [
        str(compiler), 'test', '--module-file', str(module / 'module.swg'),
        '-bc', 'release', '--engine', 'native', '--artifact-kind', 'executable',
        '-n', 'prism-host-replay', '--out-dir', str(output),
    ]
    sources = sorted((module / 'src').rglob('*.swg'))
    sources += [module / 'tests/helpers/recordingdevice.swg', HERE / f'{scenario}.swg']
    for path in sources:
        command.extend(('--file', str(path)))
    with (output / 'build.log').open('w', encoding='utf-8') as log:
        builds = subprocess.run(command, cwd=REPO, stdout=log, stderr=subprocess.STDOUT)
    if builds.returncode:
        raise SystemExit(f'Build failed. See {output / "build.log"}')
    return output / ('prism-host-replay.test.exe' if os.name == 'nt' else 'prism-host-replay.test')


def run_replay(artifact, log, workers, reverse=False, trace_views=False):
    env = dict(os.environ, SWAG_RUNTIME_THREADS=str(workers), PRISM_HOST_REPLAY_REVERSE=str(int(reverse)),
               PRISM_HOST_TRACE_VIEWS=str(int(trace_views)))
    with log.open('w', encoding='utf-8') as stream:
        subprocess.run([str(artifact), 'swag.test'], cwd=log.parent, env=env, stdout=stream,
                       stderr=subprocess.STDOUT, timeout=120, check=True)


def samples(log):
    by_mode = {mode: {} for mode in range(len(MODES))}
    frequency = 0
    worker_counts = {}
    for line in log.read_text(encoding='utf-8').splitlines():
        if line.startswith('host clock '):
            frequency = int(line.split()[2])
        if line.startswith('host mode '):
            _, _, mode, _, _, workers = line.split()
            worker_counts[int(mode)] = int(workers)
        if line.startswith('host sample '):
            mode, tick, *values = line.split()[2:]
            by_mode[int(mode)][int(tick)] = (tuple(map(int, values[:5])), tuple(values[5:]))

    if frequency <= 0:
        raise ValueError(f'{log}: missing clock frequency')
    if worker_counts.keys() != by_mode.keys() or len(set(worker_counts.values())) != 1:
        raise ValueError(f'{log}: the replay modes did not share one worker count')
    expected = set(range(32, 176))
    reference = {tick: data[1] for tick, data in by_mode[0].items()}
    for mode, ticks in by_mode.items():
        if ticks.keys() != expected:
            raise ValueError(f'{log}: incomplete tick coverage for {MODES[mode]}')
        for tick, (_, work) in ticks.items():
            # The tuner may split command lists differently. The work within them must agree.
            if work[:1] + work[2:] != reference[tick][:1] + reference[tick][2:]:
                raise ValueError(f'{log}: {MODES[mode]} changed replay work at tick {tick}')
    return frequency, by_mode, worker_counts[0]


def report(replays):
    print('| Mode | ' + ' | '.join(TIMINGS) + ' |')
    print('| ' + ' | '.join(['---'] + ['---:'] * len(TIMINGS)) + ' |')
    for mode, label in enumerate(MODES):
        columns = []
        for metric in range(len(TIMINGS)):
            timings = [sorted(row[0][metric] * 1_000_000 / frequency for row in replay[mode].values())
                       for frequency, replay, _ in replays]
            p50 = median([median(values) for values in timings])
            p99 = median([values[math.ceil(0.99 * len(values)) - 1] for values in timings])
            columns.append(f'{p50:.1f} / {p99:.1f}')
        print(f'| {label} | ' + ' | '.join(columns) + ' |')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('compiler', type=Path)
    parser.add_argument('output', type=Path)
    parser.add_argument('--scenario', choices=('scheduling', 'cadence'), default='scheduling')
    parser.add_argument('--rounds', type=int, default=8)
    parser.add_argument('--trace-views', action='store_true', help='record view stages in scheduling replay logs')
    parser.add_argument('--workers', type=int, default=3, help='runtime pool worker ceiling')
    args = parser.parse_args()
    if args.rounds < 1 or args.workers < 1:
        parser.error('rounds and workers must be positive')
    if args.trace_views and args.scenario != 'scheduling':
        parser.error('--trace-views requires the scheduling scenario')
    output = args.output.resolve()
    output.mkdir(parents=True, exist_ok=True)
    artifact = build(args.compiler.resolve(), output, args.scenario)

    if args.scenario == 'cadence':
        log = output / 'cadence.log'
        run_replay(artifact, log, args.workers)
        for line in log.read_text(encoding='utf-8').splitlines():
            if line.startswith('| '):
                print(line)
        return

    replays = []
    for round_index in range(args.rounds):
        log = output / f'replay-{round_index + 1:02}.log'
        run_replay(artifact, log, args.workers, reverse=round_index % 2, trace_views=args.trace_views)
        replays.append(samples(log))

    counts = {workers for _, _, workers in replays}
    if len(counts) != 1:
        raise ValueError('worker count changed across replay rounds')
    print(f'{counts.pop()} runtime workers, {len(replays)} rounds. Median of run p50 / p99 in microseconds.')
    report(replays)


if __name__ == '__main__':
    main()
