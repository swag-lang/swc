#!/usr/bin/env python3
"""Cook and replay the official Prism jungle fixture with both shader languages."""

import argparse
import collections
import hashlib
import json
import math
from pathlib import Path
import statistics
import subprocess
import sys

import fixture


def records(log, kind):
    prefix = kind + ' '
    for line in log.splitlines():
        if line.startswith(prefix):
            yield dict(token.split('=', 1) for token in line[len(prefix):].split())


def distribution(values):
    ordered = sorted(values)
    if not ordered:
        return {'samples': 0, 'p50': None, 'p95': None, 'max': None}
    return {'samples': len(ordered), 'p50': statistics.median(ordered),
            'p95': ordered[math.ceil(0.95 * len(ordered)) - 1], 'max': ordered[-1]}


def digest(path):
    code = hashlib.sha256()
    with path.open('rb') as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b''):
            code.update(chunk)
    return code.hexdigest()


def execute(driver, arguments, log):
    with log.open('w', encoding='utf-8') as stream:
        process = subprocess.run([str(driver), *map(str, arguments)], cwd=log.parent,
                                 stdout=stream, stderr=subprocess.STDOUT)
    if process.returncode:
        raise SystemExit(f'{log.name} exited with code {process.returncode}. Read {log}.')
    return log.read_text(encoding='utf-8', errors='replace')


def profile(log, software_allowed, expected_frames, *, require_pages=True, require_turnover=True):
    run, = records(log, 'run')
    end, = records(log, 'finish')
    warm, = records(log, 'warm')
    device, = (line[7:] for line in log.splitlines() if line.startswith('device '))
    frames = list(records(log, 'sample'))
    gpu = list(records(log, 'gpu'))
    if run['software'] == 'true' and not software_allowed:
        raise ValueError(f'The Vulkan device uses software rasterization: {device}')
    if len(frames) != expected_frames or int(end['motion']) != expected_frames:
        raise ValueError('The camera replay did not complete')
    if len(gpu) != expected_frames:
        raise ValueError(f'The renderer published {len(gpu)} of {expected_frames} motion timestamps')
    indices = [int(value['frame']) for value in gpu]
    first = int(warm['frames'])
    if indices != list(range(first, first + expected_frames)):
        raise ValueError('The GPU timestamps do not belong to the full motion interval')
    if any(int(end[key]) for key in ('fallbacks', 'validation_messages', 'teardown_pages_after',
                                     'teardown_image_after', 'teardown_mesh_bytes')):
        raise ValueError('The driver reported a shader fallback, Vulkan diagnostic or remaining cell residency')
    if any(int(row['mesh_failed']) or int(row['image_failed']) for row in frames):
        raise ValueError('An asset failed while moving')

    def numbers(key):
        return [int(row[key]) for row in frames]

    def milliseconds(key):
        return distribution([value / 1000 for value in numbers(key)])

    readiness = [row for row in records(log, 'ready') if int(row['first']) >= 0 and int(row['frame']) < expected_frames]
    per_pass = collections.defaultdict(collections.Counter)
    for line in log.splitlines():
        if line.startswith('pass frame='):
            head, raw_ms = line.rsplit(' ms=', 1)
            head, name = head.split(' name=', 1)
            per_pass[name][int(head.removeprefix('pass frame='))] += float(raw_ms)
    loaded = max(numbers('page_in')) - numbers('page_in')[0]
    released = max(numbers('page_out')) - numbers('page_out')[0]
    if not all((max(numbers('triangles')), max(numbers('mesh_bytes')), max(numbers('image_bytes')))):
        raise ValueError('The replay did not exercise asset residency')
    if require_turnover and not (sum(numbers('entered')) and sum(numbers('left'))):
        raise ValueError('The replay did not exercise cell turnover')
    if require_pages and (not loaded or not max(numbers('pages'))):
        raise ValueError('The replay did not exercise cluster page churn')
    return {
        'device': device,
        'software': run['software'] == 'true',
        'language': run['language'].split('.')[-1],
        'shader_compiles': int(end['shader_compiles']),
        'frames': expected_frames,
        'gpu_timed_frames': len(gpu),
        'resident': {'mesh_peak_bytes': max(numbers('mesh_bytes')), 'texture_peak_bytes': max(numbers('image_bytes')),
                     'retirement_peak_bytes': max(numbers('retiring_bytes')), 'instances_peak': max(numbers('instances')),
                     'pages_peak': max(numbers('pages')), 'pending_pages_peak': max(numbers('pending_pages'))},
        'streaming': {'mesh_stored_bytes_read': numbers('mesh_reads')[-1] - numbers('mesh_reads')[0],
                      'image_stored_bytes_read': numbers('image_reads')[-1] - numbers('image_reads')[0],
                      'cell_requests': sum(numbers('entered')), 'cell_removals': sum(numbers('left')),
                      'cell_requests_ready': len(readiness), 'cluster_pages_loaded': loaded,
                      'cluster_pages_released': released, 'frames_with_missing_visible_cell': sum(v > 0 for v in numbers('missing')),
                      'first_visible_set_ready_us': int(warm['first_ready_us']),
                      'request_to_ready_ms': distribution([int(row['elapsed_us']) / 1000 for row in readiness]),
                      'request_to_ready_frames': distribution([int(row['frame']) - int(row['first']) for row in readiness]),
                      'placement_reads_ms': distribution([v / 1000 for v in numbers('read_us') if v]),
                      'world_update_ms': milliseconds('update_us')},
        'render': {'camera_triangles': distribution(numbers('triangles')), 'renderer_reported_cluster_draws': distribution(numbers('page_draws')),
                   'host_update_submit_ms': milliseconds('submit_us'),
                   'cpu_render_ms': distribution([float(row['cpu_ms']) for row in gpu]),
                   'gpu_frame_ms': distribution([float(row['total_ms']) for row in gpu]),
                   'gpu_pass_ms': {name: distribution(list(values.values())) for name, values in sorted(per_pass.items())}},
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--driver', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--pack', type=Path, help='Reuse this cooked fixture instead of regenerating it')
    parser.add_argument('--still', action='store_true', help='Render the backlit portrait in both shader languages')
    parser.add_argument('--prepare-only', action='store_true', help='Generate the GLB and cook its cells')
    parser.add_argument('--width', type=int, default=1280)
    parser.add_argument('--height', type=int, default=720)
    parser.add_argument('--mesh-error', type=float, default=2.0, help='Projected geometry error in pixels')
    parser.add_argument('--leg-frames', type=int, default=150)
    parser.add_argument('--turn-frames', type=int, default=24)
    parser.add_argument('--warm-frames', type=int, default=24)
    parser.add_argument('--repeats', type=int, default=2)
    parser.add_argument('--allow-software', action='store_true')
    parser.add_argument('--validation', action='store_true')
    parser.add_argument('--no-shadows', action='store_true')
    parser.add_argument('--wind', action='store_true', help='Animate nearby vegetation during the motion replay')
    parser.add_argument('--capture-every', type=int, default=0, help='Save every Nth frame in a separate GLSL replay')
    args = parser.parse_args()
    if min(args.width, args.height, args.warm_frames, args.repeats) < 1 or min(args.leg_frames, args.turn_frames) < 2 or args.capture_every < 0:
        parser.error('give positive dimensions, at least two frames per path segment and at least one repeat')
    if args.still and (args.prepare_only or args.capture_every):
        parser.error('--still needs a render without a camera replay')
    if args.prepare_only and args.pack:
        parser.error('--prepare-only needs a new fixture')
    output = args.output.resolve()
    output.mkdir(parents=True, exist_ok=True)
    driver = args.driver.resolve(strict=True)
    info = None
    if args.pack:
        pack = args.pack.resolve(strict=True)
    else:
        catalog = output / 'jungle.glb'
        pack = output / 'jungle.swagpack'
        print('Generating the jungle catalog and cooking its placement cells', flush=True)
        fixture.generate(catalog)
        log = execute(driver, (catalog, pack, '-cook', 'true'), output / 'cook.log')
        info, = records(log, 'fixture')
        info = {key: int(value) for key, value in info.items()}
        info['catalog_sha256'] = digest(catalog)
    if args.prepare_only:
        print(f'{pack} {digest(pack)}', flush=True)
        return

    def bool_text(value):
        return str(value).lower()

    common = ['-width', args.width, '-height', args.height, '-mesh-error', args.mesh_error, '-leg-frames', args.leg_frames,
              '-turn-frames', args.turn_frames, '-warm-frames', args.warm_frames,
              '-allow-software', bool_text(args.allow_software), '-validation', bool_text(args.validation),
              '-shadows', bool_text(not args.no_shadows), '-wind', bool_text(args.wind)]
    def cache_options(language):
        cache = output / 'cache' / language.lower()
        return ('-shader-cache', cache / 'shaders', '-mesh-cache', cache / 'geometry')

    if args.still:
        for language in ('Glsl', 'Swag'):
            name = f'{language.lower()}-still'
            print(f'Rendering the {language} portrait', flush=True)
            execute(driver, (pack, output / name, '-still', 'true', '-language', language, *common,
                             *cache_options(language)), output / f'{name}.log')
        return

    frame_count = args.leg_frames * 2 + args.turn_frames
    results = {'fixture': info, 'pack_sha256': digest(pack), 'width': args.width, 'height': args.height,
               'leg_frames': args.leg_frames, 'turn_frames': args.turn_frames, 'warm_frames': args.warm_frames,
               'shadows': not args.no_shadows, 'wind': args.wind, 'mesh_error_pixels': args.mesh_error, 'validation': args.validation, 'runs': []}
    report = output / 'report.json'
    for repeat in range(args.repeats):
        order = ('Glsl', 'Swag') if repeat % 2 == 0 else ('Swag', 'Glsl')
        for language in order:
            name = f'{language.lower()}-{repeat + 1}'
            print(f'Rendering {language}, replay {repeat + 1}', flush=True)
            cache = cache_options(language)
            warm_shader_cache = cache[1].exists() and any(cache[1].iterdir())
            warm_geometry_cache = cache[3].exists() and any(cache[3].glob('prism-mesh-*.swagpack'))
            log = execute(driver, (pack, output / name, '-language', language, *common, *cache),
                          output / f'{name}.log')
            result = profile(log, args.allow_software, frame_count)
            if result['language'] != language:
                raise ValueError(f'The driver selected {result["language"]}, expected {language}')
            if results['runs'] and result['device'] != results['runs'][0]['device']:
                raise ValueError('A paired replay selected a different Vulkan device')
            result['repeat'] = repeat + 1
            result['warm_shader_cache'] = warm_shader_cache
            result['warm_geometry_cache'] = warm_geometry_cache
            result['log'] = f'{name}.log'
            result['image'] = f'{name}.png'
            results['runs'].append(result)
            report.write_text(json.dumps(results, indent=2) + '\n', encoding='utf-8')
            gpu = result['render']['gpu_frame_ms']
            subject = 'software Vulkan' if result['software'] else 'GPU'
            print(f'{name} {subject} median {gpu["p50"]:.2f} ms, P95 {gpu["p95"]:.2f} ms', flush=True)
    if args.capture_every:
        print('Capturing a separate GLSL replay', flush=True)
        execute(driver, (pack, output / 'jungle', '-language', 'Glsl', '-capture-every', args.capture_every, *common, *cache_options('Glsl')),
                output / 'capture.log')
    print(report)


if __name__ == '__main__':
    try:
        main()
    except (OSError, ValueError) as error:
        sys.exit(str(error))
