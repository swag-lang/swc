"""Check that concurrent '#include' calls record every dependency of a workspace module.

Usage: include-witness.py <compiler> <root> [--build-cfg <cfg>] [--workers <count>]

The script generates, under <root>, a workspace whose module spreads many '#include' calls over
one declaration per worker, so the workers analyze them at the same time. The program adds the
first byte of every included file. The total has to follow each change of a file: an edit, then
the return of an older file, dated before the last build, with the same size.
"""

import argparse
import os
from pathlib import Path
import shutil
import subprocess
import sys
import time


MODULE = 'include_witness'
FILES_PER_WORKER = 512


def generate(workspace, workers):
    module = workspace / 'modules' / MODULE
    if workspace.exists():
        shutil.rmtree(workspace)
    (module / 'src').mkdir(parents=True)
    (module / 'module.swg').write_text('#run\n{\n    let cfg = unwrap Swag.compiler().getBuildCfg()\n'
                                       '    cfg.backendKind = .Executable\n}\n', newline='\n')
    assets = []
    for worker in range(workers):
        directory = module / 'assets' / str(worker)
        directory.mkdir(parents=True)
        counts = []
        for index in range(FILES_PER_WORKER):
            path = directory / f'{index}.bin'
            path.write_bytes(b'x')
            assets.append(path)
            counts.append(f'    #include("../assets/{worker}/{index}.bin")[0],\n')
        # One declaration per worker: its job reads all its files in order.
        (module / 'src' / f'part{worker}.swg').write_text(f'const Part{worker} = [\n{"".join(counts)}]\n', newline='\n')
    parts = ', '.join(f'Part{worker}' for worker in range(workers))
    (module / 'src' / 'main.swg').write_text(
        '#main\n{\n    var total: u64\n'
        f'    for part in [{parts}]\n    {{\n        for first in part\n        {{\n            total += first\n        }}\n    }}\n'
        '    Swag.print("include-witness-total=", total, "\\n")\n}\n', newline='\n')
    return assets


def run(compiler, workspace, options):
    command = [str(compiler), 'run', '--workspace', str(workspace), '--workspace-module', MODULE, *options]
    print('$ ' + ' '.join(command), flush=True)
    result = subprocess.run(command, capture_output=True, text=True, errors='replace')
    sys.stdout.write(result.stdout)
    sys.stderr.write(result.stderr)
    if result.returncode != 0:
        fail(f'the build exited with code {result.returncode}')
    totals = [line.split('=', 1)[1].strip() for line in result.stdout.splitlines() if line.startswith('include-witness-total=')]
    if len(totals) != 1:
        fail('the program did not print its total')
    return int(totals[0])


def fail(message):
    print(f'include-witness: error: {message}', flush=True)
    sys.exit(1)


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument('compiler', type=Path)
    parser.add_argument('root', type=Path)
    parser.add_argument('--build-cfg', default='devmode')
    parser.add_argument('--workers', type=int, default=6)
    args = parser.parse_args()

    workspace = args.root.resolve() / 'include-witness'
    assets = generate(workspace, args.workers)
    options = ['--build-cfg', args.build_cfg, '--num-cores', str(args.workers)]
    expected = len(assets) * ord('x')

    def check(step):
        total = run(args.compiler, workspace, options)
        if total != expected:
            fail(f'{step}: the program added {total} instead of {expected}')

    check('first build')
    check('unchanged module')
    edited = assets[-1]
    edited.write_bytes(b'yy')
    expected += 1
    check('edited file')
    # A backup keeps its own time, which is older than the build that read the edited file.
    earlier = time.time_ns() - 3_600_000_000_000
    edited.write_bytes(b'x')
    os.utime(edited, ns=(earlier, earlier))
    expected -= 1
    check('older file of another size')
    assets[0].write_bytes(b'y')
    os.utime(assets[0], ns=(earlier, earlier))
    expected += 1
    check('older file of the same size')
    print(f'include-witness: {len(assets)} included files read and followed', flush=True)


if __name__ == '__main__':
    main()
