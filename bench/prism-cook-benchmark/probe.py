#!/usr/bin/env python3
"""Run the staged Prism Release test and convert its measurements to JSON."""

import argparse
import hashlib
import json
from pathlib import Path
import mmap
import os
import resource
import struct
import subprocess

import numpy as np

from cook_trace import check_trace, require
from generate import sha256

MARK = 'PRISM_BENCH '


def export_cuts(directory, views):
    pages = {}
    with (directory / 'pages.bin').open('rb') as binary, mmap.mmap(binary.fileno(), 0, access=mmap.ACCESS_READ) as data:
        offset = 0
        while offset < len(data):
            cluster, vertices, indices = struct.unpack_from('<III', data, offset)
            offset += 12
            require(cluster not in pages and vertices > 0 and indices > 0 and indices % 3 == 0,
                    'invalid exported cluster record')
            pages[cluster] = (offset, vertices, indices)
            offset += 12 * vertices + 4 * indices
        require(offset == len(data), 'truncated cluster pages')

        selections = {}
        packed = {}
        for path in sorted(directory.glob('*.indices')):
            ids = np.fromfile(path, dtype='<u4')
            require(len(ids) and np.all(ids[1:] > ids[:-1]), f'invalid cluster selection {path.name}')
            key = hashlib.sha256(ids.tobytes()).hexdigest()
            if key not in packed:
                output = f'{path.stem}.npz'
                count_vertices = sum(pages[int(cluster)][1] for cluster in ids)
                count_faces = sum(pages[int(cluster)][2] // 3 for cluster in ids)
                positions = np.empty((count_vertices, 3), dtype='<f4')
                triangles = np.empty((count_faces, 3), dtype='<u4')
                owners = np.empty(count_faces, dtype='<u4')
                vertex, face = 0, 0
                for cluster in ids:
                    start, nv, ni = pages[int(cluster)]
                    nf = ni // 3
                    positions[vertex:vertex + nv] = np.frombuffer(data, '<f4', 3 * nv, start).reshape((-1, 3))
                    local = np.frombuffer(data, '<u4', ni, start + 12 * nv).reshape((-1, 3))
                    require(local.max() < nv, 'decoded page index outside its vertex array')
                    triangles[face:face + nf] = local + vertex
                    owners[face:face + nf] = cluster
                    del local
                    vertex += nv
                    face += nf
                np.savez(directory / output, positions=positions, triangles=triangles, clusters=owners)
                packed[key] = output
            selections[path.stem] = packed[key]
    fixed = {name: path for name, path in selections.items() if name.startswith('fixed-')}
    approach = {name: selections[name] for name, _ in views}
    manifest = dict(cuts=fixed, approach_cuts=approach,
                    approach=[dict(cut=name, distance_m=distance) for name, distance in views])
    (directory / 'cuts.json').write_text(json.dumps(manifest, indent=2) + '\n', encoding='utf-8')


def read_probe(output, pass_name, cache, source):
    events, levels, views = [], [], []
    timings = {}
    memory = {}
    for line in output.splitlines():
        if not line.startswith(MARK):
            continue
        record, payload = line[len(MARK):].split(' ', 1)
        if record == 'event':
            events.append(payload)
        elif record == 'stage':
            name, wall, cpu = payload.split()
            stage = timings.setdefault(name, dict(wall_s=0.0, cpu_s=0.0))
            stage['wall_s'] += int(wall) / 1e9
            stage['cpu_s'] += int(cpu) / 1e9
        elif record == 'counts':
            triangles, threads, clusters, groups, pages, depth = map(int, payload.split())
        elif record == 'memory':
            budget, reserved = map(int, payload.split())
            memory = dict(cook_budget_bytes=budget, peak_cook_reserved_bytes=reserved)
        elif record == 'cut':
            levels.append(int(payload))
        elif record == 'pack':
            pack = Path(payload).resolve()
        elif record == 'view':
            name, distance = payload.split()
            views.append((name, float(distance)))
    require(events and events[-1] == 'observation_complete', 'native test did not observe a published hierarchy')
    require(pack.is_relative_to(cache.resolve()) and pack.is_file(), 'hierarchy pack is outside the isolated cache')
    stats = json.loads(source.with_suffix('.json').read_text(encoding='utf-8'))
    for file, expected in stats['files'].items():
        require(sha256(source.parent / file) == expected['sha256'], f'geometry source changed on disk: {file}')
    return dict(configuration='Release', **{'pass': pass_name}, geometry_sha256=stats['geometry_sha256'],
                input_triangles=triangles, threads=threads, cache_dir=str(cache), events=events,
                **timings.pop('total'), **memory, stages=timings, peak_rss_kib=resource.getrusage(resource.RUSAGE_CHILDREN).ru_maxrss,
                hierarchy=dict(clusters=clusters, groups=groups, pages=pages, depth=depth, cut_triangles=levels,
                               sha256=sha256(pack), pack_bytes=pack.stat().st_size)), views, stats


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--stage', type=Path, required=True)
    parser.add_argument('--source', type=Path, required=True)
    parser.add_argument('--cache', type=Path, required=True)
    parser.add_argument('--threads', type=int, required=True)
    parser.add_argument('--pass', dest='pass_name', required=True, choices=('cold', 'warm'))
    parser.add_argument('--trace', type=Path, required=True)
    parser.add_argument('--cut-output', type=Path)
    parser.add_argument('--cook-memory-budget', type=int, help='renderer CPU cook budget in bytes')
    parser.add_argument('--timeout', type=float, required=True)
    args = parser.parse_args()
    if args.cook_memory_budget is not None and not 0 <= args.cook_memory_budget < 2**64:
        parser.error('--cook-memory-budget must be an unsigned 64-bit byte count')
    stage = args.stage.resolve()
    binary = stage / 'tree/std/.output/prism/test/release/x86_64/prism.test'
    require(binary.is_file(), f'Release probe missing: {binary}')
    cache = args.cache.resolve()
    if args.pass_name == 'cold':
        require(not any(cache.iterdir()), 'cold cache directory is not empty')
    env = dict(os.environ, PRISM_COOK_BENCH_SOURCE=str(args.source.resolve()), PRISM_COOK_BENCH_CACHE=str(cache),
               TMPDIR=str(stage / 'temp'), SWAG_PATH=str(stage / 'tree'), SWAG_RUNTIME_THREADS=str(args.threads),
               PRISM_COOK_BENCH_CUTS=str(args.cut_output.resolve()) if args.cut_output else '',
               PRISM_COOK_BENCH_MEMORY=str(args.cook_memory_budget) if args.cook_memory_budget is not None else '')
    process = subprocess.run([str(binary), 'swag.test', 'swag.test-file=prismcook.benchmark.swg'], cwd=stage,
                             env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=args.timeout)
    print(process.stdout, end='')
    process.check_returncode()
    trace, views, stats = read_probe(process.stdout, args.pass_name, cache, args.source)
    check_trace(trace, args.pass_name, cache, stats['geometry_sha256'], stats['triangles'], args.threads)
    if args.cut_output:
        export_cuts(args.cut_output, views)
    with args.trace.open('x', encoding='utf-8') as stream:
        json.dump(trace, stream, indent=2, allow_nan=False)
        stream.write('\n')


if __name__ == '__main__':
    main()
