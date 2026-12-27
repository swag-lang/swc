#!/usr/bin/env python3
"""Verify compaction and exact restoration of an existing cooked mesh pack."""

import argparse
import hashlib
import os
from pathlib import Path
import re
import shutil
import subprocess


def digest(path):
    with path.open('rb') as stream:
        return hashlib.file_digest(stream, 'sha256').hexdigest()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('executable', type=Path, help='Release executable built by stage_probe.py')
    parser.add_argument('pack', type=Path, help='standard mesh pack from a cold Prism benchmark')
    parser.add_argument('output', type=Path, help='new workspace directory for the isolated cache and log')
    parser.add_argument('--threads', type=int, default=2)
    args = parser.parse_args()
    match = re.fullmatch(r'prism-mesh-([a-fA-F0-9]{32})\.swagpack', args.pack.name)
    if not match or args.threads < 1:
        parser.error('expected a standard prism-mesh pack and at least one thread')

    output = args.output.resolve()
    output.mkdir()
    cache = output / 'cache'
    cache.mkdir()
    restored = cache / args.pack.name
    expected = digest(args.pack)
    shutil.copyfile(args.pack, restored)
    env = dict(os.environ, PRISM_ADAPTIVE_DIRECTORY=str(cache), PRISM_ADAPTIVE_KEY=match[1],
               TMPDIR=str(output), SWAG_RUNTIME_THREADS=str(args.threads))
    command = [str(args.executable.resolve()), 'swag.test', 'swag.test-file=prismcook.compaction.swg']
    log_path = output / 'compaction.log'
    with log_path.open('w', encoding='utf-8') as log:
        subprocess.run(command, env=env, stdout=log, stderr=subprocess.STDOUT, check=True, timeout=120)

    if digest(restored) != expected or sorted(cache.glob('*.swagpack')) != [restored]:
        raise RuntimeError('restoration changed the pack or left another representation')
    print(log_path.read_text(encoding='utf-8'), end='')
    print(f'Restored SHA-256 {expected}')


if __name__ == '__main__':
    main()
