#!/usr/bin/env python3
"""Measure the edit-build loop of the std `core` module for one or more compilers.

Every compiler is staged with its own copy of the same `bin/runtime` and `bin/std` sources, so
the revisions compared read identical inputs. Each round builds `core` three ways and records the
wall time and the peak resident memory of the compiler process:

    clean      outputs removed and the compiler's caches discarded (`--rebuild`)
    unchanged  the same build again, with nothing changed since the clean build
    edit       one private function body in `core` changed, then built again

Rounds interleave the compilers, so a drift of the host affects every one of them alike. With
`--control`, the first compiler is staged a second time under another name: the spread between
the two copies is the noise floor of the comparison. Run from a Linux checkout:

    python3 tools/benchmarks/edit-build-benchmark/run.py --compiler base=/abs/swc.old --compiler new=/abs/swc \\
        --control --rounds 5 --build-cfg release --num-cores 4
"""
import argparse
import hashlib
import json
import os
import shutil
import statistics
import subprocess
import sys
import tempfile
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
SCENARIOS = ('clean', 'unchanged', 'edit')
# A private, non-inline function of `core`: changing the size of its scratch buffer changes the
# body without changing a public signature or the behavior of the module.
EDIT_FILE = Path('std/modules/core/src/text/dtoa.swg')
EDIT_VARIANTS = ('var token: [48] u8', 'var token: [56] u8')


def file_digest(path):
    digest = hashlib.sha256()
    with open(path, 'rb') as stream:
        for block in iter(lambda: stream.read(1 << 20), b''):
            digest.update(block)
    return digest.hexdigest()


def run_measured(command, env, cwd, log):
    """Run a command and return (exit code, wall seconds, peak resident MiB)."""
    with open(log, 'a', encoding='utf-8') as stream:
        stream.write('$ ' + ' '.join(map(str, command)) + '\n')
        stream.flush()
        start = time.perf_counter()
        process = subprocess.Popen(command, env=env, cwd=cwd, stdout=stream, stderr=subprocess.STDOUT)
        _, status, usage = os.wait4(process.pid, 0)
        elapsed = time.perf_counter() - start
        process.returncode = os.waitstatus_to_exitcode(status)
        stream.write(f'# exit {process.returncode}, {elapsed:.3f} s, {usage.ru_maxrss / 1024:.1f} MiB\n')
    # Linux reports ru_maxrss in KiB.
    return process.returncode, elapsed, usage.ru_maxrss / 1024


class Stage:
    """One compiler with its own copy of the sources, outputs and log."""

    def __init__(self, label, compiler, scratch, args):
        self.label = label
        self.root = scratch / label
        self.bin = self.root / 'bin'
        self.bin.mkdir(parents=True)
        self.compiler = self.bin / compiler.name
        shutil.copy2(compiler, self.compiler)
        ignore = shutil.ignore_patterns('.output', '.tmp')
        for name in ('runtime', 'std'):
            shutil.copytree(ROOT / 'bin' / name, self.bin / name, ignore=ignore)
        self.env = dict(os.environ, SWAG_PATH=str(self.bin))
        self.log = self.root / 'build.log'
        self.args = args
        self.edit_path = self.bin / EDIT_FILE
        self.edit_index = 0
        text = self.edit_path.read_text(encoding='utf-8')
        if text.count(EDIT_VARIANTS[0]) != 1:
            raise SystemExit(f'edit anchor not found once in {EDIT_FILE}: {EDIT_VARIANTS[0]!r}')
        info = subprocess.run([self.compiler, 'info'], env=self.env, capture_output=True, text=True)
        self.identity = {
            'label': label,
            'source': str(compiler),
            'sha256': file_digest(compiler),
            'info': info.stdout.strip().splitlines(),
        }

    def workspace_command(self, *extra):
        return [self.compiler, 'build', '--workspace', self.bin / 'std', '--workspace-module', 'core',
                '--build-cfg', self.args.build_cfg, '--num-cores', str(self.args.num_cores), *extra]

    def cache_state(self):
        output = self.bin / 'std' / '.output'
        return {'workspace_output': output.exists() and any(output.iterdir())}

    def toggle_edit(self):
        text = self.edit_path.read_text(encoding='utf-8')
        current, following = EDIT_VARIANTS[self.edit_index], EDIT_VARIANTS[1 - self.edit_index]
        self.edit_path.write_text(text.replace(current, following), encoding='utf-8')
        self.edit_index = 1 - self.edit_index

    def build(self, scenario):
        if scenario == 'clean':
            for name in ('.output', '.tmp'):
                shutil.rmtree(self.bin / 'std' / name, ignore_errors=True)
        elif scenario == 'edit':
            self.toggle_edit()
        state = self.cache_state()
        extra = ('--rebuild',) if scenario == 'clean' else ()
        code, seconds, mib = run_measured(self.workspace_command(*extra), self.env, self.root, self.log)
        if code != 0:
            raise SystemExit(f'{self.label}: {scenario} build failed with exit {code}; see {self.log}')
        return {'scenario': scenario, 'seconds': seconds, 'peak_mib': mib, 'cache_before': state}


def summarize(samples):
    values = sorted(samples)
    return {
        'median': statistics.median(values),
        'min': values[0],
        'max': values[-1],
        'spread': (values[-1] - values[0]) / statistics.median(values) if statistics.median(values) else 0.0,
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('--compiler', action='append', required=True, metavar='LABEL=PATH',
                        help='a compiler to measure; repeat to compare revisions')
    parser.add_argument('--control', action='store_true',
                        help='stage the first compiler twice to measure the noise floor')
    parser.add_argument('--rounds', type=int, default=5)
    parser.add_argument('--build-cfg', default='release', choices=('devmode', 'release', 'release-safe'))
    parser.add_argument('--num-cores', type=int, default=os.cpu_count() or 1)
    parser.add_argument('--output-dir', type=Path,
                        help='new directory outside the checkout for staged sources, logs and results.json')
    args = parser.parse_args()
    if args.rounds < 1:
        parser.error('--rounds needs a positive count')

    compilers = []
    for entry in args.compiler:
        label, separator, path = entry.partition('=')
        if not separator or not label or not path:
            parser.error(f'--compiler expects LABEL=PATH: {entry}')
        path = Path(path).resolve()
        if not path.is_file() or not os.access(path, os.X_OK):
            parser.error(f'compiler is not executable: {path}')
        compilers.append((label, path))
    if args.control:
        compilers.append((compilers[0][0] + '-control', compilers[0][1]))
    labels = [label for label, _ in compilers]
    if len(set(labels)) != len(labels):
        parser.error('compiler labels must be unique')

    if args.output_dir:
        scratch = args.output_dir.resolve()
        if scratch == ROOT or ROOT in scratch.parents:
            parser.error('--output-dir needs a directory outside the checkout')
        if scratch.exists():
            parser.error('--output-dir already exists; select a new directory')
        scratch.mkdir(parents=True)
    else:
        scratch = Path(tempfile.mkdtemp(prefix='swc-edit-build-')).resolve()
    print(f'Benchmark artifacts: {scratch}', flush=True)

    stages = [Stage(label, path, scratch, args) for label, path in compilers]
    results = {stage.label: [] for stage in stages}
    for round_index in range(args.rounds):
        # Alternate the order of the compilers from one round to the next.
        ordered = stages if round_index % 2 == 0 else list(reversed(stages))
        for stage in ordered:
            for scenario in SCENARIOS:
                sample = stage.build(scenario)
                sample['round'] = round_index
                results[stage.label].append(sample)
                print(f'round {round_index + 1}/{args.rounds} {stage.label:<16} {scenario:<10} '
                      f'{sample["seconds"]:8.3f} s {sample["peak_mib"]:9.1f} MiB', flush=True)

    report = {
        'build_cfg': args.build_cfg,
        'num_cores': args.num_cores,
        'rounds': args.rounds,
        'host': dict(zip(('sysname', 'nodename', 'release', 'version', 'machine'), os.uname())),
        'compilers': [stage.identity for stage in stages],
        'samples': results,
        'summary': {},
    }
    print()
    print(f'{"compiler":<16} {"scenario":<10} {"median s":>9} {"spread":>7} {"median MiB":>11} {"max MiB":>9}')
    for stage in stages:
        report['summary'][stage.label] = {}
        for scenario in SCENARIOS:
            samples = [sample for sample in results[stage.label] if sample['scenario'] == scenario]
            seconds = summarize([sample['seconds'] for sample in samples])
            memory = summarize([sample['peak_mib'] for sample in samples])
            report['summary'][stage.label][scenario] = {'seconds': seconds, 'peak_mib': memory}
            print(f'{stage.label:<16} {scenario:<10} {seconds["median"]:9.3f} {seconds["spread"]:6.1%} '
                  f'{memory["median"]:11.1f} {memory["max"]:9.1f}')
    (scratch / 'results.json').write_text(json.dumps(report, indent=2) + '\n', encoding='utf-8')
    print(f'\nresults: {scratch / "results.json"}')
    return 0


if __name__ == '__main__':
    sys.exit(main())
