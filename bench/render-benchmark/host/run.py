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
HANDOFF_MODES = ('Keep mirror', 'Replace mirror')
HANDOFF_TIMINGS = ('Receipt', 'Render submission', 'Presentation')


def build(compiler, output, scenario):
    module = REPO / 'std/modules/prism'
    if scenario == 'handoff':
        command = [str(compiler), 'build', '--artifact-kind', 'test']
    else:
        command = [str(compiler), 'test', '--engine', 'native', '--artifact-kind', 'executable']
    command.extend(['--module-file', str(module / 'module.swg'), '-bc', 'release',
                    '-n', 'prism-host-replay', '--out-dir', str(output)])
    sources = sorted((module / 'src').rglob('*.swg'))
    if scenario != 'handoff':
        sources.append(module / 'tests/helpers/recordingdevice.swg')
    sources.append(HERE / f'{scenario}.swg')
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
    timings = {mode: {tick: data[0] for tick, data in ticks.items()} for mode, ticks in by_mode.items()}
    return (frequency, timings), worker_counts[0]


def handoff_samples(log):
    by_mode = {mode: {} for mode in range(len(HANDOFF_MODES))}
    frequency = 0
    for line in log.read_text(encoding='utf-8').splitlines():
        if line.startswith('host clock '):
            frequency = int(line.split()[2])
        if line.startswith('handoff sample '):
            mode, tick, *values = map(int, line.split()[2:])
            mode_samples = by_mode[mode]
            if tick in mode_samples or len(values) != len(HANDOFF_TIMINGS) or min(values) < 0:
                raise ValueError(f'{log}: invalid handoff sample for mode {mode}, tick {tick}')
            mode_samples[tick] = tuple(values)

    expected = set(range(100))
    if frequency <= 0 or any(ticks.keys() != expected for ticks in by_mode.values()):
        raise ValueError(f'{log}: missing clock frequency or handoff samples')
    return frequency, by_mode


def report(replays, modes=MODES, metrics=TIMINGS):
    print('| Mode | ' + ' | '.join(metrics) + ' |')
    print('| ' + ' | '.join(['---'] + ['---:'] * len(metrics)) + ' |')
    for mode, label in enumerate(modes):
        columns = []
        for metric in range(len(metrics)):
            timings = [sorted(row[metric] * 1_000_000 / frequency for row in replay[mode].values())
                       for frequency, replay in replays]
            p50 = median([median(values) for values in timings])
            p99 = median([values[math.ceil(0.99 * len(values)) - 1] for values in timings])
            columns.append(f'{p50:.1f} / {p99:.1f}')
        print(f'| {label} | ' + ' | '.join(columns) + ' |')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('compiler', type=Path)
    parser.add_argument('output', type=Path)
    parser.add_argument('--scenario', choices=('scheduling', 'cadence', 'handoff'), default='scheduling')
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
    counts = set()
    for round_index in range(args.rounds):
        log = output / f'replay-{round_index + 1:02}.log'
        run_replay(artifact, log, args.workers, reverse=round_index % 2, trace_views=args.trace_views)
        if args.scenario == 'handoff':
            replays.append(handoff_samples(log))
        else:
            replay, workers = samples(log)
            replays.append(replay)
            counts.add(workers)

    if args.scenario == 'handoff':
        print(f'{len(replays)} rounds. Median of run p50 / p99 in microseconds.')
        report(replays, HANDOFF_MODES, HANDOFF_TIMINGS)
        return

    if len(counts) != 1:
        raise ValueError('worker count changed across replay rounds')
    print(f'{counts.pop()} runtime workers, {len(replays)} rounds. Median of run p50 / p99 in microseconds.')
    report(replays)


if __name__ == '__main__':
    main()
