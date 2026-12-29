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
CHANGING_ALLOWANCE_MODES = (*MODES, 'shared-changing')
ALLOWANCE_ORDER = (1, 2, 0)
ALLOWANCE_TICKS = 5
TIMINGS = ('animation delay', 'physics delay', 'simulation', 'render tail', 'whole tick')
NATIVE_BASE_TIMINGS = ('recording scope end', 'tickets observed')
NATIVE_TIMINGS = {
    2: NATIVE_BASE_TIMINGS,
    3: ('last list recorded', *NATIVE_BASE_TIMINGS),
    5: ('last list recorded', 'recording scope end', 'last submit scope end', 'graph join', 'tickets observed'),
}
PARTITIONS = 8
PARTITION_TIMINGS = ('Animation dispatch', 'Physics dispatch', 'Animation work', 'Physics work')
RECORDING_VIEWS = ('Main', 'Map')
MAP_INTERVAL = 6
HANDOFF_MODES = ('Keep mirror', 'Replace mirror')
HANDOFF_TIMINGS = ('Receipt', 'Render submission', 'Presentation')
SPARSE_SLOTS = (131_072, 1_000_000)
SPARSE_MIRRORS = (1, 2, 4)
SPARSE_LIVE = 128
SPARSE_EDITS = (1, SPARSE_LIVE)
SPARSE_READER_PERIODS = (1, 2, 4, 8)
SPARSE_CADENCE_TICKS = range(9, 137)
TRANSFORM_MODES = ('Individual', 'Caller column', 'Worker column')
TRANSFORM_DENSITIES = (1, 13, 50, 100)
RIG_LOADS = ('Unrelated', 'Sparse', 'Last joint each', 'Half', 'Dense', 'All')
MORPH_COUNTS = (0, 1, 16, 128, 4096)
PREFIX_MODES = ('Graphics join', 'Graphics early', 'Queue join', 'Queue early',
                'Graphics prefix first', 'Queue prefix first')
ENCODING_MODES = ('Serial', 'Threshold 1,024', 'Parallel')
ENCODING_SHAPES = tuple((lists, commands, mode) for lists in (1, 4, 16)
                        for commands in (1023, 1024, 1025, 8192) for mode in range(len(ENCODING_MODES)))
FAMILY_MODES = ('Independent', 'Producer chain', 'Shared overlay', 'Reversed independent')
FAMILY_SHAPES = tuple((size, count, mode) for size in range(2) for count in (1, 2, 4, 8)
                      for mode in range(1 if count == 1 else len(FAMILY_MODES)))
RECORD_LAYOUT_CASES = {
    ('table', 16_384, 0, 0): 512,
    ('table', 16_384, 4, 6): 512,
    ('table', 512, 4, 32): 512,
    ('table', 512, 256, 8): 512,
    ('table', 512, 512, 32): 512,
    ('graph', 4_097, 0, 0): 96,
    ('graph', 4_096, 4, 6): 96,
    ('graph', 512, 256, 8): 96,
    ('graph', 513, 512, 32): 96,
}


def build(compiler, output, scenario):
    module = REPO / 'std/modules/prism'
    if scenario in ('handoff', 'sparse-world', 'family', 'transforms', 'deformation', 'morphs',
                    'queue-boundary', 'record-layout', 'native-encoding'):
        command = [str(compiler), 'build', '--artifact-kind', 'test']
    else:
        command = [str(compiler), 'test', '--engine', 'native', '--artifact-kind', 'executable']
    command.extend(['--module-file', str(module / 'module.swg'), '-bc', 'release',
                    '-n', 'prism-host-replay', '--out-dir', str(output)])
    sources = sorted((module / 'src').rglob('*.swg'))
    if scenario == 'queue-boundary':
        sources.append(module / 'tests/helpers/deviceproxy.swg')
    elif scenario not in ('handoff', 'sparse-world', 'deformation', 'morphs', 'native-encoding'):
        sources.append(module / 'tests/helpers/recordingdevice.swg')
    sources.append(HERE / f'{scenario}.swg')
    for path in sources:
        command.extend(('--file', str(path)))
    with (output / 'build.log').open('w', encoding='utf-8') as log:
        builds = subprocess.run(command, cwd=REPO, stdout=log, stderr=subprocess.STDOUT)
    if builds.returncode:
        raise SystemExit(f'Build failed. See {output / "build.log"}')
    return output / ('prism-host-replay.test.exe' if os.name == 'nt' else 'prism-host-replay.test')


def run_replay(artifact, log, workers, reverse=False, trace_views=False, native_cadence=False,
               worker_occupancy=None, cadence_gaps=False, cadence_contention=False, changing_allowance=False,
               cadence_budget_pause=False, native_scheduling=False, retirement_stalls=False,
               cadence_budget_bursts=False, submission_executor=False, native_family=False, timeout=None,
               sparse_reader_cadence=False, cadence_recovery_bursts=False):
    env = dict(os.environ, SWAG_RUNTIME_THREADS=str(workers), PRISM_HOST_REPLAY_REVERSE=str(int(reverse)),
               PRISM_HOST_TRACE_VIEWS=str(int(trace_views)), PRISM_HOST_NATIVE_CADENCE=str(int(native_cadence)),
               PRISM_HOST_WORKER_OCCUPANCY='' if worker_occupancy is None else str(worker_occupancy),
               PRISM_HOST_CADENCE_GAPS=str(int(cadence_gaps)),
               PRISM_HOST_CADENCE_CONTENTION=str(int(cadence_contention)),
               PRISM_HOST_CADENCE_BUDGET_PAUSE=str(int(cadence_budget_pause)),
               PRISM_HOST_CADENCE_BUDGET_BURSTS=str(int(cadence_budget_bursts)),
               PRISM_HOST_CADENCE_RECOVERY_BURSTS=str(int(cadence_recovery_bursts)),
               PRISM_HOST_CHANGING_ALLOWANCE=str(int(changing_allowance)),
               PRISM_HOST_NATIVE_SCHEDULING=str(int(native_scheduling)), PRISM_HOST_NATIVE_FAMILY=str(int(native_family)),
               PRISM_HOST_SUBMISSION_EXECUTOR=str(int(submission_executor)),
               PRISM_HOST_SPARSE_READER_CADENCE=str(int(sparse_reader_cadence)),
               PRISM_HOST_RETIREMENT_STALLS=str(int(retirement_stalls)))
    if timeout is None:
        timeout = 300 if native_family else 120
    with log.open('w', encoding='utf-8') as stream:
        subprocess.run([str(artifact), 'swag.test'], cwd=log.parent, env=env, stdout=stream,
                       stderr=subprocess.STDOUT, timeout=timeout, check=True)


def scheduled_allowance(tick):
    return ALLOWANCE_ORDER[tick // ALLOWANCE_TICKS % len(ALLOWANCE_ORDER)]


def read_scheduling_samples(log, worker_occupancy=None, changing_allowance=False):
    modes = CHANGING_ALLOWANCE_MODES if changing_allowance else MODES
    by_mode = {mode: {} for mode in range(len(modes))}
    frequency = 0
    worker_counts = {}
    occupancy = None
    allowances = {}
    for line in log.read_text(encoding='utf-8').splitlines():
        if line.startswith('host clock '):
            frequency = int(line.split()[2])
        if line.startswith('host mode '):
            _, _, mode, _, _, workers = line.split()
            worker_counts[int(mode)] = int(workers)
        if line.startswith('host occupancy '):
            occupancy = tuple(map(int, line.split()[2:]))
        if line.startswith('host allowance '):
            tick, requested, effective = map(int, line.split()[2:])
            if tick in allowances:
                raise ValueError(f'{log}: repeated allowance at tick {tick}')
            allowances[tick] = requested, effective
        if line.startswith('host sample '):
            mode, tick, *values = line.split()[2:]
            rows = by_mode[int(mode)]
            tick = int(tick)
            if tick in rows:
                raise ValueError(f'{log}: repeated sample for mode {mode} at tick {tick}')
            rows[tick] = (tuple(map(int, values[:5])), tuple(values[5:]))

    if frequency <= 0:
        raise ValueError(f'{log}: missing clock frequency')
    if worker_counts.keys() != by_mode.keys() or len(set(worker_counts.values())) != 1:
        raise ValueError(f'{log}: the replay modes did not share one worker count')
    workers = worker_counts[0]
    if worker_occupancy is not None and occupancy != (workers, workers * worker_occupancy // 100):
        raise ValueError(f'{log}: the replay did not hold the requested share of the worker pool')
    extended = worker_occupancy is not None or changing_allowance
    expected = set(range(120, 720) if extended else range(32, 176))
    expected_allowances = {}
    if changing_allowance:
        for tick in expected:
            requested = scheduled_allowance(tick)
            expected_allowances[tick] = requested, min(requested or workers + 1, workers + 1)
    if allowances != expected_allowances:
        raise ValueError(f'{log}: the replay did not use the requested allowance sequence')
    reference = {tick: data[1] for tick, data in by_mode[0].items()}
    for mode, ticks in by_mode.items():
        if ticks.keys() != expected:
            raise ValueError(f'{log}: incomplete tick coverage for {modes[mode]}')
        for tick, (_, work) in ticks.items():
            # The tuner may split command lists differently. The work within them must agree.
            if work[:1] + work[2:] != reference[tick][:1] + reference[tick][2:]:
                raise ValueError(f'{log}: {modes[mode]} changed replay work at tick {tick}')
    return frequency, by_mode, workers


def scheduling_timings(frequency, by_mode):
    return frequency, {mode: {tick: timing for tick, (timing, _) in ticks.items()} for mode, ticks in by_mode.items()}


def samples(log, worker_occupancy=None, changing_allowance=False):
    frequency, by_mode, workers = read_scheduling_samples(log, worker_occupancy, changing_allowance)
    return scheduling_timings(frequency, by_mode), workers


def partition_samples(log, replay):
    frequency, modes = replay
    partitions = {}
    workers = {}
    for line in log.read_text(encoding='utf-8').splitlines():
        if line.startswith('host partition '):
            mode, tick, partition, *marks = map(int, line.split()[2:])
            key = mode, tick, partition
            if key in partitions or len(marks) != 6 or marks[0] <= 0 or marks != sorted(marks):
                raise ValueError(f'{log}: invalid partition timing for {key}')
            partitions[key] = marks
        elif line.startswith('host workers '):
            mode, tick, partition, animation, physics = map(int, line.split()[2:])
            key = mode, tick, partition
            if key in workers or min(animation, physics) <= 0:
                raise ValueError(f'{log}: invalid partition workers for {key}')
            workers[key] = animation, physics

    expected = {(mode, tick, partition) for mode, ticks in modes.items()
                for tick in ticks for partition in range(PARTITIONS)}
    if partitions.keys() != expected or workers.keys() != expected:
        raise ValueError(f'{log}: incomplete host partition trace')

    timings = {mode: {tick: [0, 0, 0, 0] for tick in ticks} for mode, ticks in modes.items()}
    changes = {mode: 0 for mode in modes}
    for key, marks in partitions.items():
        mode, tick, _ = key
        animation_ready, animation_start, animation_end, physics_ready, physics_start, physics_end = marks
        sample = timings[mode][tick]
        sample[0] = max(sample[0], animation_start - animation_ready)
        sample[1] = max(sample[1], physics_start - physics_ready)
        sample[2] += animation_end - animation_start
        sample[3] += physics_end - physics_start
        animation, physics = workers[key]
        changes[mode] += animation != physics
    return (frequency, timings), changes


def view_submission_serial(tick, view):
    return tick + (tick + MAP_INTERVAL - 1) // MAP_INTERVAL + view + 1


def view_stage_samples(log, replay):
    _, modes = replay
    stages = {}
    for line in log.read_text(encoding='utf-8').splitlines():
        if not line.startswith('host stages '):
            continue

        fields = line.split()[2:]
        mode, tick, view, serial = map(int, fields[:4])
        key = mode, tick, view
        marks = tuple(map(float, fields[4:]))
        if key in stages or serial != view_submission_serial(tick, view):
            raise ValueError(f'{log}: invalid view stage identity for {key}')
        if len(marks) != 4 or any(not math.isfinite(mark) or mark <= 0 for mark in marks) or marks != tuple(sorted(marks)):
            raise ValueError(f'{log}: invalid view stages for {key}')
        stages[key] = marks

    pairs = [(mode, tick) for mode, ticks in modes.items() for tick in ticks if tick % MAP_INTERVAL == 0]
    expected = {(mode, tick, view) for mode, tick in pairs for view in range(len(RECORDING_VIEWS))}
    if stages.keys() != expected:
        raise ValueError(f'{log}: incomplete two-view stage trace')

    by_mode = {mode: {} for mode in modes}
    for mode, tick in pairs:
        _, _, _, main_submit = stages[mode, tick, 0]
        _, map_cull, map_enter, _ = stages[mode, tick, 1]
        by_mode[mode][tick] = map_cull <= main_submit, (map_enter - map_cull) * 1000, (map_enter - main_submit) * 1000
    return by_mode


def recording_samples(log, replay):
    _, modes = replay
    recordings = {(mode, view): {} for mode in modes for view in range(len(RECORDING_VIEWS))}
    for line in log.read_text(encoding='utf-8').splitlines():
        if not line.startswith('host recording '):
            continue

        fields = line.split()[2:]
        mode, tick, view, serial, pieces, dropped = map(int, fields[:6])
        delay, work = map(float, fields[6:])
        key = mode, view
        if key not in recordings or tick in recordings[key]:
            raise ValueError(f'{log}: invalid command recording view for {(mode, tick, view)}')
        expected_serial = view_submission_serial(tick, view)
        if serial != expected_serial or min(pieces, dropped) < 0 or (mode == 0 and pieces):
            raise ValueError(f'{log}: invalid command recording identity for {(mode, tick, view)}')
        if any(not math.isfinite(value) or value < 0 for value in (delay, work)) or (not pieces and (delay or work)):
            raise ValueError(f'{log}: invalid command recording time for {(mode, tick, view)}')
        recordings[key][tick] = pieces, dropped, delay, work

    for (mode, view), rows in recordings.items():
        expected = {tick for tick in modes[mode] if view == 0 or tick % MAP_INTERVAL == 0}
        if rows.keys() != expected:
            raise ValueError(f'{log}: incomplete command recording trace for mode {mode}, view {view}')
    return recordings


def submission_samples(log, recordings, executor):
    submissions = {key: {} for key in recordings}
    for line in log.read_text(encoding='utf-8').splitlines():
        if not line.startswith('host submission '):
            continue

        fields = line.split()[2:]
        mode, tick, view, serial = map(int, fields[:4])
        owner, dropped_text = fields[4:6]
        dropped = int(dropped_text)
        delay, work = map(float, fields[6:])
        key = mode, view
        expected_owner = 'standalone' if mode == 0 else ('executor' if executor else 'caller')
        if key not in recordings or tick not in recordings[key] or tick in submissions[key]:
            raise ValueError(f'{log}: invalid submission timing view for {(mode, tick, view)}')
        if serial != view_submission_serial(tick, view) or owner != expected_owner or dropped != recordings[key][tick][1]:
            raise ValueError(f'{log}: invalid submission timing identity for {(mode, tick, view)}')
        if any(not math.isfinite(value) or value < 0 for value in (delay, work)) or ((mode == 0 or dropped) and delay):
            raise ValueError(f'{log}: invalid submission duration for {(mode, tick, view)}')
        submissions[key][tick] = dropped, delay, work

    if any(submissions[key].keys() != rows.keys() for key, rows in recordings.items()):
        raise ValueError(f'{log}: incomplete submission timing trace')
    return submissions


def recording_estimates(log, replay):
    frequency, modes = replay
    frames = {}
    rows = {}
    for line in log.read_text(encoding='utf-8').splitlines():
        if line.startswith('host estimate frame '):
            mode, tick, view, serial, count = map(int, line.split()[3:])
            key = mode, tick
            last_view = int(tick % MAP_INTERVAL == 0)
            if key in frames or view != last_view or serial != view_submission_serial(tick, view) or count < 0:
                raise ValueError(f'{log}: invalid recording estimate frame for {key}')
            frames[key] = count
        elif line.startswith('host estimate list '):
            fields = line.split(maxsplit=8)[3:]
            mode, tick, index, predicted, measured = map(int, fields[:5])
            key = mode, tick, index
            if key in rows or min(index, predicted, measured) < 0 or len(fields) != 6:
                raise ValueError(f'{log}: invalid recording estimate list for {key}')
            rows[key] = fields[5], predicted, measured

    expected = {(mode, tick) for mode, ticks in modes.items() for tick in ticks}
    if (frames.keys() != expected or len(rows) != sum(frames.values()) or
            any(index >= frames.get((mode, tick), 0) for mode, tick, index in rows)):
        raise ValueError(f'{log}: incomplete recording estimate trace')

    by_mode = {mode: {} for mode in modes}
    for (mode, tick, _), (name, predicted, measured) in rows.items():
        view = int(tick % MAP_INTERVAL == 0)
        by_mode[mode].setdefault((view, name), []).append((predicted, measured))
    return frequency, by_mode


def native_scheduling_samples(log, replay):
    clock, modes = replay
    by_mode = {mode: {} for mode in modes}
    list_ends = {}
    boundaries = {}
    for line in log.read_text(encoding='utf-8').splitlines():
        if line.startswith('host list end '):
            mode, tick, recorded = map(int, line.split()[3:])
            key = mode, tick
            if key in list_ends or recorded <= 0:
                raise ValueError(f'{log}: invalid command-list end for {key}')
            list_ends[key] = recorded
        elif line.startswith('host submit boundary '):
            mode, tick, submitted, joined = map(int, line.split()[3:])
            key = mode, tick
            if key in boundaries or not 0 < submitted <= joined:
                raise ValueError(f'{log}: invalid native submit or join for {key}')
            boundaries[key] = submitted, joined
        elif line.startswith('host native '):
            mode, tick, scope_end, observed = map(int, line.split()[2:])
            if mode not in by_mode or tick in by_mode[mode] or not 0 < scope_end <= observed:
                raise ValueError(f'{log}: invalid native scheduling timing for {(mode, tick)}')
            by_mode[mode][tick] = scope_end, observed

    if any(by_mode[mode].keys() != ticks.keys() for mode, ticks in modes.items()):
        raise ValueError(f'{log}: incomplete native scheduling trace')
    if list_ends or boundaries:
        expected = {(mode, tick) for mode, ticks in modes.items() for tick in ticks}
        if list_ends.keys() != expected:
            raise ValueError(f'{log}: incomplete command-list end trace')
        if boundaries and boundaries.keys() != expected:
            raise ValueError(f'{log}: incomplete native submit and join trace')
        for mode, ticks in by_mode.items():
            for tick, (scope_end, observed) in ticks.items():
                key = mode, tick
                recorded = list_ends[key]
                if recorded > scope_end:
                    raise ValueError(f'{log}: command-list end is after its recording scope for {key}')
                submitted_joined = boundaries.get(key, ())
                if submitted_joined:
                    _, _, simulated, _, finished = modes[mode][tick]
                    expected_join = (finished - simulated) * 1_000_000_000 // clock
                    if submitted_joined[1] != expected_join:
                        raise ValueError(f'{log}: native graph join disagrees with the host tick for {key}')
                sample = (recorded, scope_end, *submitted_joined, observed)
                if sample != tuple(sorted(sample)):
                    raise ValueError(f'{log}: native timings are out of order for {key}')
                ticks[tick] = sample
    return 1_000_000_000, by_mode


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


def sparse_world_samples(log):
    shapes = {(slots, mirrors) for slots in SPARSE_SLOTS for mirrors in SPARSE_MIRRORS}
    cold = {}
    deltas = {(*shape, edits): {} for shape in shapes for edits in SPARSE_EDITS}
    frequency = 0
    for line in log.read_text(encoding='utf-8').splitlines():
        if line.startswith('host clock '):
            frequency = int(line.split()[2])
        elif line.startswith('sparse cold '):
            slots, live, mirrors, source, reserved, payload, publish, receive = map(int, line.split()[2:])
            shape = slots, mirrors
            if shape not in shapes or shape in cold or live != SPARSE_LIVE:
                raise ValueError(f'{log}: invalid sparse world snapshot for {shape}')
            cold[shape] = source, reserved, payload, publish, receive
        elif line.startswith('sparse delta '):
            slots, mirrors, edits, tick, payload, publish, receive = map(int, line.split()[2:])
            shape = slots, mirrors, edits
            if shape not in deltas or tick in deltas[shape]:
                raise ValueError(f'{log}: invalid sparse world delta for {shape} at tick {tick}')
            deltas[shape][tick] = payload, publish, receive

    expected = set(range(100))
    if frequency <= 0 or cold.keys() != shapes or any(samples.keys() != expected for samples in deltas.values()):
        raise ValueError(f'{log}: missing clock frequency or sparse world samples')
    for (slots, mirrors), (source, reserved, payload, publish, receive) in cold.items():
        single_source, single_reserved, single_payload, _, _ = cold[(slots, 1)]
        if min(source, reserved, payload) <= 0 or min(publish, receive) < 0:
            raise ValueError(f'{log}: invalid sparse world snapshot sizes for {(slots, mirrors)}')
        if (source, reserved, payload) != (single_source, single_reserved * mirrors, single_payload * mirrors):
            raise ValueError(f'{log}: sparse world snapshot payload changed for {(slots, mirrors)}')
    for (slots, mirrors, edits), samples in deltas.items():
        single = deltas[(slots, 1, edits)]
        for tick, (payload, publish, receive) in samples.items():
            if payload <= 0 or min(publish, receive) < 0 or payload != single[tick][0] * mirrors:
                raise ValueError(f'{log}: sparse world delta payload changed at tick {tick}')
    return frequency, cold, deltas


def sparse_cadence_samples(log):
    samples = {(slots, period): {} for slots in SPARSE_SLOTS for period in SPARSE_READER_PERIODS}
    recovery_shapes = {shape for shape in samples if shape[1] > 2}
    recoveries = {}
    frequency = 0
    for line in log.read_text(encoding='utf-8').splitlines():
        if line.startswith('host clock '):
            frequency = int(line.split()[2])
        elif line.startswith('sparse cadence '):
            slots, period, tick, payload, publish, packets, receive, applied = map(int, line.split()[2:])
            shape = slots, period
            if shape not in samples or tick not in SPARSE_CADENCE_TICKS or tick in samples[shape]:
                raise ValueError(f'{log}: invalid sparse reader shape or tick {shape} at {tick}')
            phase = (tick - 1) % period + 1
            expected_packets = min(period, 2) if phase == period else 0
            expected_applied = tick - tick % period - max(period - 2, 0)
            if (min(payload, publish, receive) < 0 or bool(payload) != (phase <= 2)
                    or packets != expected_packets or (not packets and receive) or applied != expected_applied):
                raise ValueError(f'{log}: invalid sparse reader state for {shape} at {tick}')
            samples[shape][tick] = payload, publish, packets, receive, applied
        elif line.startswith('sparse recovery '):
            slots, period, age, payload, publish, receive = map(int, line.split()[2:])
            shape = slots, period
            if (shape not in recovery_shapes or shape in recoveries or age != period - 2
                    or payload <= 0 or min(publish, receive) < 0):
                raise ValueError(f'{log}: invalid sparse reader recovery for {shape}')
            recoveries[shape] = age, payload, publish, receive

    expected_ticks = set(SPARSE_CADENCE_TICKS)
    if (frequency <= 0 or recoveries.keys() != recovery_shapes
            or any(ticks.keys() != expected_ticks for ticks in samples.values())):
        raise ValueError(f'{log}: missing clock frequency, sparse reader samples or recovery')
    return frequency, samples, recoveries


def family_samples(log, native=False):
    groups = {shape: {} for shape in FAMILY_SHAPES}
    frequency = 0
    workers = 0
    tail_fields = 1 if native else 0
    for line in log.read_text(encoding='utf-8').splitlines():
        if line.startswith('family clock '):
            _, _, clock, _, count = line.split()
            frequency, workers = int(clock), int(count)
        elif line.startswith('family '):
            count, size, mode, tick, elapsed, overlap, cull_wait, submit_gap, lists, heap, instances, *tail = line.split()[1:]
            shape = int(size), int(count), int(mode)
            group = groups[shape]
            sample = int(tick)
            if (sample in group or not 0 <= int(overlap) < int(count)
                    or len(tail) != tail_fields or (tail and int(tail[0]) < int(elapsed))):
                raise ValueError(f'{log}: invalid view family sample at tick {tick}')
            group[sample] = (int(elapsed), int(overlap), float(cull_wait), float(submit_gap),
                             int(lists), int(heap), int(instances), *map(int, tail))

    expected = set(range(60 if native else 100))
    if frequency <= 0 or any(samples.keys() != expected for samples in groups.values()):
        raise ValueError(f'{log}: missing clock frequency or view family samples')
    for (size, count, mode), samples in groups.items():
        independent = groups[size, count, 0]
        if any(sample[6] != independent[tick][6] for tick, sample in samples.items()):
            raise ValueError(f'{log}: {FAMILY_MODES[mode]} changed drawn instance counts for {count} views')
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


def prefix_samples(log):
    groups = {(mode, delay): {} for mode in range(len(PREFIX_MODES)) for delay in range(2)}
    frequency = workers = 0
    independent = None
    for line in log.read_text(encoding='utf-8').splitlines():
        if line.startswith('prefix clock '):
            _, _, clock, _, count, _, independent = line.split()
            frequency, workers = int(clock), int(count)
        elif line.startswith('prefix '):
            (mode, tick, delayed, batches, prefix, tail, submit, returned, complete, first_gpu,
             last_gpu, span, tail_caller, prefix_caller, cpu_submit) = map(int, line.split()[1:])
            if tick < 4:
                continue
            group = groups[mode, delayed]
            if (frequency <= 0 or tick in group or batches != (1 if mode == 0 else 2) or delayed != tick % 2
                    or not prefix <= submit <= returned <= complete or tail > complete
                    or not first_gpu <= last_gpu or span < 0 or cpu_submit > complete
                    or tail_caller not in (0, 1) or prefix_caller not in (0, 1)):
                raise ValueError(f'{log}: invalid queue boundary sample for mode {mode}, tick {tick}')
            clock_scale = 1_000_000 / frequency
            missed = prefix < tail <= submit
            group[tick] = (prefix * clock_scale, submit * clock_scale, first_gpu / 1000, last_gpu / 1000,
                           span / 1000, cpu_submit * clock_scale, tail_caller, first_gpu / 1000 < tail * clock_scale,
                           missed, tail_caller and missed)

    if frequency <= 0 or independent not in ('true', 'false') or any(
            ticks.keys() != set(range(4 + delay, 84, 2)) for (mode, delay), ticks in groups.items()):
        raise ValueError(f'{log}: missing clock frequency, adapter capability or queue boundary samples')
    return groups, workers, independent


def report_prefix(replays):
    environments = {(workers, independent) for _, workers, independent in replays}
    if len(environments) != 1:
        raise ValueError('worker count or queue capability changed across replay rounds')
    workers, independent = environments.pop()
    print(f'{workers} runtime workers, independent compute: {independent}, {len(replays)} rounds. '
          'Median of run p50 / p95 in microseconds.')
    print('| Delay | Mode | Batches | Prefix ready | First submit | GPU first | GPU last | GPU span | '
          'CPU submit | Caller recorded tail | GPU ahead of tail | Missed windows on caller |')
    print('| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |')
    for delay in range(2):
        for mode, name in enumerate(PREFIX_MODES):
            runs = [list(groups[mode, delay].values()) for groups, _, _ in replays]
            columns = [duration_summary([[row[metric] for row in run] for run in runs], (0.5, 0.95))
                       for metric in range(6)]
            count = sum(len(run) for run in runs)
            caller = sum(row[6] for run in runs for row in run)
            ahead = sum(row[7] for run in runs for row in run)
            missed = sum(row[8] for run in runs for row in run)
            missed_on_caller = sum(row[9] for run in runs for row in run)
            print(f'| {delay * 20} ms | {name} | {1 if mode == 0 else 2} | ' + ' | '.join(columns) +
                  f' | {caller}/{count} | {ahead}/{count} | {missed_on_caller}/{missed} |')


def record_layout_samples(log):
    groups = {shape: {} for shape in RECORD_LAYOUT_CASES}
    frequency = workers = 0
    for line in log.read_text(encoding='utf-8').splitlines():
        if line.startswith('record clock '):
            _, _, clock, _, count = line.split()
            frequency, workers = int(clock), int(count)
        elif line.startswith('record '):
            _, stage, *fields = line.split()
            lists, writers, per_list, sample, setup, recording, finish, capacity, checksum, flushed = map(int, fields)
            group = groups[stage, lists, writers, per_list]
            expected_checksum = writers * (32 * (writers - 1) + per_list + 1)
            if (sample in group or checksum != expected_checksum
                    or flushed != writers * per_list * 1024 or min(setup, recording, finish, capacity) < 0):
                raise ValueError(f'{log}: invalid recording sample for {stage}, {lists} lists, tick {sample}')
            group[sample] = (setup, recording, finish, capacity, flushed)

    if frequency <= 0 or any(group.keys() != set(range(RECORD_LAYOUT_CASES[shape])) for shape, group in groups.items()):
        raise ValueError(f'{log}: missing clock frequency or recording samples')
    return frequency, groups, workers


def encoding_samples(log, worker_occupancy):
    groups = {shape: {} for shape in ENCODING_SHAPES}
    clock = workers = held = software = validation = adapter = None
    for line in log.read_text(encoding='utf-8').splitlines():
        if line.startswith('encoding adapter '):
            adapter = line.removeprefix('encoding adapter ')
        elif line.startswith('encoding clock '):
            _, _, frequency, _, available, _, occupied, _, cpu, _, checked = line.split()
            clock, workers, held, software, validation = map(int, (frequency, available, occupied, cpu, checked))
        elif line.startswith('encoding sample '):
            lists, commands, mode, tick, elapsed, lead, span, longest, parallel = map(int, line.split()[2:])
            group = groups[lists, commands, mode]
            expected_parallel = lists if lists > 1 and (mode == 2 or (mode == 1 and commands >= 1024)) else 0
            if (tick in group or parallel != expected_parallel or min(elapsed, lead, span, longest) < 0
                    or longest > span or lead + span > elapsed):
                raise ValueError(f'{log}: invalid encoding sample for {lists} lists, {commands} commands, mode {mode}')
            group[tick] = elapsed, lead, span, longest

    if (clock is None or clock <= 0 or workers <= 0 or held != workers * (worker_occupancy or 0) // 100
            or software not in (0, 1) or validation not in (0, 1) or not adapter):
        raise ValueError(f'{log}: missing or inconsistent encoding replay settings')
    expected = set(range(100))
    if any(ticks.keys() != expected for ticks in groups.values()):
        raise ValueError(f'{log}: incomplete native encoding samples')
    return clock, groups, (adapter, workers, held, software, validation)


def report_encoding(replays):
    settings = {machine for _, _, machine in replays}
    if len(settings) != 1:
        raise ValueError('native encoding replay settings changed across rounds')
    adapter, workers, held, software, validation = settings.pop()
    backend = 'software' if software else 'non-software'
    checked = 'on' if validation else 'off'
    print(f'{adapter} ({backend}), {workers} runtime workers, {held} held, validation {checked}, {len(replays)} rounds.')
    print('Median of run p50 / p95 / p99 in microseconds.')
    print('| Lists | Commands | Encoding | CPU submit | Before first list | Translation span | Longest list |')
    print('| ---: | ---: | --- | ---: | ---: | ---: | ---: |')
    for lists, commands, mode in ENCODING_SHAPES:
        shape = lists, commands, mode
        timings = [duration_summary([[row[metric] * 1_000_000 / clock for row in groups[shape].values()]
                                     for clock, groups, _ in replays], (0.5, 0.95, 0.99))
                   for metric in range(4)]
        print(f'| {lists} | {commands:,} | {ENCODING_MODES[mode]} | ' + ' | '.join(timings) + ' |')


def report_record_layout(replays):
    counts = {workers for _, _, workers in replays}
    if len(counts) != 1:
        raise ValueError('worker count changed across replay rounds')
    print(f'{counts.pop()} runtime workers, {len(replays)} rounds. Median of run p50 / p95 in microseconds.')
    print('| Case | Lists | Writers | Records per writer | Range bytes | Flushed bytes | Setup | Recording | Finish |')
    print('| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |')
    for stage, lists, writers, per_list in RECORD_LAYOUT_CASES:
        shape = stage, lists, writers, per_list
        # The table measures its flush alone. The graph also submits the recorded commands.
        runs = [(groups[shape].values(), 1_000_000 / clock) for clock, groups, _ in replays]
        sizes = {(row[3], row[4]) for run, _ in runs for row in run}
        if len(sizes) != 1:
            raise ValueError(f'record storage changed across replay rounds for {shape}')
        capacity, flushed = sizes.pop()
        timing = ' | '.join(duration_summary([[row[metric] * scale for row in run] for run, scale in runs],
                                             (0.5, 0.95)) for metric in range(3))
        print(f'| {stage} | {lists:,} | {writers:,} | {per_list} | {capacity:,} | {flushed:,} | {timing} |')


def duration_summary(runs, percentiles):
    ordered = [sorted(run) for run in runs]
    values = [median([median(run) if percentile == 0.5 else run[math.ceil(percentile * len(run)) - 1]
                      for run in ordered]) for percentile in percentiles]
    return ' / '.join(f'{value:.1f}' for value in values)


def report_sparse_world(replays):
    print(f'Each case ran {len(replays)}× with {SPARSE_LIVE} live placements per world.')
    print('Cold snapshots. Median times across rounds.')
    print('| Slots | Mirrors | Source MiB | Mirror MiB | Payload MiB | Publish ms | Receive µs |')
    print('| ---: | ---: | ---: | ---: | ---: | ---: | ---: |')
    for shape in sorted(replays[0][1]):
        sizes = {cold[shape][:3] for _, cold, _ in replays}
        if len(sizes) != 1:
            raise ValueError(f'sparse world snapshot sizes changed across rounds for {shape}')
        source, reserved, payload = (value / (1024 * 1024) for value in sizes.pop())
        publish = median(cold[shape][3] * 1000 / frequency for frequency, cold, _ in replays)
        receive = median(cold[shape][4] * 1_000_000 / frequency for frequency, cold, _ in replays)
        slots, mirrors = shape
        print(f'| {slots:,} | {mirrors} | {source:.2f} | {reserved:.2f} | {payload:.2f} | {publish:.2f} | {receive:.2f} |')

    print('\nWarm deltas. Median of run p50 / p95 / p99 in microseconds.')
    print('| Slots | Mirrors | Edited | Payload bytes | Publish | Receive |')
    print('| ---: | ---: | ---: | ---: | ---: | ---: |')
    for shape in sorted(replays[0][2]):
        sizes = {row[0] for _, _, deltas in replays for row in deltas[shape].values()}
        if len(sizes) != 1:
            raise ValueError(f'sparse world delta payload changed across samples for {shape}')
        timing = ' | '.join(duration_summary([[row[metric] * 1_000_000 / frequency for row in deltas[shape].values()]
                                             for frequency, _, deltas in replays], (0.5, 0.95, 0.99))
                            for metric in (1, 2))
        slots, mirrors, edits = shape
        print(f'| {slots:,} | {mirrors} | {edits} | {sizes.pop():,} | {timing} |')


def report_sparse_cadence(replays):
    print(f'{len(replays)} rounds, {SPARSE_LIVE} live placements and four mirrors per world.')
    print('Counts per round, maxima across rounds, and median of run p95 in microseconds.')
    print('| Slots | Reader period | Accepted | Full | Peak age (ticks) | Peak delta (bytes) | Publish p95 | Full p95 | Receive p95 |')
    print('| ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |')
    for slots, period in sorted(replays[0][1]):
        shape = slots, period
        rows = [samples[shape] for _, samples, _ in replays]
        accepted = sum(row[0] > 0 for row in rows[0].values())
        full = len(rows[0]) - accepted
        peak_age = max(tick - row[4] for samples in rows for tick, row in samples.items())
        peak_bytes = max(row[0] for samples in rows for row in samples.values())
        timings = (
            [[row[1] for row in samples.values() if row[0]] for samples in rows],
            [[row[1] for row in samples.values() if not row[0]] for samples in rows],
            [[row[3] for row in samples.values() if row[2]] for samples in rows],
        )
        timing = ' | '.join(duration_summary([[value * 1_000_000 / frequency for value in run]
                                              for (frequency, _, _), run in zip(replays, stage)], (0.95,))
                            if stage[0] else '—' for stage in timings)
        print(f'| {slots:,} | {period} | {accepted} | {full} | {peak_age} | {peak_bytes:,} | {timing} |')

    print('\nCatch-up after the final poll. Median times across rounds.')
    print('| Slots | Reader period | Age before (ticks) | Delta (bytes) | Publish µs | Receive µs |')
    print('| ---: | ---: | ---: | ---: | ---: | ---: |')
    for slots, period in sorted(replays[0][2]):
        shape = slots, period
        sizes = {recoveries[shape][:2] for _, _, recoveries in replays}
        if len(sizes) != 1:
            raise ValueError(f'sparse reader recovery changed across rounds for {shape}')
        age, payload = sizes.pop()
        publish = median(recoveries[shape][2] * 1_000_000 / frequency for frequency, _, recoveries in replays)
        receive = median(recoveries[shape][3] * 1_000_000 / frequency for frequency, _, recoveries in replays)
        print(f'| {slots:,} | {period} | {age} | {payload:,} | {publish:.1f} | {receive:.1f} |')


def report_family(replays, native=False):
    counts = {workers for _, _, workers in replays}
    if len(counts) != 1:
        raise ValueError('worker count changed across replay rounds')
    print(f'{counts.pop()} runtime workers, {len(replays)} rounds. Median of run p50 / p95 / p99 in microseconds.')
    lists_label = 'Parallel list translations' if native else 'Lists'
    tickets_label = ' Tickets observed |' if native else ''
    print(f'| Layout | Viewport | Views | Mode | Batch | Cull to entry | Submit to next entry | Early culls | {lists_label} | Peak heap KiB |{tickets_label}')
    print('| --- | --- | ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: |' + (' ---: |' if native else ''))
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
        observed = ''
        if native:
            samples = [[row[7] * 1_000_000 / frequency for row in groups[shape].values()]
                       for frequency, groups, _ in replays]
            observed = f' {duration_summary(samples, (0.5, 0.95, 0.99))} |'
        print(f'| {layout} | 128 × {height} | {count} | {FAMILY_MODES[mode]} | {batch} | {waits} | {gaps} | {early} | {lists:g} | {heap} |{observed}')


def report(replays, modes=MODES, metrics=TIMINGS, percentiles=(0.5, 0.99)):
    print('| Mode | ' + ' | '.join(metrics) + ' |')
    print('| ' + ' | '.join(['---'] + ['---:'] * len(metrics)) + ' |')
    for mode, label in enumerate(modes):
        columns = []
        for metric in range(len(metrics)):
            timings = [[row[metric] * 1_000_000 / frequency for row in replay[mode].values()]
                       for frequency, replay in replays]
            columns.append(duration_summary(timings, percentiles))
        print(f'| {label} | ' + ' | '.join(columns) + ' |')


def report_allowance_pairs(replays, workers):
    changing = len(MODES)
    for control, requested in enumerate(ALLOWANCE_ORDER, start=1):
        matched = []
        for frequency, timings in replays:
            ticks = [tick for tick in timings[changing] if scheduled_allowance(tick) == requested]
            matched.append((frequency, {
                0: {tick: timings[control][tick][2:] for tick in ticks},
                1: {tick: timings[changing][tick][2:] for tick in ticks},
            }))

        count = sum(len(rows[0]) for _, rows in matched)
        label = str(requested) if requested else 'automatic'
        effective = min(requested or workers + 1, workers + 1)
        print(f'\nRequested allowance {label}, effective allowance {effective}, {count:,} matched ticks per mode.')
        print('Median of run p50 / p95 / p99 in microseconds.')
        report(matched, (MODES[control], CHANGING_ALLOWANCE_MODES[changing]), TIMINGS[2:], (0.5, 0.95, 0.99))


def report_partitions(traces, modes):
    replays = [replay for replay, _ in traces]
    print('\nHost partition timings. Median of run p50 / p95 / p99 in microseconds.')
    report(replays, modes, PARTITION_TIMINGS, (0.5, 0.95, 0.99))
    print('\nWorker changes between animation and physics.')
    print('| Mode | Changes | Partitions | Share |')
    print('| --- | ---: | ---: | ---: |')
    for mode, label in enumerate(modes):
        changes = sum(workers[mode] for _, workers in traces)
        count = sum(len(timings[mode]) * PARTITIONS for _, timings in replays)
        print(f'| {label} | {changes:,} | {count:,} | {100 * changes / count:.1f}% |')


def report_view_preparation(replays, modes):
    print('\nTwo-view preparation. Median of run p50 / p95 / p99 in microseconds.')
    print('| Mode | Map culled by main submit | Map cull to entry | Main submit to map entry |')
    print('| --- | ---: | ---: | ---: |')
    for mode, label in enumerate(modes):
        runs = [replay[mode].values() for replay in replays]
        total = sum(len(run) for run in runs)
        early = sum(row[0] for run in runs for row in run)
        timings = [duration_summary([[row[index] for row in run] for run in runs], (0.5, 0.95, 0.99))
                   for index in (1, 2)]
        print(f'| {label} | {early:,} / {total:,} | ' + ' | '.join(timings) + ' |')


def report_recording_estimates(replays, modes):
    print('\nPredicted and observed list work by pass. Median of run quantiles in microseconds.')
    print('| Mode | View | Pass | Matched lists | Lists without a usable sample | Observed p50 / p95 | Median error | Absolute error p95 |')
    print('| --- | --- | --- | ---: | ---: | ---: | ---: | ---: |')
    for mode, label in enumerate(modes):
        passes = sorted({key for _, replay in replays for key in replay[mode]})
        for view, name in passes:
            total = 0
            errors = []
            observed = []
            for frequency, replay in replays:
                rows = replay[mode].get((view, name), ())
                total += len(rows)
                measurements = [measured * 1_000_000 / frequency for _, measured in rows if measured]
                if measurements:
                    observed.append(measurements)
                run = [(measured - predicted) * 1_000_000 / frequency for predicted, measured in rows
                       if predicted and measured]
                if run:
                    errors.append(run)
            count = sum(map(len, errors))
            signed = duration_summary(errors, (0.5,)) if errors else '—'
            absolute = duration_summary([[abs(value) for value in run] for run in errors], (0.95,)) if errors else '—'
            work = duration_summary(observed, (0.5, 0.95)) if observed else '—'
            print(f'| {label} | {RECORDING_VIEWS[view]} | {name} | {count:,} | {total - count:,} | {work} | {signed} | {absolute} |')


def report_recording_trace(replays, modes):
    print('\nCommand recording by view. Median of run p50 / p95 / p99 in microseconds.')
    print('| Mode | View | Timed frames | Timed lists | Untimed frames | Incomplete frames | Dispatch | CPU work |')
    print('| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |')
    for mode, label in enumerate(modes):
        for view, view_label in enumerate(RECORDING_VIEWS):
            runs = [replay[(mode, view)].values() for replay in replays]
            valid = [[row for row in run if row[0] and not row[1]] for run in runs]
            timed = sum(len(run) for run in valid)
            pieces = sum(row[0] for run in valid for row in run)
            incomplete = sum(row[1] > 0 for run in runs for row in run)
            untimed = sum(len(run) for run in runs) - timed - incomplete
            measured = [run for run in valid if run]
            timing = [duration_summary([[row[index] for row in run] for run in measured], (0.5, 0.95, 0.99))
                      for index in (2, 3)] if measured else ['—', '—']
            print(f'| {label} | {view_label} | {timed:,} | {pieces:,} | {untimed:,} | {incomplete:,} | '
                  + ' | '.join(timing) + ' |')


def report_submission_trace(replays, modes, executor):
    percentiles = (0.5, 0.95, 0.99)
    print('\nSubmission by view. Median of run p50 / p95 / p99 in microseconds.')
    print('| Mode | View | Owner | Complete frames | Incomplete frames | Dispatch | CPU work |')
    print('| --- | --- | --- | ---: | ---: | ---: | ---: |')
    for mode, label in enumerate(modes):
        owner = 'Standalone' if mode == 0 else ('Executor' if executor else 'Caller')
        for view, view_label in enumerate(RECORDING_VIEWS):
            runs = [replay[(mode, view)].values() for replay in replays]
            complete = [[row for row in run if not row[0]] for run in runs]
            measured = [run for run in complete if run]
            count = sum(map(len, complete))
            incomplete = sum(map(len, runs)) - count
            dispatch = duration_summary([[row[1] for row in run] for run in measured], percentiles) if mode and measured else '—'
            work = duration_summary([[row[2] for row in run] for run in measured], percentiles) if measured else '—'
            print(f'| {label} | {view_label} | {owner} | {count:,} | {incomplete:,} | {dispatch} | {work} |')


def native_scheduling_metrics(replays):
    widths = {len(row) for _, replay in replays for ticks in replay.values() for row in ticks.values()}
    if len(widths) != 1 or not widths <= NATIVE_TIMINGS.keys():
        raise ValueError('native scheduling rounds do not share the same recording timestamps')
    return NATIVE_TIMINGS[widths.pop()]


def report_native_scheduling(replays, modes, owner=''):
    prefix = f'{owner} native scheduling' if owner else 'Native scheduling'
    print(f'\n{prefix}, from simulation commit. Median of run p50 / p95 / p99 in microseconds.')
    report(replays, modes, native_scheduling_metrics(replays), percentiles=(0.5, 0.95, 0.99))


def report_paired_native(caller, executor, modes):
    boundaries = ('commit', *native_scheduling_metrics(caller + executor))
    metrics = [f'{start} to {end}' for start, end in zip(boundaries[:-1], boundaries[1:], strict=True)]
    metrics.append('commit to tickets observed')
    paired = []
    for (clock_a, control), (clock_b, candidate) in zip(caller, executor, strict=True):
        if clock_a != clock_b or control.keys() != candidate.keys():
            raise ValueError('native submission pair has different clocks or scheduling modes')
        differences = {}
        for mode, ticks in control.items():
            if ticks.keys() != candidate[mode].keys():
                raise ValueError(f'native submission pair has different ticks for mode {mode}')
            differences[mode] = {}
            for tick, sample in ticks.items():
                endpoints = [b - a for a, b in zip(sample, candidate[mode][tick], strict=True)]
                intervals = tuple(after - before
                                  for before, after in zip((0, *endpoints[:-1]), endpoints, strict=True))
                differences[mode][tick] = (*intervals, endpoints[-1])
        paired.append((clock_a, differences))

    for with_map in (False, True):
        filtered = [(clock, {mode: {tick: row for tick, row in ticks.items() if (tick % MAP_INTERVAL == 0) == with_map}
                             for mode, ticks in replay.items()}) for clock, replay in paired]
        count = sum(len(replay[0]) for _, replay in filtered)
        views = 'Main and map' if with_map else 'Main only'
        print(f'\n{views}, {count:,} matched ticks per mode. Executor minus caller in microseconds. '
              'Median of pair p50 / p95 / p99.')
        report(filtered, modes, metrics, percentiles=(0.5, 0.95, 0.99))


def compare_scheduling_work(caller, executor, context):
    if caller.keys() != executor.keys():
        raise ValueError(f'{context}: the executor pair did not run the same modes')

    count = batch_changes = 0
    for mode, ticks in caller.items():
        if ticks.keys() != executor[mode].keys():
            raise ValueError(f'{context}: the executor pair did not run the same ticks for mode {mode}')
        for tick, (_, control) in ticks.items():
            candidate = executor[mode][tick][1]
            if control[:1] + control[2:] != candidate[:1] + candidate[2:]:
                raise ValueError(f'{context}: the executor changed replay work for mode {mode} at tick {tick}')
            count += 1
            batch_changes += control[1] != candidate[1]
    return count, batch_changes


def report_executor_ticks(caller, executor, modes):
    print('\nWhole tick in microseconds. Median of run p50 / p95 / p99.')
    print('| Mode | Caller | Executor | Paired executor minus caller |')
    print('| --- | ---: | ---: | ---: |')
    percentiles = (0.5, 0.95, 0.99)
    for mode, label in enumerate(modes):
        control, candidate, difference = [], [], []
        for (clock_a, samples_a), (clock_b, samples_b) in zip(caller, executor, strict=True):
            ticks = samples_a[mode]
            a = [sample[-1] * 1_000_000 / clock_a for sample in ticks.values()]
            b = [samples_b[mode][tick][-1] * 1_000_000 / clock_b for tick in ticks]
            control.append(a)
            candidate.append(b)
            difference.append([y - x for x, y in zip(a, b, strict=True)])
        values = [duration_summary(runs, percentiles) for runs in (control, candidate, difference)]
        print(f'| {label} | ' + ' | '.join(values) + ' |')


def compare_submission_executors(artifact, output, args):
    occupancy = args.worker_occupancy if args.worker_occupancy is not None else 0
    modes = CHANGING_ALLOWANCE_MODES if args.changing_allowance else MODES
    replays = {False: [], True: []}
    dispatch = {False: [], True: []}
    native = {False: [], True: []}
    matched = batch_changes = 0
    counts = set()
    for block in range(1, args.rounds + 1):
        for first_run, reverse in ((1, False), (3, True)):
            workload = {}
            for position, executor in enumerate((reverse, not reverse), start=first_run):
                owner = 'executor' if executor else 'caller'
                log = output / f'compare-{block:02}-{position}-{owner}.log'
                run_replay(artifact, log, args.workers, reverse=reverse, trace_views=True,
                           worker_occupancy=occupancy, changing_allowance=args.changing_allowance,
                           native_scheduling=args.native_scheduling, submission_executor=executor,
                           timeout=300 if args.native_scheduling else 120)
                frequency, rows, workers = read_scheduling_samples(log, occupancy, args.changing_allowance)
                counts.add(workers)
                workload[executor] = rows
                replay = scheduling_timings(frequency, rows)
                replays[executor].append(replay)
                dispatch[executor].append(submission_samples(log, recording_samples(log, replay), executor))
                if args.native_scheduling:
                    native[executor].append(native_scheduling_samples(log, replay))

            context = f'{output}: block {block}, runs {first_run} and {first_run + 1}'
            count, changes = compare_scheduling_work(workload[False], workload[True], context)
            matched += count
            batch_changes += changes

    if len(counts) != 1:
        raise ValueError('worker count changed across executor replay rounds')
    workers = counts.pop()
    print(f'{args.rounds} caller/executor/executor/caller blocks. {workers} pool workers, '
          f'{workers * occupancy // 100} held. {matched:,} matched ticks, {batch_changes:,} different batch counts.')
    report_executor_ticks(replays[False], replays[True], modes)
    for executor, label in ((False, 'Caller'), (True, 'Executor')):
        report_submission_trace(dispatch[executor], modes, executor)
        if native[executor]:
            report_native_scheduling(native[executor], modes, label)
    if native[False]:
        report_paired_native(native[False], native[True], modes)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('compiler', type=Path)
    parser.add_argument('output', type=Path)
    parser.add_argument('--scenario', choices=('scheduling', 'cadence', 'handoff', 'sparse-world', 'family', 'transforms', 'deformation',
                                              'morphs', 'queue-boundary', 'record-layout', 'native-encoding',
                                              'view-retirement'), default='scheduling')
    parser.add_argument('--rounds', type=int, help='number of replay rounds (default 8) or A/B/B/A blocks (default 1)')
    parser.add_argument('--trace-views', action='store_true', help='measure view stages and host partition scheduling')
    submission = parser.add_mutually_exclusive_group()
    submission.add_argument('--submission-executor', action='store_true',
                            help='pin hosted view submissions to a dedicated executor in the scheduling replay')
    submission.add_argument('--compare-submission-executors', action='store_true',
                            help='compare caller and executor submission in matched A/B/B/A scheduling blocks')
    parser.add_argument('--native-scheduling', action='store_true',
                        help='trace render recording and ticket completion on headless Vulkan')
    parser.add_argument('--native-cadence', action='store_true', help='pace cadence at 60 Hz and poll native Vulkan tickets')
    parser.add_argument('--native-family', action='store_true', help='replay the view families and observe tickets on headless Vulkan')
    parser.add_argument('--sparse-reader-cadence', action='store_true',
                        help='poll four sparse world mirrors every 1, 2, 4 and 8 ticks')
    parser.add_argument('--cadence-gaps', action='store_true', help='skip two groups of host wakes during the cadence replay')
    parser.add_argument('--cadence-contention', action='store_true',
                        help='compare secondary view ordering with aligned refreshes and one available slot')
    parser.add_argument('--cadence-budget-pause', action='store_true',
                        help='suspend secondary admissions for 24 ticks and report recovery')
    cadence_bursts = parser.add_mutually_exclusive_group()
    cadence_bursts.add_argument('--cadence-budget-bursts', action='store_true',
                                help='compare regular secondary slots with bursts on and after aligned deadlines')
    cadence_bursts.add_argument('--cadence-recovery-bursts', action='store_true',
                                help='redistribute eight secondary slots across the first eight wakes after a 24-tick pause')
    parser.add_argument('--retirement-stalls', action='store_true',
                        help='pause view admissions and correlate consecutive replaced requests')
    parser.add_argument('--workers', type=int, default=3, help='runtime pool worker ceiling')
    parser.add_argument('--worker-occupancy', type=int, choices=(0, 50, 90),
                        help='hold this percentage of pool workers in the scheduling or native encoding replay')
    parser.add_argument('--changing-allowance', action='store_true',
                        help='compare a changing host allowance with fixed scheduling controls')
    args = parser.parse_args()
    if args.rounds is None:
        args.rounds = 1 if args.compare_submission_executors else 8
    if args.rounds < 1 or args.workers < 1:
        parser.error('rounds and workers must be positive')
    if args.trace_views and args.scenario != 'scheduling':
        parser.error('--trace-views requires the scheduling scenario')
    if args.worker_occupancy is not None and args.scenario not in ('scheduling', 'native-encoding'):
        parser.error('--worker-occupancy requires scheduling or native-encoding')
    if args.changing_allowance and args.scenario != 'scheduling':
        parser.error('--changing-allowance requires scheduling')
    if args.submission_executor and args.scenario != 'scheduling':
        parser.error('--submission-executor requires the scheduling scenario')
    if args.compare_submission_executors and args.scenario != 'scheduling':
        parser.error('--compare-submission-executors requires the scheduling scenario')
    if args.native_scheduling and args.scenario != 'scheduling':
        parser.error('--native-scheduling requires the scheduling scenario')
    if args.native_cadence and args.scenario != 'cadence':
        parser.error('--native-cadence requires the cadence scenario')
    if args.native_family and args.scenario != 'family':
        parser.error('--native-family requires the family scenario')
    if args.sparse_reader_cadence and args.scenario != 'sparse-world':
        parser.error('--sparse-reader-cadence requires the sparse-world scenario')
    if args.cadence_gaps and args.scenario != 'cadence':
        parser.error('--cadence-gaps requires the cadence scenario')
    if args.cadence_contention and args.scenario != 'cadence':
        parser.error('--cadence-contention requires the cadence scenario')
    if args.cadence_budget_pause and args.scenario != 'cadence':
        parser.error('--cadence-budget-pause requires the cadence scenario')
    if args.cadence_budget_bursts and args.scenario != 'cadence':
        parser.error('--cadence-budget-bursts requires the cadence scenario')
    if args.cadence_recovery_bursts and args.scenario != 'cadence':
        parser.error('--cadence-recovery-bursts requires the cadence scenario')
    if args.retirement_stalls and args.scenario != 'view-retirement':
        parser.error('--retirement-stalls requires the view-retirement scenario')
    output = args.output.resolve()
    output.mkdir(parents=True, exist_ok=True)
    artifact = build(args.compiler.resolve(), output, args.scenario)

    if args.compare_submission_executors:
        compare_submission_executors(artifact, output, args)
        return

    if args.scenario in ('cadence', 'view-retirement'):
        log = output / f'{args.scenario}.log'
        run_replay(artifact, log, args.workers, native_cadence=args.native_cadence, cadence_gaps=args.cadence_gaps,
                   cadence_contention=args.cadence_contention, cadence_budget_pause=args.cadence_budget_pause,
                   retirement_stalls=args.retirement_stalls, cadence_budget_bursts=args.cadence_budget_bursts,
                   cadence_recovery_bursts=args.cadence_recovery_bursts)
        rows = [line for line in log.read_text(encoding='utf-8').splitlines() if line.startswith('| ')]
        if rows:
            print('\n'.join(rows).replace('\n| Mode |', '\n\n| Mode |'))
        return

    replays = []
    traces = []
    recordings = []
    submissions = []
    estimates = []
    view_stages = []
    native_timings = []
    counts = set()
    trace_views = args.trace_views or args.native_scheduling
    for round_index in range(args.rounds):
        log = output / f'replay-{round_index + 1:02}.log'
        run_replay(artifact, log, args.workers, reverse=round_index % 2, trace_views=trace_views,
                   worker_occupancy=args.worker_occupancy, changing_allowance=args.changing_allowance,
                   native_scheduling=args.native_scheduling, submission_executor=args.submission_executor,
                   native_family=args.native_family, sparse_reader_cadence=args.sparse_reader_cadence)
        if args.scenario == 'handoff':
            replays.append(handoff_samples(log))
        elif args.scenario == 'sparse-world':
            read_sparse = sparse_cadence_samples if args.sparse_reader_cadence else sparse_world_samples
            replays.append(read_sparse(log))
        elif args.scenario == 'family':
            replays.append(family_samples(log, args.native_family))
        elif args.scenario == 'transforms':
            replays.append(transform_samples(log))
        elif args.scenario == 'deformation':
            replays.append(rig_samples(log))
        elif args.scenario == 'morphs':
            replays.append(morph_samples(log))
        elif args.scenario == 'queue-boundary':
            replays.append(prefix_samples(log))
        elif args.scenario == 'record-layout':
            replays.append(record_layout_samples(log))
        elif args.scenario == 'native-encoding':
            replays.append(encoding_samples(log, args.worker_occupancy))
        else:
            replay, workers = samples(log, args.worker_occupancy, args.changing_allowance)
            replays.append(replay)
            counts.add(workers)
            if trace_views:
                traces.append(partition_samples(log, replay))
                recordings.append(recording_samples(log, replay))
                submissions.append(submission_samples(log, recordings[-1], args.submission_executor))
                estimates.append(recording_estimates(log, replay))
                view_stages.append(view_stage_samples(log, replay))
            if args.native_scheduling:
                native_timings.append(native_scheduling_samples(log, replay))

    if args.scenario == 'handoff':
        print(f'{len(replays)} rounds. Median of run p50 / p99 in microseconds.')
        report(replays, HANDOFF_MODES, HANDOFF_TIMINGS)
        return

    if args.scenario == 'sparse-world':
        report_sparse = report_sparse_cadence if args.sparse_reader_cadence else report_sparse_world
        report_sparse(replays)
        return

    if args.scenario == 'family':
        report_family(replays, args.native_family)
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
    if args.scenario == 'queue-boundary':
        report_prefix(replays)
        return
    if args.scenario == 'record-layout':
        report_record_layout(replays)
        return

    if args.scenario == 'native-encoding':
        report_encoding(replays)
        return

    if len(counts) != 1:
        raise ValueError('worker count changed across replay rounds')
    workers = counts.pop()
    prefix = f'{workers} runtime workers, {len(replays)} rounds.'
    if args.worker_occupancy is not None:
        held = workers * args.worker_occupancy // 100
        prefix += f' Occupied workers {held}/{workers}.'
    modes = CHANGING_ALLOWANCE_MODES if args.changing_allowance else MODES
    if args.worker_occupancy is not None or args.changing_allowance:
        print(f'{prefix} Median of run p50 / p95 / p99 in microseconds.')
        report(replays, modes, percentiles=(0.5, 0.95, 0.99))
    else:
        print(f'{prefix} Median of run p50 / p99 in microseconds.')
        report(replays, modes)
    if args.changing_allowance:
        report_allowance_pairs(replays, workers)
    if traces:
        report_partitions(traces, modes)
        report_view_preparation(view_stages, modes)
        report_recording_trace(recordings, modes)
        report_submission_trace(submissions, modes, args.submission_executor)
        report_recording_estimates(estimates, modes)
    if native_timings:
        report_native_scheduling(native_timings, modes)


if __name__ == '__main__':
    main()
