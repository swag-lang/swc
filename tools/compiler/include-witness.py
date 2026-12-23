"""Check that concurrent '#include' calls record every dependency of a workspace module.

Usage: include-witness.py <compiler> <root> [--build-cfg <cfg>] [--workers <count>]

The script generates, under <root>, a workspace whose module spreads many '#include' calls over
one declaration per worker, so the workers analyze them at the same time. A development compiler
also gets '--dev-include-rendezvous', which holds the first call of every worker until all of them
have arrived, then keeps each one inside the dependency registration for a moment: a registration
that the lock does not keep out meets a held one there and fails the compiler's race check. The
build has to succeed, its manifest has to list every included file, a second build has to find
the module up to date, and editing one included file has to rebuild it. The edited file is dated
after the manifest, so no step waits for the clock. Restoring a file dated before the build has to
rebuild the module too, whether its size changes or not.
"""

import argparse
import os
from pathlib import Path
import shutil
import subprocess
import sys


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
            counts.append(f'    #include("../assets/{worker}/{index}.bin").count,\n')
        # One declaration per worker: its job reads all its files in order.
        (module / 'src' / f'part{worker}.swg').write_text(f'const Part{worker} = [\n{"".join(counts)}]\n', newline='\n')
    parts = ', '.join(f'Part{worker}' for worker in range(workers))
    (module / 'src' / 'main.swg').write_text(
        '#main\n{\n    var total: u64\n'
        f'    for part in [{parts}]\n    {{\n        for count in part\n        {{\n            total += count\n        }}\n    }}\n'
        '    Swag.print("include-witness-total=", total, "\\n")\n}\n', newline='\n')
    return assets


def supports_rendezvous(compiler):
    result = subprocess.run([str(compiler), 'help', 'run'], capture_output=True, text=True, errors='replace')
    return '--dev-include-rendezvous' in result.stdout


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


def manifest_path(workspace):
    manifests = [path for path in (workspace / '.output' / MODULE).rglob('*') if path.is_file() and path.name.startswith('.swc-artifacts')]
    if len(manifests) != 1:
        fail(f'expected one artifact manifest, found {len(manifests)}')
    return manifests[0]


def recorded_inputs(manifest):
    lines = manifest.read_text(errors='replace').splitlines()
    start = lines.index('[inputs]') + 1
    end = next(index for index in range(start, len(lines)) if lines[index].startswith('['))
    # Each line gives the write time, the size and the path of an input.
    return {os.path.normcase(os.path.realpath(line.split('\t', 2)[2])) for line in lines[start:end]}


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
    if supports_rendezvous(args.compiler):
        options += ['--dev-include-rendezvous', str(args.workers)]

    expected = len(assets)
    if (total := run(args.compiler, workspace, [*options, '--rebuild'])) != expected:
        fail(f'the first build counted {total} included bytes instead of {expected}')
    manifest = manifest_path(workspace)
    inputs = recorded_inputs(manifest)
    missing = [path for path in assets if os.path.normcase(os.path.realpath(path)) not in inputs]
    if missing:
        fail(f'{len(missing)} of {expected} included files are missing from {manifest}, first {missing[0]}')

    built = manifest.stat().st_mtime_ns
    if run(args.compiler, workspace, options) != expected or manifest.stat().st_mtime_ns != built:
        fail('an unchanged module was rebuilt')

    edited = assets[-1]
    edited.write_bytes(b'xx')
    later = built + 2_000_000_000
    os.utime(edited, ns=(later, later))
    if (total := run(args.compiler, workspace, options)) != expected + 1:
        fail(f'editing {edited} did not rebuild the module: it counted {total} bytes instead of {expected + 1}')

    # A backup keeps its own time, which is older than the build that read the edited file.
    earlier = built - 3_600_000_000_000
    edited.write_bytes(b'x')
    os.utime(edited, ns=(earlier, earlier))
    if (total := run(args.compiler, workspace, options)) != expected:
        fail(f'restoring {edited} with an older time did not rebuild the module: it counted {total} bytes instead of {expected}')
    replaced = assets[0]
    replaced.write_bytes(b'y')
    os.utime(replaced, ns=(earlier, earlier))
    built = manifest.stat().st_mtime_ns
    run(args.compiler, workspace, options)
    if manifest.stat().st_mtime_ns == built:
        fail(f'replacing {replaced} by an older file of the same size did not rebuild the module')
    print(f'include-witness: {expected} included files recorded and invalidated', flush=True)


if __name__ == '__main__':
    main()
