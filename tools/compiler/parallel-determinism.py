"""Check that parallel builds of one workspace write the same artifacts.

Usage: parallel-determinism.py <compiler> <root> [--build-cfg <cfg>] [--workers <count>] [--rounds <count>] [--compare-serial]

The script generates, under <root>, a workspace whose shared library spreads '#ast' sections,
generic instances and constants over many files, and an executable that imports it. Workers
append each '#ast' section to their own generated-source dump and intern constants in the
order they reach them, so the scheduling differs from one build to the next. Each round
rebuilds both modules from scratch and snapshots the output; every round must write the same
bytes. With --compare-serial, the last round also changes the worker count to one.
Per-worker '.swgsrc' dumps follow scheduling by design, and the artifact manifest records
read times, so neither is compared. A division in each generated function exercises the source
location embedded in runtime safety checks. Local generic functions specialized under two
instances of the same enclosing generic exercise native symbol ordering.
"""

import argparse
import hashlib
from pathlib import Path
import shutil
import subprocess
import sys


PROVIDER = 'determinism_provider'
CONSUMER = 'determinism_consumer'
PARTS = 24


def write(path, text):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text, newline='\n')


def generate(workspace):
    if workspace.exists():
        shutil.rmtree(workspace)
    provider = workspace / 'modules' / PROVIDER
    write(provider / 'module.swg', '#run\n{\n    let cfg = unwrap Swag.compiler().getBuildCfg()\n'
                                   '    cfg.backendKind     = .SharedLibrary\n'
                                   '    cfg.moduleNamespace = "Provider"\n}\n')
    write(provider / 'src' / 'common.swg',
          'struct Cell!{T}\n{\n    value: T\n}\n\n'
          'impl Cell\n{\n    func doubled(me)->T => .value + .value\n}\n\n'
          'func twice!{T}(value: T)->T\n{\n    let cell: Cell!{T} = {value: value}\n    return cell.doubled()\n}\n\n'
          '#ast "func generatedScale!{T}(value: T, factor: T)->T => (value ^ factor) | factor"\n\n'
          '#[Swag.NoInline]\n'
          'func specialized!{Packed: bool}(value: s64)->s64\n{\n'
          '    #[Swag.NoInline]\n'
          '    func adjust!{Bias: s64}(number: s64)->s64\n    {\n'
          '        #static if Packed\n        {\n'
          '            return (number ^ 17) + Bias\n'
          '        }\n'
          '        else\n        {\n'
          '            return (number ^ 31) + Bias\n'
          '        }\n'
          '    }\n\n'
          '    return adjust!{2}(value) + adjust!{7}(value)\n'
          '}\n')
    types = ['s8', 's16', 's32', 's64', 'u8', 'u16', 'u32', 'u64']
    for part in range(PARTS):
        kind = types[part % len(types)]
        packed = 'true' if part % 2 else 'false'
        write(provider / 'src' / f'part{part}.swg',
              f'#ast "func generated{part}(x: s64)->s64 => ({part} + 64) / (x + 1)"\n'
              f'#ast "const Label{part} = \\"label-{part}\\""\n\n'
              f'const Table{part} = [{", ".join(str(part * 7 + index) for index in range(8))}]\n\n'
              f'public func value{part}(x: s64)->s64\n{{\n'
              f'    var total = generated{part}(x) + cast(s64, twice(cast({kind}, {part % 50})))\n'
              f'    total += cast(s64, generatedScale(cast({kind}, x % 8), cast({kind}, 2)))\n'
              f'    total += cast(s64, Table{part}[x % 8]) + cast(s64, Label{part}.count)\n'
              f'    return total + specialized!{{{packed}}}(x)\n}}\n')

    consumer = workspace / 'modules' / CONSUMER
    write(consumer / 'module.swg', f'#import("{PROVIDER}", link: "shared-library")\n'
                                   '#run\n{\n    let cfg = unwrap Swag.compiler().getBuildCfg()\n'
                                   '    cfg.backendKind = .Executable\n}\n')
    calls = ''.join(f'    total += Provider.value{part}({part})\n' for part in range(PARTS))
    write(consumer / 'src' / 'main.swg', f'#main\n{{\n    var total: s64\n{calls}    Swag.print("determinism-total=", total, "\\n")\n}}\n')


def build(compiler, workspace, options):
    command = [str(compiler), 'build', '--workspace', str(workspace), '--workspace-module', CONSUMER, '--rebuild', *options]
    print('$ ' + ' '.join(command), flush=True)
    result = subprocess.run(command, capture_output=True, text=True, errors='replace')
    sys.stdout.write(result.stdout)
    sys.stderr.write(result.stderr)
    if result.returncode != 0:
        fail(f'the build exited with code {result.returncode}')


def compared(path):
    return path.suffix != '.swgsrc' and path.name != '.swc-artifacts'


def snapshot(output):
    files = {}
    for path in sorted(output.rglob('*')):
        if path.is_file() and compared(path):
            files[path.relative_to(output).as_posix()] = hashlib.sha256(path.read_bytes()).hexdigest()
    return files


def fail(message):
    print(f'parallel-determinism: error: {message}', flush=True)
    sys.exit(1)


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument('compiler', type=Path)
    parser.add_argument('root', type=Path)
    parser.add_argument('--build-cfg', default='devmode')
    parser.add_argument('--workers', type=int, default=6)
    parser.add_argument('--rounds', type=int, default=3)
    parser.add_argument('--compare-serial', action='store_true',
                        help='Use one worker in the last round to check layout across worker counts')
    args = parser.parse_args()
    if args.compare_serial and (args.rounds < 2 or args.workers < 2):
        parser.error('--compare-serial needs at least two rounds and two workers')

    workspace = args.root.resolve() / 'parallel-determinism'
    generate(workspace)

    first = None
    for round_index in range(args.rounds):
        workers = 1 if args.compare_serial and round_index == args.rounds - 1 else args.workers
        build(args.compiler, workspace, ['--build-cfg', args.build_cfg, '--num-cores', str(workers)])
        files = snapshot(workspace / '.output')
        if not any(name.endswith(('.so', '.dll')) for name in files):
            fail('the build wrote no shared library')
        if first is None:
            first = files
            continue
        changed = sorted(name for name in first.keys() | files.keys() if first.get(name) != files.get(name))
        if changed:
            fail(f'build {round_index} with {workers} workers differs from build 0 in {len(changed)} files: {", ".join(changed)}')
    print(f'parallel-determinism: {args.rounds} builds wrote the same {len(first)} files', flush=True)


if __name__ == '__main__':
    main()
