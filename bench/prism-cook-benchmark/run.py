#!/usr/bin/env python3
"""Run procedural generation and the Prism cold/warm campaign in series."""

import argparse
import json
import os
from pathlib import Path
import platform
import shutil
import statistics
import subprocess
import sys
import tempfile

import numpy as np

from cook_trace import check_trace
from generate import SIZES, sha256

HERE = Path(__file__).resolve().parent


def system_metadata(repo):
    def git(*args):
        return subprocess.check_output(['git', '-C', str(repo), *args], text=True).strip()

    def read(path):
        file = Path(path)
        return file.read_text(encoding='ascii').strip() if file.is_file() else None

    cpuinfo = read('/proc/cpuinfo')
    cpu = next((line.split(':', 1)[1].strip() for line in (cpuinfo or '').splitlines()
                if line.startswith('model name')), platform.processor())
    return dict(revision=git('rev-parse', 'HEAD'), git_status=git('status', '--short', '--untracked-files=normal'),
                system=platform.platform(), cpu=cpu, logical_cpus=os.cpu_count(),
                visible_cpus=len(os.sched_getaffinity(0)) if hasattr(os, 'sched_getaffinity') else None,
                cpu_quota=read('/sys/fs/cgroup/cpu.max'), memory_limit=read('/sys/fs/cgroup/memory.max'),
                python=platform.python_version(), numpy=np.__version__)


def summarize(values):
    return dict(n=len(values), median=statistics.median(values), minimum=min(values), maximum=max(values),
                sample_stdev=statistics.stdev(values) if len(values) > 1 else None)


def summarize_generation(runs):
    return dict(stages={stage: {unit: summarize([run['stages'][stage][unit] for run in runs])
                               for unit in ('wall_s', 'cpu_s')} for stage in runs[0]['stages']},
                peak_rss_kib=summarize([run['peak_rss_kib'] for run in runs]))


def generate_matrix(args, output, env):
    matrix = [(size, False) for size in args.sizes]
    matrix.extend((size, True) for size in args.sizes if size == 1_000_000)
    files = []
    for size, extended in matrix:
        name = f"arch-{size}{'-extended' if extended else ''}"
        runs = []
        command = [sys.executable, str(HERE / 'generate.py'), '--triangles', str(size)]
        if extended:
            command.append('--extended')
        for rep in range(args.repetitions):
            with tempfile.TemporaryDirectory(dir=output, prefix='generation-') as repeat_path:
                destination = output if rep == 0 else Path(repeat_path)
                process = subprocess.run([*command, str(destination)], env=env, text=True, check=True,
                                         stdout=subprocess.PIPE)
                run = json.loads(process.stdout)
                if runs and run['files'] != runs[0]['files']:
                    raise RuntimeError(f'non-reproducible source {name}, repetition {rep + 1}')
                runs.append(run)
                print(f'{name} generation {rep + 1}/{args.repetitions}', flush=True)
        files.append(dict(name=name, command=[*command, '<destination>'], runs=runs,
                          summary=summarize_generation(runs)))
    if args.render:
        size = 1_000_000 if 1_000_000 in args.sizes else args.sizes[0]
        subprocess.run([args.render, '-b', '-t', '2', '--python-exit-code', '1', '-P', str(HERE / 'render.py'),
                        '--', str(output / f'arch-{size}.gltf'), str(output / 'views')], env=env, check=True)
    return files


def cache_bytes(cache):
    paths = list(cache.rglob('*'))
    if any(path.is_symlink() for path in paths):
        raise ValueError(f'found a symlink inside isolated cache {cache}')
    return sum(path.stat().st_size for path in paths if path.is_file())


def call_probe(executable, args, env, source, cache, run_dir, pass_name, source_stats, run_name=None, cut_dir=None):
    log_stem = run_name or pass_name
    trace_path = run_dir / f'{log_stem}.json'
    command = [executable, *args.probe_arg, '--source', str(source), '--cache', str(cache),
               '--threads', str(args.threads), '--pass', pass_name, '--trace', str(trace_path), '--timeout', str(args.timeout)]
    if cut_dir:
        command.extend(('--cut-output', str(cut_dir)))
    with (run_dir / f'{log_stem}.log').open('x', encoding='utf-8') as log:
        subprocess.run(command, env=env, stdout=log, stderr=subprocess.STDOUT, check=True, timeout=args.timeout + 60)
    trace = json.loads(trace_path.read_text(encoding='utf-8'))
    check_trace(trace, pass_name, cache, source_stats['geometry_sha256'], source_stats['triangles'], args.threads)
    return dict(command=command, cache_bytes=cache_bytes(cache), trace=trace)


def cook_matrix(executable, args, output, env, meshes):
    campaign = []
    for mesh in meshes:
        name = mesh['name']
        source = args.source if args.source else output / f'{name}.gltf'
        stats = mesh['runs'][0]
        mesh_dir = output / name
        mesh_dir.mkdir()
        runs = []
        for rep in range(args.repetitions):
            run_dir = mesh_dir / f'cook-{rep + 1}'
            cache = run_dir / 'cache'
            cache.mkdir(parents=True)
            cold = call_probe(executable, args, env, source, cache, run_dir, 'cold', stats)
            if cold['cache_bytes'] == 0:
                raise ValueError('cold cook produced no cache data')
            warm = call_probe(executable, args, env, source, cache, run_dir, 'warm', stats)
            if cold['trace']['hierarchy'] != warm['trace']['hierarchy']:
                raise ValueError('warm reload published a different hierarchy')
            runs.append(dict(cold=cold, warm=warm))
            print(f'{name} cook {rep + 1}/{args.repetitions}', flush=True)
        summaries = {}
        for name_pass in ('cold', 'warm'):
            entries = [run[name_pass] for run in runs]
            traces = [entry['trace'] for entry in entries]
            metrics = {key: summarize([trace[key] for trace in traces]) for key in ('wall_s', 'cpu_s', 'peak_rss_kib')}
            metrics['cache_bytes'] = summarize([entry['cache_bytes'] for entry in entries])
            metrics['stages'] = {
                stage: {key: summarize([trace['stages'][stage][key] for trace in traces]) for key in ('wall_s', 'cpu_s')}
                for stage in traces[0]['stages'] if all(stage in trace['stages'] for trace in traces)
            }
            summaries[name_pass] = metrics
        campaign.append(dict(name=name, runs=runs, summary=summaries))
        if args.quality and not stats['extended'] and args.quality_size in (None, stats['triangles']):
            run_dir = mesh_dir / 'cook-1'
            cuts = mesh_dir / 'cuts'
            cuts.mkdir()
            export = call_probe(executable, args, env, source, run_dir / 'cache', run_dir, 'warm', stats,
                                run_name='export', cut_dir=cuts)
            if export['trace']['hierarchy'] != runs[0]['cold']['trace']['hierarchy']:
                raise ValueError('cut export loaded a different hierarchy')
            subprocess.run([sys.executable, str(HERE / 'quality.py'), str(source), str(cuts / 'cuts.json'),
                            str(mesh_dir / 'quality.json'), '--threads', str(args.threads)], env=env, check=True)
    return campaign


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('output', type=Path, help='fresh local artifact directory outside the repository')
    parser.add_argument('--repo', type=Path, default=HERE.parent.parent)
    inputs = parser.add_mutually_exclusive_group()
    inputs.add_argument('--sizes', type=int, nargs='+', choices=SIZES)
    inputs.add_argument('--source', type=Path, help='recook a generated glTF and its adjacent BIN and JSON files')
    parser.add_argument('--repetitions', type=int, default=3)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument('--meshes-only', action='store_true', help='measure only generation and validation')
    mode.add_argument('--probe', help='instrumented Prism Release probe executable')
    parser.add_argument('--probe-arg', action='append', default=[])
    parser.add_argument('--threads', type=int, default=1, help='Prism worker threads')
    parser.add_argument('--timeout', type=float, default=7200, help='maximum seconds per probe process')
    parser.add_argument('--quality', action='store_true', help='export cuts in a separate warm pass and measure quality')
    parser.add_argument('--quality-size', type=int, choices=SIZES, help='limit cut quality to this source resolution')
    parser.add_argument('--render', metavar='BLENDER', help='Blender executable for the three source views')
    args = parser.parse_args()
    if min(args.repetitions, args.threads, args.timeout) <= 0:
        parser.error('repetitions, threads and timeout must be positive')
    if args.quality and not args.probe:
        parser.error('--quality requires a Prism probe with cut export')
    executable = shutil.which(args.probe) if args.probe else None
    if args.probe and executable is None:
        parser.error(f'Prism Release probe executable not found: {args.probe}')
    if args.source:
        args.source = args.source.resolve()
        if args.source.suffix != '.gltf' or not args.probe or args.render:
            parser.error('--source requires a generated glTF and --probe, without --render')
        stats = json.loads(args.source.with_suffix('.json').read_text(encoding='utf-8'))
        for path in (args.source, args.source.with_suffix('.bin')):
            if sha256(path) != stats['files'][path.name]['sha256']:
                parser.error(f'source fingerprint mismatch: {path}')
        args.sizes = [stats['triangles']]
    else:
        args.sizes = sorted(set(args.sizes or SIZES))
    if args.quality_size is not None and (not args.quality or args.quality_size not in args.sizes):
        parser.error('--quality-size must be among --sizes')
    output = args.output.resolve()
    repo = args.repo.resolve()
    if output.is_relative_to(repo):
        parser.error('select an output directory outside the repository')
    system = system_metadata(repo)
    output.mkdir(parents=True, exist_ok=False)
    env = dict(os.environ, OPENBLAS_NUM_THREADS='1', OMP_NUM_THREADS='1', MKL_NUM_THREADS='1')
    meshes = ([dict(name=args.source.stem, runs=[stats])] if args.source else generate_matrix(args, output, env))
    report = dict(command=[sys.executable, *sys.argv], environment=system, generation_threads=1, sources=meshes)
    if args.source:
        (output / 'source.json').write_text(json.dumps(dict(path=str(args.source), stats=stats), indent=2) + '\n',
                                            encoding='utf-8')
    else:
        (output / 'generation.json').write_text(json.dumps(report, indent=2) + '\n', encoding='utf-8')
    if executable:
        runs = cook_matrix(str(Path(executable).absolute()), args, output, env, meshes)
        measured = dict(command=report['command'], environment=system, threads=args.threads, sources=runs)
        (output / 'cook.json').write_text(json.dumps(measured, indent=2) + '\n', encoding='utf-8')


if __name__ == '__main__':
    main()
