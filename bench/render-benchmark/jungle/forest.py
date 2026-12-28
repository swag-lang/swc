#!/usr/bin/env python3
"""Compare dense forest views at fixed residency windows in differently sized Prism packs."""

import argparse
import json
import math
from pathlib import Path
import statistics
import sys
import tempfile
import time

import fixture
from run import digest, distribution, execute, profile, records


VIEWS = ('ground', 'canopy', 'panorama', 'return')
RADIUS_SHIFTS = (0, 1, 2, 0)


def tail_distribution(values):
    ordered = sorted(values)
    result = distribution(ordered)
    result['p99'] = ordered[math.ceil(0.99 * len(ordered)) - 1] if ordered else None
    return result


def read_views(log, frames, window, mesh_limit, image_limit, prefix, capture=True):
    warm, = records(log, 'warm')
    frame_offset = int(warm['frames'])
    samples = list(records(log, 'sample'))
    timestamps = {int(row['frame']) - frame_offset: row for row in records(log, 'gpu')}
    declarations = list(records(log, 'view'))
    endings = list(records(log, 'view_end'))
    if len(declarations) != len(VIEWS) or len(endings) != len(VIEWS):
        raise ValueError(f'{prefix.name} did not finish its view sequence')
    views = {}
    for index, name in enumerate(VIEWS):
        declared, ended = declarations[index], endings[index]
        start = index * frames
        radius = window << RADIUS_SHIFTS[index]
        if (declared != {'name': name, 'first': str(start), 'count': str(frames), 'radius': str(radius)}
                or ended['name'] != name):
            raise ValueError(f'{prefix.name} reported a different window for {name}')
        rows = samples[start:start + frames]
        expected = (2 * radius + 1) ** 2
        if not all(int(row['frame']) == start + i and int(row['wanted']) == expected
                   for i, row in enumerate(rows)):
            raise ValueError(f'{prefix.name} did not visit every sample of the {name} window')

        def values(key):
            return [int(row[key]) for row in rows]

        if not all(math.isfinite(float(timestamps[i]['total_ms'])) and float(timestamps[i]['total_ms']) > 0
                   for i in range(start, start + frames)):
            raise ValueError(f'{prefix.name} reported an unusable timestamp in the {name} window')
        if values('missing')[-1] or values('instances')[-1] <= expected or not values('triangles')[-1]:
            raise ValueError(f'{prefix.name} ended {name} with missing cells or no drawn forest')
        if max(values('mesh_bytes')) > mesh_limit or max(values('image_bytes')) > image_limit:
            raise ValueError(f'{prefix.name} exceeded a logical residency budget in {name}')
        image = prefix.with_name(f'{prefix.name}-{name}.png')
        if capture and not image.is_file():
            raise ValueError(f'{prefix.name} did not save its {name} view')
        moving = range(max(2, frames // 2))
        settled = [i for i in range(moving.stop, frames) if not int(rows[i]['missing'])]

        def intervals(indices):
            return {
                'cpu_ms': tail_distribution(float(timestamps[start + i]['cpu_ms']) for i in indices),
                'gpu_ms': tail_distribution(float(timestamps[start + i]['total_ms']) for i in indices),
                'world_update_ms': tail_distribution(int(rows[i]['update_us']) / 1000 for i in indices),
            }

        moving_stats = intervals(moving)
        settled_stats = intervals(settled)
        views[name] = {
            'camera_height_m': float(ended['eye_y']), 'camera_distance_m': float(ended['distance']),
            'visible_cells': expected, 'instances_final': values('instances')[-1],
            'missing_cell_frames': sum(count > 0 for count in values('missing')),
            'cells_requested': sum(values('entered')), 'cells_removed': sum(values('left')),
            'mesh_peak_bytes': max(values('mesh_bytes')), 'texture_peak_bytes': max(values('image_bytes')),
            'resident_regions_peak': max(values('pages')), 'pending_regions_peak': max(values('pending_pages')),
            'retiring_peak_bytes': max(values('retiring_bytes')),
            'device_used_peak_bytes': max(values('device_used_bytes')),
            'device_allocated_peak_bytes': max(values('device_allocated_bytes')),
            'device_budget_denials': values('device_budget_denials')[-1],
            'triangles': distribution(values('triangles')),
            'shadow_triangles': distribution(values('shadow_triangles')),
            'proxy_cells_final': values('proxy_cells')[-1],
            'render_ms': tail_distribution(float(timestamps[i]['total_ms']) for i in range(start, start + frames)),
            'settled_render_ms': settled_stats['gpu_ms'],
            'cell_reads_ms': distribution([value / 1000 for value in values('read_us') if value]),
            'world_update_ms': distribution([value / 1000 for value in values('update_us')]),
            'moving': moving_stats,
            'settled': settled_stats,
            'image': image.name if capture else None,
        }
    if (views['return']['instances_final'] != int(warm['visible_placements'])
            or not views['return']['cells_removed']):
        raise ValueError(f'{prefix.name} did not restore its ground window')
    return views


def compare_sizes(cases):
    base = min(cases, key=lambda case: case['side'])
    comparisons = []
    for case in cases:
        if case is base:
            continue
        for mode in ('cold', 'warm', 'shared'):
            left = {run['repeat']: run for run in base['runs'] if run['cache_mode'] == mode}
            right = {run['repeat']: run for run in case['runs'] if run['cache_mode'] == mode}
            repeats = [i for i in sorted(left.keys() & right.keys())
                       if left[i]['cache_preexisting'] == right[i]['cache_preexisting']]
            for name in VIEWS:
                ratios = []
                for repeat in repeats:
                    a = left[repeat]['views'][name]['settled']['cpu_ms']['p95']
                    b = right[repeat]['views'][name]['settled']['cpu_ms']['p95']
                    if a and b is not None:
                        ratios.append(b / a)
                if ratios:
                    ratio = statistics.median(ratios)
                    comparisons.append({'baseline_side': base['side'], 'side': case['side'], 'cache': mode,
                                        'view': name, 'matched_trials': len(ratios),
                                        'settled_cpu_p95_ratio': ratio, 'exceeds_10_percent': ratio > 1.10})
    return comparisons


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--driver', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--sides', type=int, nargs='+', default=[24, 128], help='World side lengths in 24 m cells')
    parser.add_argument('--density', type=float, default=1.0, help='Scale the canopy and understory densities')
    parser.add_argument('--window', type=int, default=2, help='Ground view radius in cells, doubled for each wider view')
    parser.add_argument('--frames-per-view', type=int, default=24)
    parser.add_argument('--warm-frames', type=int, default=16)
    parser.add_argument('--width', type=int, default=1280)
    parser.add_argument('--height', type=int, default=720)
    parser.add_argument('--mesh-error', type=float, default=2.0)
    parser.add_argument('--mesh-budget-mib', type=int, default=128)
    parser.add_argument('--image-budget-mib', type=int, default=16)
    parser.add_argument('--no-shadows', action='store_true')
    parser.add_argument('--no-wind', action='store_true')
    parser.add_argument('--no-proxies', action='store_true')
    parser.add_argument('--masked-crown', action='store_true', help='Import alpha-tested leaves for the Emerald crown')
    parser.add_argument('--no-captures', action='store_true', help='Skip image readback after each view')
    parser.add_argument('--repeats', type=int, default=1)
    parser.add_argument('--cache-mode', choices=('shared', 'paired'), default='shared',
                        help='Use one shared cache or pair empty and warm Prism caches in each trial')
    parser.add_argument('--allow-software', action='store_true')
    parser.add_argument('--validation', action='store_true')
    args = parser.parse_args()
    if (len(set(args.sides)) != len(args.sides)
            or not 1 <= args.window <= 12
            or any(not 16 <= side <= 128 or side % 2 or side // 2 <= args.window * 4 + 2 for side in args.sides)):
        parser.error('give distinct even world sides from 16 to 128 cells that fit the widest window')
    if (not 0 < args.density <= 4 or not 0 <= args.mesh_error < math.inf or not 4 <= args.frames_per_view <= 360
            or min(args.width, args.height, args.warm_frames, args.mesh_budget_mib, args.image_budget_mib, args.repeats) < 1):
        parser.error('give positive dimensions, warmup and budgets, a finite mesh error and 4 to 360 frames per view')

    driver = args.driver.resolve(strict=True)
    output = args.output.resolve()
    output.mkdir(parents=True, exist_ok=True)
    report = output / 'report.json'
    result = {key: value for key, value in vars(args).items() if key not in ('driver', 'output')}
    result.update(shadows=not args.no_shadows, wind=not args.no_wind, proxies=not args.no_proxies, cases=[])
    del result['no_shadows'], result['no_wind'], result['no_proxies']
    catalog = output / 'forest.glb'
    fixture.generate(catalog, forest=True, forest_lods=True, masked_crown=args.masked_crown)
    result['catalog_sha256'] = digest(catalog)
    common = ('-forest-density', args.density, '-forest-window', args.window, '-forest-frames', args.frames_per_view,
              '-width', args.width, '-height', args.height, '-warm-frames', args.warm_frames,
              '-mesh-error', args.mesh_error, '-mesh-budget-mi-b', args.mesh_budget_mib,
              '-image-budget-mi-b', args.image_budget_mib,
              '-shadows', str(not args.no_shadows).lower(), '-wind', str(not args.no_wind).lower(),
              '-forest-proxies', str(not args.no_proxies).lower(),
              '-forest-capture', str(not args.no_captures).lower(),
              '-allow-software', str(args.allow_software).lower(), '-validation', str(args.validation).lower())
    expected_frames = args.frames_per_view * len(VIEWS)
    baseline = {}
    adapter = None
    for side in args.sides:
        pack = output / f'forest-{side}.swagpack'
        print(f'Cooking forest {side} × {side} cells', flush=True)
        started = time.monotonic()
        cook = execute(driver, (catalog, pack, '-cook', 'true', '-forest-side', side, *common),
                       output / f'cook-{side}.log')
        info, = records(cook, 'forest')
        case = {key: int(value) for key, value in info.items() if key != 'density'}
        case.update(pack=pack.name, cook_seconds=time.monotonic() - started, pack_bytes=pack.stat().st_size,
                    pack_sha256=digest(pack), runs=[])
        result['cases'].append(case)
        report.write_text(json.dumps(result, indent=2) + '\n', encoding='utf-8')
        cache = output / 'cache'
        cache.mkdir(exist_ok=True)
        modes = ('cold', 'warm') if args.cache_mode == 'paired' else ('shared',)
        for repeat in range(1, args.repeats + 1):
            trial = Path(tempfile.mkdtemp(prefix=f'{side}-{repeat}-', dir=cache)) if args.cache_mode == 'paired' else cache
            for mode in modes:
                name = str(side) if args.repeats == 1 and mode == 'shared' else f'{side}-{repeat}-{mode}'
                prefix = output / name
                print(f'Rendering forest {name}', flush=True)
                existing = {kind: (trial / kind).is_dir() and any((trial / kind).iterdir())
                            for kind in ('geometry', 'shaders')}
                log = execute(driver, (pack, prefix, '-forest-side', side, *common,
                                       '-mesh-cache', trial / 'geometry', '-shader-cache', trial / 'shaders'),
                              prefix.with_suffix('.log'))
                measured = profile(log, args.allow_software, expected_frames, require_pages=False)
                if not args.no_shadows and 'shadow' not in measured['render']['gpu_pass_ms']:
                    raise ValueError(f'{prefix.name} did not record its shadow pass')
                adapter = adapter or measured['device']
                if measured['device'] != adapter:
                    raise ValueError(f'{prefix.name} selected a different Vulkan device')
                measured.update(cache_preexisting=existing, cache_mode=mode, repeat=repeat)
                measured['views'] = read_views(log, args.frames_per_view, args.window,
                                               args.mesh_budget_mib << 20, args.image_budget_mib << 20,
                                               prefix, capture=not args.no_captures)
                measured['log'] = prefix.with_suffix('.log').name
                for view_name, view in measured['views'].items():
                    instances = view['instances_final']
                    if baseline.setdefault(view_name, instances) != instances:
                        raise ValueError(f'{prefix.name} ended {view_name} with a different number of placements')
                case['runs'].append(measured)
                report.write_text(json.dumps(result, indent=2) + '\n', encoding='utf-8')
    result['settled_size_comparisons'] = compare_sizes(result['cases'])
    report.write_text(json.dumps(result, indent=2) + '\n', encoding='utf-8')
    print(report)


if __name__ == '__main__':
    try:
        main()
    except (OSError, ValueError) as error:
        sys.exit(str(error))
