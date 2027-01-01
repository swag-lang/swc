#!/usr/bin/env python3
"""Compare swc with gcc, clang, rustc and Go on the same kernels.

Each kernel is the same algorithm written once per language in kernels/. The script builds every
kernel with every compiler available on PATH, runs each binary, and prints the best wall time of
the runs in milliseconds together with the last line of output. The runs of the compilers alternate. Use --only verify to compare all fields.
It then measures the compile times with compile_time.py.
Run from a Linux checkout after `python3 tools/tool.py swc`:

    python3 bench/codegen-benchmark/run.py --cpu 2 --runs 5
"""
import argparse
import os
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path

import compile_time

HERE = Path(__file__).resolve().parent
KERNELS = ['nbody', 'matmul', 'matmulT', 'matmulS', 'sieve', 'collatz', 'mandel', 'fib',
           'spectral', 'saxpy', 'cmul', 'imix', 'qsort', 'fnv', 'particles', 'trialdiv', 'reduce', 'bytes',
           'lz', 'json', 'hashmap', 'rays', 'sha256', 'vm', 'paths', 'words', 'blur',
           'fft', 'lu', 'edit', 'queens', 'treap', 'life', 'bigint', 'huffman',
           'base64', 'sudoku', 'raster', 'kmeans', 'regex',
           'noise', 'utf8', 'dct', 'lexer', 'knapsack', 'bvh',
           'radix', 'floyd', 'stencil', 'adpcm', 'aes', 'expr',
           'crc', 'median', 'btree', 'csv',
           'fannkuch', 'trie', 'hull', 'suffix',
           'filter', 'poker', 'coder', 'wrap',
           'reversi', 'cloth', 'resize', 'skin',
           'chacha', 'varint', 'sparse', 'merge', 'label', 'digits', 'yuv']
# tag -> (source language, command prefix)
TOOLS = {
    'gcc-O2': ('c', ['gcc', '-O2']),
    'gcc-O3-v3': ('c', ['gcc', '-O3', '-march=x86-64-v3']),
    'clang-O2': ('c', ['clang', '-O2']),
    'clang-O3-v3': ('c', ['clang', '-O3', '-march=x86-64-v3']),
    'rustc-O': ('rust', ['rustc', '-C', 'opt-level=3']),
    'go': ('go', ['go', 'build']),
}
EXT = {'c': 'c', 'rust': 'rs', 'go': 'go', 'swag': 'swg'}


def build_swag(swc, kernel, work, env, config='release'):
    workspace = work / 'swag-ws'
    if not (workspace / 'modules' / kernel).exists():
        subprocess.run([swc, 'new', 'module', kernel, '--workspace', str(workspace)],
                       check=True, capture_output=True, env=env)
    shutil.copy(HERE / 'kernels' / 'swag' / f'{kernel}.swg', workspace / 'modules' / kernel / 'src' / 'main.swg')
    result = subprocess.run([swc, 'build', '-w', str(workspace), '-m', kernel, '-bc', config],
                            capture_output=True, text=True, env=env)
    exe = workspace / '.output' / kernel / 'executable' / config / 'x86_64' / kernel
    return exe if result.returncode == 0 and exe.exists() else None


def build(tag, kernel, work, swc, env):
    if tag == 'swag':
        return build_swag(swc, kernel, work, env)
    if tag == 'release-safe':
        return build_swag(swc, kernel, work, env, tag)
    language, prefix = TOOLS[tag]
    source = HERE / 'kernels' / language / f'{kernel}.{EXT[language]}'
    exe = work / f'{kernel}.{tag}'
    command = prefix + ['-o', str(exe), str(source)] + (['-lm'] if language == 'c' else [])
    return exe if subprocess.run(command, capture_output=True).returncode == 0 else None


def measure(exes, runs, cpu):
    """Times the executables of one kernel, one run of each in turn, and returns the best time and last line of each.

    The order is reversed every other turn, so that a slow moment of the machine reaches all of them alike.
    """
    best, outputs = {}, {}
    expected = None
    prefix = ['taskset', '-c', str(cpu)] if cpu is not None and shutil.which('taskset') else []
    order = list(exes)
    for run in range(runs):
        for tag in order if run % 2 == 0 else order[::-1]:
            start = time.perf_counter()
            process = subprocess.run(prefix + [str(exes[tag])], capture_output=True, text=True)
            elapsed = (time.perf_counter() - start) * 1000
            if process.returncode:
                raise RuntimeError(f'{tag}: exit {process.returncode}: {process.stderr.strip()}')
            output = process.stdout.split()
            if not output:
                raise RuntimeError(f'{tag}: no output')
            if expected is None:
                expected = output
            elif output != expected:
                raise RuntimeError(f'{tag}: output {output} differs from {expected}')
            best[tag] = min(best.get(tag, elapsed), elapsed)
            outputs[tag] = process.stdout.strip().splitlines()[-1] if process.stdout.strip() else ''
    return best, outputs


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('--compiler', help='absolute path to a compiler (default: the release swc of this checkout)',
                        default=str(HERE.parents[1] / 'tools/compiler/swc/.output/release/swc'))
    parser.add_argument('--kernels', default=','.join(KERNELS))
    parser.add_argument('--runs', type=int, default=5)
    parser.add_argument('--cpu', type=int, help='pin each run to this CPU (Linux taskset)')
    parser.add_argument('--only', choices=('code', 'compile', 'verify'),
                        help='measure code or compile times, or verify each checksum once')
    args = parser.parse_args()
    env = dict(os.environ)
    env.setdefault('SWAG_PATH', str(HERE.parents[1]))
    compiler = str(Path(args.compiler).resolve())
    if args.only == 'verify':
        verify_kernels(args.kernels.split(','), compiler, env)
        return
    if args.only != 'compile':
        run_kernels(args, compiler, env)
    if args.only != 'code':
        compile_time.measure_all(compiler, env)


def available_tools():
    available = []
    for tag, (_, prefix) in TOOLS.items():
        executable = shutil.which(prefix[0])
        if not executable:
            continue
        if tag == 'go':
            # Some systems have an unrelated executable named `go`.
            version = subprocess.run([executable, 'version'], capture_output=True, text=True, check=False)
            if version.returncode or not version.stdout.startswith('go version '):
                continue
        available.append(tag)
    return available


def verify_kernels(kernels, compiler, env):
    tags = ['swag', 'release-safe'] + available_tools()
    errors = 0
    for kernel in kernels:
        expected = None
        with tempfile.TemporaryDirectory(prefix='codegen-check-') as temp:
            work = Path(temp)
            for tag in tags:
                exe = build(tag, kernel, work, compiler, env)
                if exe is None:
                    print(f'{kernel} {tag}: build did not produce an executable', file=sys.stderr)
                    break
                result = subprocess.run([exe], capture_output=True, text=True)
                output = result.stdout.split()
                if result.returncode or not output:
                    message = result.stderr.strip() or 'no checksum'
                    print(f'{kernel} {tag}: exit {result.returncode}, {message}', file=sys.stderr)
                    break
                if expected is None:
                    expected = output
                elif output != expected:
                    print(f'{kernel} {tag}: got {output}, Swag release gave {expected}', file=sys.stderr)
                    break
            else:
                print(f'{kernel} ok', *expected, flush=True)
                continue
            errors += 1
    if errors:
        raise SystemExit(f'{errors} of {len(kernels)} kernels did not pass')
    print(f'Checksums agree for {len(kernels)} across {", ".join(tags)}')


def run_kernels(args, compiler, env):
    tags = ['swag', 'release-safe'] + available_tools()
    print('kernel\t' + '\t'.join(tags))
    with tempfile.TemporaryDirectory(prefix='codegen-bench-') as temp:
        work = Path(temp)
        for kernel in args.kernels.split(','):
            exes = {tag: build(tag, kernel, work, compiler, env) for tag in tags}
            missing = [tag for tag, exe in exes.items() if exe is None]
            if missing:
                raise RuntimeError(f'{kernel}: build failed for {", ".join(missing)}')
            try:
                best, outputs = measure(exes, args.runs, args.cpu)
            except RuntimeError as error:
                raise RuntimeError(f'{kernel}: {error}') from error
            cells = [f'{best[tag]:.0f}' for tag in tags]
            print(f'{kernel}\t' + '\t'.join(cells), flush=True)
            print(f'  swag output: {outputs.get("swag", "")}   release-safe output: {outputs.get("release-safe", "")}'
                  f'   reference output: {outputs.get("gcc-O2", "")}', file=sys.stderr)


if __name__ == '__main__':
    main()
