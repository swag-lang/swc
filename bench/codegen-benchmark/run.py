#!/usr/bin/env python3
"""Compare swc with gcc, clang, rustc and Go on the same kernels.

Each kernel is the same algorithm written once per language in kernels/. The script builds every
kernel with every compiler available on PATH, runs each binary, and prints the best wall time of
the runs in milliseconds together with the first line of output, so a wrong result is visible.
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


def build_swag(swc, kernel, work, env):
    workspace = work / 'swag-ws'
    if not (workspace / 'modules' / kernel).exists():
        subprocess.run([swc, 'new', 'module', kernel, '--workspace', str(workspace)],
                       check=True, capture_output=True, env=env)
    shutil.copy(HERE / 'kernels' / 'swag' / f'{kernel}.swg', workspace / 'modules' / kernel / 'src' / 'main.swg')
    result = subprocess.run([swc, 'build', '-w', str(workspace), '-m', kernel, '-bc', 'release'],
                            capture_output=True, text=True, env=env)
    exe = workspace / '.output' / kernel / 'executable' / 'release' / 'x86_64' / kernel
    return exe if result.returncode == 0 and exe.exists() else None


def build(tag, kernel, work, swc, env):
    if tag == 'swag':
        return build_swag(swc, kernel, work, env)
    language, prefix = TOOLS[tag]
    source = HERE / 'kernels' / language / f'{kernel}.{EXT[language]}'
    exe = work / f'{kernel}.{tag}'
    command = prefix + ['-o', str(exe), str(source)] + (['-lm'] if language == 'c' else [])
    return exe if subprocess.run(command, capture_output=True).returncode == 0 else None


def measure(exe, runs, cpu):
    best, output = None, ''
    prefix = ['taskset', '-c', str(cpu)] if cpu is not None and shutil.which('taskset') else []
    for _ in range(runs):
        start = time.perf_counter()
        process = subprocess.run(prefix + [str(exe)], capture_output=True, text=True)
        elapsed = time.perf_counter() - start
        best = elapsed if best is None else min(best, elapsed)
        output = process.stdout.strip().splitlines()[-1] if process.stdout.strip() else ''
    return best * 1000, output


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('--compiler', help='absolute path to a compiler (default: the release swc of this checkout)',
                        default=str(HERE.parents[1] / 'tools/compiler/swc/.output/release/swc'))
    parser.add_argument('--kernels', default=','.join(KERNELS))
    parser.add_argument('--runs', type=int, default=5)
    parser.add_argument('--cpu', type=int, help='pin each run to this CPU (Linux taskset)')
    parser.add_argument('--only', choices=('code', 'compile'), help='measure the generated code or the compile times')
    args = parser.parse_args()
    env = dict(os.environ)
    env.setdefault('SWAG_PATH', str(HERE.parents[1]))
    compiler = str(Path(args.compiler).resolve())
    if args.only != 'compile':
        run_kernels(args, compiler, env)
    if args.only != 'code':
        compile_time.measure_all(compiler, env)


def run_kernels(args, compiler, env):
    tags = ['swag'] + [tag for tag, (_, prefix) in TOOLS.items() if shutil.which(prefix[0])]
    print('kernel\t' + '\t'.join(tags))
    with tempfile.TemporaryDirectory(prefix='codegen-bench-') as temp:
        work = Path(temp)
        for kernel in args.kernels.split(','):
            cells, outputs = [], {}
            for tag in tags:
                exe = build(tag, kernel, work, compiler, env)
                if exe is None:
                    cells.append('build-failed')
                    continue
                milliseconds, output = measure(exe, args.runs, args.cpu)
                outputs[tag] = output
                cells.append(f'{milliseconds:.0f}')
            print(f'{kernel}\t' + '\t'.join(cells), flush=True)
            print(f'  swag output: {outputs.get("swag", "")}   reference output: {outputs.get("gcc-O2", "")}', file=sys.stderr)


if __name__ == '__main__':
    main()
