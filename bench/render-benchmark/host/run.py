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
TRANSFORM_MODES = ('Individual', 'Caller column', 'Worker column')
TRANSFORM_DENSITIES = (1, 13, 50, 100)
RIG_LOADS = ('Unrelated', 'Sparse', 'Last joint each', 'Half', 'Dense', 'All')
MORPH_COUNTS = (0, 1, 16, 128, 4096)
FAMILY_MODES = ('Independent', 'Producer chain', 'Shared overlay')
FAMILY_SHAPES = tuple((size, count, mode) for size in range(2) for count in (1, 2, 4, 8)
                      for mode in range(1 if count == 1 else len(FAMILY_MODES)))


def build(compiler, output, scenario):
    module = REPO / 'std/modules/prism'
    if scenario in ('handoff', 'family', 'transforms', 'deformation', 'morphs'):
        command = [str(compiler), 'build', '--artifact-kind', 'test']
    else:
        command = [str(compiler), 'test', '--engine', 'native', '--artifact-kind', 'executable']
    command.extend(['--module-file', str(module / 'module.swg'), '-bc', 'release',
                    '-n', 'prism-host-replay', '--out-dir', str(output)])
    sources = sorted((module / 'src').rglob('*.swg'))
    if scenario not in ('handoff', 'deformation', 'morphs'):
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


def family_samples(log):
    groups = {shape: {} for shape in FAMILY_SHAPES}
    frequency = 0
    workers = 0
    for line in log.read_text(encoding='utf-8').splitlines():
        if line.startswith('family clock '):
            _, _, clock, _, count = line.split()
            frequency, workers = int(clock), int(count)
        elif line.startswith('family '):
            count, size, mode, tick, elapsed, overlap, cull_wait, submit_gap, lists, heap, indexed = line.split()[1:]
            shape = int(size), int(count), int(mode)
            group = groups[shape]
            sample = int(tick)
            if sample in group or not 0 <= int(overlap) < int(count):
                raise ValueError(f'{log}: invalid view family sample at tick {tick}')
            group[sample] = (int(elapsed), int(overlap), float(cull_wait), float(submit_gap),
                             int(lists), int(heap), int(indexed))

    expected = set(range(100))
    if frequency <= 0 or any(samples.keys() != expected for samples in groups.values()):
        raise ValueError(f'{log}: missing clock frequency or view family samples')
    for (size, count, mode), samples in groups.items():
        independent = groups[size, count, 0]
        if any(sample[6] != independent[tick][6] for tick, sample in samples.items()):
            raise ValueError(f'{log}: {FAMILY_MODES[mode]} changed indexed work for {count} views')
    return frequency, groups, workers


def transform_samples(log):
    groups = {mode: {} for mode in range(len(TRANSFORM_MODES))}
    frequency = workers = 0
    for line in log.read_text(encoding='utf-8').splitlines():
        if line.startswith('dirty clock '):
            _, _, clock, _, count = line.split()
            frequency, workers = int(clock), int(count)
        elif line.startswith('dirty '):
            mode, tick, density, changed, revisions, simulation, commit, total, world, indexed, routes = line.split()[1:]
            mode, tick, density, changed, revisions = map(int, (mode, tick, density, changed, revisions))
            simulation, commit, total = map(int, (simulation, commit, total))
            group = groups[mode]
            if (tick in group or density != TRANSFORM_DENSITIES[tick // 8 % len(TRANSFORM_DENSITIES)]
                    or not 0 < changed <= 32768 or revisions != (1 if mode else changed)
                    or min(simulation, commit) <= 0 or simulation + commit > total):
                raise ValueError(f'{log}: invalid transform sample for mode {mode}, tick {tick}')
            group[tick] = ((density, changed, world, indexed, routes), (simulation, commit, total))

    expected = set(range(256))
    if frequency <= 0 or any(samples.keys() != expected for samples in groups.values()):
        raise ValueError(f'{log}: missing clock frequency or transform samples')
    for mode, samples in groups.items():
        if any(work != groups[0][tick][0] for tick, (work, _) in samples.items()):
            raise ValueError(f'{log}: {TRANSFORM_MODES[mode]} changed transform replay work')
    return frequency, groups, workers


def report_transforms(replays):
    counts = {workers for _, _, workers in replays}
    if len(counts) != 1:
        raise ValueError('worker count changed across replay rounds')
    print(f'{counts.pop()} runtime workers, {len(replays)} rounds. Median of run p50 / p99 in microseconds.')
    print('| Density | Journal entries | Mode | Simulation | Commit | Whole tick | Commit million edits/s |')
    print('| ---: | ---: | --- | ---: | ---: | ---: | ---: |')
    for density in TRANSFORM_DENSITIES:
        for mode, label in enumerate(TRANSFORM_MODES):
            runs = []
            for frequency, groups, _ in replays:
                runs.append([(work[1], tuple(value * 1_000_000 / frequency for value in elapsed))
                             for work, elapsed in groups[mode].values() if work[0] == density])
            entries = [changed for run in runs for changed, _ in run]
            columns = [duration_summary([[elapsed[metric] for _, elapsed in run] for run in runs], (0.5, 0.99))
                       for metric in range(3)]
            rate = median([median([changed / elapsed[1] for changed, elapsed in run]) for run in runs])
            print(f'| {density}% | {min(entries):,}–{max(entries):,} | {label} | ' + ' | '.join(columns) + f' | {rate:.2f} |')


def rig_samples(log):
    groups = {shape: {} for shape in range(2)}
    indices = {}
    frequency = workers = 0
    scale = None
    for line in log.read_text(encoding='utf-8').splitlines():
        if line.startswith('rig clock '):
            _, _, clock, _, count = line.split()
            frequency, workers = int(clock), int(count)
        elif line.startswith('rig index '):
            shape, skins, edges, stored, elapsed = map(int, line.split()[2:])
            indices[shape] = (skins, edges, stored, elapsed)
        elif line.startswith('rig scale '):
            scale = tuple(map(int, line.split()[2:]))
        elif line.startswith('rig tick '):
            shape, tick, load, refresh, total, journal, palette, bounds, routes = line.split()[2:]
            shape, tick, load, refresh, total, journal = map(int, (shape, tick, load, refresh, total, journal))
            if (tick in groups[shape] or load != tick // 4 % len(RIG_LOADS) or not 0 < refresh <= total
                    or (load == 0) != (journal == 0)):
                raise ValueError(f'{log}: invalid rig sample for shape {shape}, tick {tick}')
            groups[shape][tick] = ((refresh, total), (journal, palette, bounds, routes))

    expected = set(range(192))
    if (frequency <= 0 or scale is None or indices.keys() != groups.keys()
            or any(ticks.keys() != expected for ticks in groups.values())):
        raise ValueError(f'{log}: missing clock frequency, index sizes or rig samples')
    if any(groups[0][tick][1] != groups[1][tick][1] for tick in expected):
        raise ValueError(f'{log}: the rig layouts published different work')
    return frequency, groups, indices, scale, workers


def report_rigs(replays):
    counts = {workers for _, _, _, _, workers in replays}
    if len(counts) != 1:
        raise ValueError('worker count changed across replay rounds')
    print(f'{counts.pop()} runtime workers, {len(replays)} rounds. Median of run p50 / p99 in microseconds.')
    print('| Skin layout | Skins | Joint entries | Index bytes | Extract median (ms) |')
    print('| --- | ---: | ---: | ---: | ---: |')
    layouts = ('Unique', 'Shared')
    for shape, label in enumerate(layouts):
        skins, entries, stored, _ = replays[0][2][shape]
        extract = median([indices[shape][3] * 1000 / clock for clock, _, indices, _, _ in replays])
        print(f'| {label} | {skins:,} | {entries:,} | {stored:,} | {extract:.2f} |')
    entries, stored, _ = replays[0][3]
    extract = median([scale[2] * 1000 / clock for clock, _, _, scale, _ in replays])
    print(f'| 10,000 shared rigs | 1 | {entries:,} | {stored:,} | {extract:.2f} |')
    print('\n| Skin layout | Load | Refresh | Whole tick |')
    print('| --- | --- | ---: | ---: |')
    for shape, label in enumerate(layouts):
        for load, name in enumerate(RIG_LOADS):
            columns = []
            for metric in range(2):
                runs = [[timing[metric] * 1_000_000 / clock for tick, (timing, _) in groups[shape].items()
                         if tick // 4 % len(RIG_LOADS) == load] for clock, groups, _, _, _ in replays]
                columns.append(duration_summary(runs, (0.5, 0.99)))
            print(f'| {label} | {name} | ' + ' | '.join(columns) + ' |')


def morph_samples(log):
    groups = {mode: {} for mode in range(2)}
    frequency = 0
    for line in log.read_text(encoding='utf-8').splitlines():
        if line.startswith('morph clock '):
            frequency = int(line.split()[2])
        elif line.startswith('morph '):
            mode, tick, count, elapsed, journal, palette, bounds = map(int, line.split()[1:])
            if (tick in groups[mode] or count != MORPH_COUNTS[tick // 4 % len(MORPH_COUNTS)]
                    or elapsed <= 0 or (journal == 0) != (count == 0)):
                raise ValueError(f'{log}: invalid morph sample for mode {mode}, tick {tick}')
            groups[mode][tick] = (elapsed, (journal, palette, bounds))

    expected = set(range(160))
    if frequency <= 0 or any(ticks.keys() != expected for ticks in groups.values()):
        raise ValueError(f'{log}: missing clock frequency or morph samples')
    if any(groups[0][tick][1] != groups[1][tick][1] for tick in expected):
        raise ValueError(f'{log}: explicit morph selection published different work')
    return frequency, groups


def report_morphs(replays):
    print(f'{len(replays)} rounds. Median of run p50 / p99 in microseconds.')
    print('| Changed nodes | Automatic scan | Explicit list |')
    print('| ---: | ---: | ---: |')
    for load, count in enumerate(MORPH_COUNTS):
        columns = []
        for mode in range(2):
            runs = [[elapsed * 1_000_000 / clock for tick, (elapsed, _) in groups[mode].items()
                     if tick // 4 % len(MORPH_COUNTS) == load] for clock, groups in replays]
            columns.append(duration_summary(runs, (0.5, 0.99)))
        print(f'| {count:,} | ' + ' | '.join(columns) + ' |')


def duration_summary(runs, percentiles):
    ordered = [sorted(run) for run in runs]
    values = [median([median(run) if percentile == 0.5 else run[math.ceil(percentile * len(run)) - 1]
                      for run in ordered]) for percentile in percentiles]
    return ' / '.join(f'{value:.1f}' for value in values)


def report_family(replays):
    counts = {workers for _, _, workers in replays}
    if len(counts) != 1:
        raise ValueError('worker count changed across replay rounds')
    print(f'{counts.pop()} runtime workers, {len(replays)} rounds. Median of run p50 / p95 / p99 in microseconds.')
    print('| Layout | Viewport | Views | Mode | Batch | Cull to entry | Submit to next entry | Early culls | Lists | Peak heap KiB |')
    print('| --- | --- | ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: |')
    for shape in FAMILY_SHAPES:
        size, count, mode = shape
        layout = 'Fixed per view' if size else 'Fixed total'
        height = 128 if size else 128 // count
        runs = [list(groups[shape].values()) for _, groups, _ in replays]
        totals = [[row[0] * 1_000_000 / frequency for row in groups[shape].values()]
                  for frequency, groups, _ in replays]
        batch = duration_summary(totals, (0.5, 0.95, 0.99))
        waits, gaps, early = '—', '—', '—'
        if count > 1:
            waits = duration_summary([[row[2] for row in run] for run in runs], (0.5, 0.95, 0.99))
            gaps = duration_summary([[row[3] for row in run] for run in runs], (0.5, 0.95, 0.99))
            samples = sum(len(run) for run in runs)
            early = f'{100 * sum(row[1] for run in runs for row in run) / (samples * (count - 1)):.1f}%'
        lists = median([median([row[4] for row in run]) for run in runs])
        heap = max(row[5] for run in runs for row in run) // 1024
        print(f'| {layout} | 128 × {height} | {count} | {FAMILY_MODES[mode]} | {batch} | {waits} | {gaps} | {early} | {lists:g} | {heap} |')


def report(replays, modes=MODES, metrics=TIMINGS):
    print('| Mode | ' + ' | '.join(metrics) + ' |')
    print('| ' + ' | '.join(['---'] + ['---:'] * len(metrics)) + ' |')
    for mode, label in enumerate(modes):
        columns = []
        for metric in range(len(metrics)):
            timings = [[row[metric] * 1_000_000 / frequency for row in replay[mode].values()]
                       for frequency, replay in replays]
            columns.append(duration_summary(timings, (0.5, 0.99)))
        print(f'| {label} | ' + ' | '.join(columns) + ' |')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('compiler', type=Path)
    parser.add_argument('output', type=Path)
    parser.add_argument('--scenario', choices=('scheduling', 'cadence', 'handoff', 'family', 'transforms', 'deformation', 'morphs'), default='scheduling')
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
        elif args.scenario == 'family':
            replays.append(family_samples(log))
        elif args.scenario == 'transforms':
            replays.append(transform_samples(log))
        elif args.scenario == 'deformation':
            replays.append(rig_samples(log))
        elif args.scenario == 'morphs':
            replays.append(morph_samples(log))
        else:
            replay, workers = samples(log)
            replays.append(replay)
            counts.add(workers)

    if args.scenario == 'handoff':
        print(f'{len(replays)} rounds. Median of run p50 / p99 in microseconds.')
        report(replays, HANDOFF_MODES, HANDOFF_TIMINGS)
        return

    if args.scenario == 'family':
        report_family(replays)
        return
    if args.scenario == 'transforms':
        report_transforms(replays)
        return
    if args.scenario == 'deformation':
        report_rigs(replays)
        return
    if args.scenario == 'morphs':
        report_morphs(replays)
        return

    if len(counts) != 1:
        raise ValueError('worker count changed across replay rounds')
    print(f'{counts.pop()} runtime workers, {len(replays)} rounds. Median of run p50 / p99 in microseconds.')
    report(replays)


if __name__ == '__main__':
    main()
