#!/usr/bin/env python3
"""Compare streamed whole mips and virtual pages along the same facade route."""

import argparse
import csv
import math
import os
from pathlib import Path
from statistics import median
import subprocess

HERE = Path(__file__).resolve().parent
REPO = HERE.parents[2]
MODES = ('mips', 'pages', 'pages', 'mips')
CYCLE_FRAMES = 80
TELEPORT_FRAME = 64
COLUMNS = (
    'leg', 'mode', 'frame', 'position', 'submit_ms', 'draw_read_ms', 'page_service_ms',
    'rgb_mae', 'texture_bytes', 'device_used_bytes', 'requested', 'published', 'outstanding',
    'mip_deficit', 'fine_coverage',
)


def build(compiler, output):
    module = REPO / 'std/modules/prism'
    command = [
        str(compiler), 'build', '--artifact-kind', 'test', '--module-file', str(module / 'module.swg'),
        '-bc', 'release', '-n', 'prism-texture-motion', '--out-dir', str(output),
    ]
    for path in sorted((module / 'src').rglob('*.swg')) + [HERE / 'texture-motion.swg']:
        command.extend(('--file', str(path)))
    with (output / 'build.log').open('w', encoding='utf-8') as log:
        process = subprocess.run(command, cwd=REPO, stdout=log, stderr=subprocess.STDOUT, check=False)
    if process.returncode:
        raise SystemExit(f'Build failed. See {output / "build.log"}')


def read_replay(log, frames):
    rows = []
    budget = 0
    for line in log.read_text(encoding='utf-8').splitlines():
        if line.startswith('prepare '):
            _, byte_cap, _, _, _ = line.split()
            budget = int(byte_cap)
        elif line.startswith('sample '):
            values = line.split()[1:]
            if len(values) != len(COLUMNS):
                raise ValueError(f'{log}: incomplete row {line}')
            rows.append(dict(zip(COLUMNS, values)))

    if budget <= 0 or len(rows) != len(MODES) * frames:
        raise ValueError(f'{log}: incomplete replay')
    for index, row in enumerate(rows):
        leg, frame = divmod(index, frames)
        if int(row['leg']) != leg or row['mode'] != MODES[leg] or int(row['frame']) != frame:
            raise ValueError(f'{log}: unexpected row order')
        if row['position'] != rows[frame]['position']:
            raise ValueError(f'{log}: the camera routes differ')
        if not 0 < int(row['texture_bytes']) <= budget:
            raise ValueError(f'{log}: the replay breached the texture byte cap')
    return rows, budget


def percentile(values, fraction):
    ordered = sorted(values)
    return ordered[math.ceil(len(ordered) * fraction) - 1]


def report(rows, byte_cap, output):
    with (output / 'samples.csv').open('w', encoding='utf-8', newline='') as stream:
        writer = csv.DictWriter(stream, fieldnames=COLUMNS)
        writer.writeheader()
        writer.writerows(rows)

    print(f'Texture cap {byte_cap:,} B')
    for leg, mode in enumerate(MODES):
        samples = [row for row in rows if int(row['leg']) == leg]
        error = [float(row['rgb_mae']) for row in samples]
        submit = [float(row['submit_ms']) for row in samples]
        draw = [float(row['draw_read_ms']) for row in samples]
        service = [float(row['page_service_ms']) for row in samples]
        peak = max(int(row['texture_bytes']) for row in samples)
        mip_deficit = sum(float(row['mip_deficit']) for row in samples) / len(samples)
        fine_coverage = sum(float(row['fine_coverage']) for row in samples) / len(samples)
        correct = sum(value <= 2 for value in error)
        requested = sum(int(row['requested']) for row in samples)
        published = sum(int(row['published']) for row in samples)
        print(f'{leg + 1} {mode:5} {peak:9,d} B, mean RGB error {sum(error) / len(error):.2f}, '
              f'{correct}/{len(error)} frames at <= 2 RGB error')
        print(f'  mean mip deficit {mip_deficit:.2f}, fine coverage {fine_coverage:.1%}, '
              f'{requested}/{published} pages requested/published')
        recoveries = []
        hold_frames = CYCLE_FRAMES - TELEPORT_FRAME
        for cut in range(TELEPORT_FRAME, len(samples) - hold_frames + 1, CYCLE_FRAMES):
            hold = error[cut:cut + hold_frames]
            recoveries.append(next((i for i, value in enumerate(hold) if value <= 2), None))
        if recoveries:
            delays = ', '.join('missed' if delay is None else str(delay) for delay in recoveries)
            print(f'  frames from teleport to <= 2 RGB error on each hold: {delays}')
        for label, values in [('submit', submit), ('draw/read', draw), ('page service', service)]:
            print(f'  {label:12} p50 {median(values):7.3f}, p95 {percentile(values, .95):7.3f}, '
                  f'p99 {percentile(values, .99):7.3f} ms')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--backend', choices=('cpu', 'vulkan'), default='vulkan')
    parser.add_argument('--frames', type=int, default=300, help='measured frames in each A/B/B/A leg')
    parser.add_argument('--output', type=Path, required=True)
    compiler = 'swc.exe' if os.name == 'nt' else 'swc'
    parser.add_argument('--compiler', type=Path, default=REPO / 'tools/compiler/swc/.output/release' / compiler)
    parser.add_argument('--reuse', action='store_true', help='run an already built replay in the output directory')
    args = parser.parse_args()
    if args.frames < 1:
        parser.error('--frames must be positive')
    output = args.output.resolve()
    output.mkdir(parents=True, exist_ok=True)
    if not args.reuse:
        build(args.compiler.resolve(), output)

    binary = output / ('prism-texture-motion.test.exe' if os.name == 'nt' else 'prism-texture-motion.test')
    env = dict(os.environ, PRISM_TEXTURE_MOTION_BACKEND=args.backend, PRISM_TEXTURE_MOTION_OUTPUT=str(output),
               PRISM_TEXTURE_MOTION_FRAMES=str(args.frames))
    log = output / 'replay.log'
    with log.open('w', encoding='utf-8') as stream:
        process = subprocess.run([str(binary), 'swag.test'], cwd=REPO, env=env, stdout=stream,
                                 stderr=subprocess.STDOUT, check=False)
    if process.returncode:
        raise SystemExit(f'Replay failed. See {log}')
    rows, byte_cap = read_replay(log, args.frames)
    report(rows, byte_cap, output)


if __name__ == '__main__':
    main()
