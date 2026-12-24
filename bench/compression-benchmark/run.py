#!/usr/bin/env python3
"""Measure every preset of the compression benchmark on the Silesia corpus.

The twelve files of the corpus are downloaded once from a pinned commit into the work directory. Each
preset then encodes and decodes each file in its own process, pinned to one core with one runtime
worker. The table gives the packed size over the input size, and the rates in megabytes of decoded data
per second, over the whole corpus.

    python3 bench/compression-benchmark/run.py --exe /abs/compression-benchmark --work-dir /abs/work
"""
import argparse
import io
import os
import shutil
import subprocess
import sys
import urllib.request
import zipfile
from pathlib import Path

CORPUS = 'https://raw.githubusercontent.com/MiloszKrajewski/SilesiaCorpus/{commit}/{name}.zip'
COMMIT = '3f3fa2cdbbb3795c903b74e774acb309e1360337'
FILES = ['dickens', 'mozilla', 'mr', 'nci', 'ooffice', 'osdb', 'reymont', 'samba', 'sao', 'webster', 'x-ray', 'xml']
PRESETS = ['snappy-fastest', 'snappy-fast', 'snappy', 'lz4-fastest', 'lz4-fast', 'lz4', 'lz4-compact', 'lz4-frame',
           'zstd-fast', 'zstd-balanced', 'zstd-compact', 'zstd-best', 'zlib', 'zlib-fixed', 'zlib-store']
# These take long enough that one pass over a file is already a stable time.
SLOW = {'lz4-compact', 'zstd-compact', 'zstd-best', 'zlib', 'zlib-fixed'}


def fetch(corpus):
    corpus.mkdir(parents=True, exist_ok=True)
    for name in FILES:
        if not (corpus / name).exists():
            with urllib.request.urlopen(CORPUS.format(commit=COMMIT, name=name)) as response:
                with zipfile.ZipFile(io.BytesIO(response.read())) as archive:
                    archive.extract(name, corpus)


def timed(command, env):
    result = subprocess.run(command, capture_output=True, text=True, env=env)
    if result.returncode:
        raise SystemExit(f'{" ".join(command)}\n{result.stdout}{result.stderr}')
    return int(result.stdout.split()[-1]) / 1e9


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('--exe', required=True, help='compression-benchmark built with --build-cfg release')
    parser.add_argument('--work-dir', type=Path, required=True, help='directory outside the checkout')
    parser.add_argument('--preset', action='append', choices=PRESETS, help='repeat to select several (default: all)')
    parser.add_argument('--cpu', type=int, help='pin each process to this CPU (Linux taskset)')
    args = parser.parse_args()
    corpus = args.work_dir / 'silesia'
    fetch(corpus)
    env = dict(os.environ, SWAG_RUNTIME_THREADS='1')
    prefix = ['taskset', '-c', str(args.cpu)] if args.cpu is not None and shutil.which('taskset') else []
    packed, decoded = args.work_dir / 'packed.bin', args.work_dir / 'decoded.bin'
    total = sum((corpus / name).stat().st_size for name in FILES)

    print(f'{len(FILES)} files, {total} bytes\n')
    print('| Preset | Packed / input | Encode MB/s | Decode MB/s |\n|---|---:|---:|---:|')
    for preset in args.preset or PRESETS:
        rounds = 1 if preset in SLOW else 3
        size = encode = decode = 0.0
        for name in FILES:
            source = corpus / name
            length = source.stat().st_size
            run = prefix + [str(Path(args.exe).resolve())]
            encode += timed(run + ['encode', preset, str(source), str(packed), '0', str(rounds)], env) / rounds
            size += packed.stat().st_size
            decode += timed(run + ['decode', preset, str(packed), str(decoded), str(length), '3'], env) / 3
            if decoded.read_bytes() != source.read_bytes():
                raise SystemExit(f'{preset}: {name} does not decode to its input')
        print(f'| {preset} | {size / total:.3f} | {total / encode / 1e6:.0f} | {total / decode / 1e6:.0f} |', flush=True)


if __name__ == '__main__':
    sys.exit(main())
