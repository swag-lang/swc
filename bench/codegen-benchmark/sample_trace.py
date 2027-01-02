"""Keep the observations of a codegen benchmark without changing its printed summary."""

import hashlib
import json
import os
import platform
import shutil
import subprocess
from datetime import datetime, timezone
from pathlib import Path

THREAD_SETTINGS = ('SWAG_RUNTIME_THREADS', 'GOMAXPROCS')
COMPILER_OVERRIDES = ('GOFLAGS', 'GOOS', 'GOARCH', 'GOAMD64', 'CGO_ENABLED', 'RUSTFLAGS',
                      'CARGO_ENCODED_RUSTFLAGS', 'RUSTC_WRAPPER', 'CC', 'CXX', 'CFLAGS',
                      'CXXFLAGS', 'CPPFLAGS', 'LDFLAGS', 'CPATH', 'LIBRARY_PATH', 'LD_LIBRARY_PATH')


class SampleTrace:
    def __init__(self, path, root, compiler, tools, kernels, runs, cpu, mode):
        self.path = Path(path).resolve()
        root = Path(root).resolve()
        if self.path.is_relative_to(root):
            raise ValueError('the samples file must be outside the checkout')
        # Reserve the name now; a later run must never silently replace an earlier one.
        self.file = self.path.open('x', encoding='utf-8')
        self.events = []
        self.data = {
            'format': 1,
            'started_utc': datetime.now(timezone.utc).isoformat(),
            'revision': self._command(['git', '-C', str(root), 'rev-parse', 'HEAD']),
            'working_tree': self._command(['git', '-C', str(root), 'status', '--porcelain']),
            'tracked_diff_sha256': self._diff_hash(root),
            'untracked_files': self._untracked(root),
            'platform': platform.platform(),
            'cpu_model': self._cpu_model(),
            'cpu_quota': self._read_limit('/sys/fs/cgroup/cpu.max'),
            'memory_limit': self._read_limit('/sys/fs/cgroup/memory.max'),
            'thread_settings': {name: os.environ.get(name) for name in THREAD_SETTINGS},
            'compiler_overrides': {name: bool(os.environ.get(name)) for name in COMPILER_OVERRIDES},
            'affinity': sorted(os.sched_getaffinity(0)) if hasattr(os, 'sched_getaffinity') else None,
            'requested_cpu': cpu,
            'taskset': shutil.which('taskset'),
            'mode': mode,
            'kernels': kernels,
            'runs': runs,
            'tools': {},
            'events': self.events,
            'status': 'running',
        }
        runner = root / 'bench/codegen-benchmark'
        self.data['runner_files'] = {name: self.hash_file(runner / name) for name in
                                     ('run.py', 'compile_time.py', 'sample_trace.py', 'gen_compile_test.py')}
        versions = {'swc': (compiler, ['info'])}
        versions.update({name: (shutil.which(name), ['version'] if name == 'go' else ['--version'])
                         for name in tools})
        for name, (path, args) in versions.items():
            self.data['tools'][name] = {
                'path': str(Path(path).resolve()) if path else None,
                'sha256': self.hash_file(path) if path else None,
                'version': self._command([path, *args]) if path else None,
            }
        self.data['missing_tools'] = [name for name in tools if self.data['tools'][name]['path'] is None or
                                      self.data['tools'][name]['version'].get('returncode') != 0]
        go = self.data['tools'].get('go')
        if go and go['path'] and 'go' not in self.data['missing_tools'] and not go['version'].get('stdout', '').startswith('go version '):
            self.data['missing_tools'].append('go')
        self.data['all_references_available'] = not self.data['missing_tools']

    @staticmethod
    def _read_limit(path):
        try:
            return Path(path).read_text(encoding='ascii').strip()
        except OSError:
            return None

    @staticmethod
    def _cpu_model():
        try:
            for line in Path('/proc/cpuinfo').read_text(encoding='utf-8').splitlines():
                key, separator, value = line.partition(':')
                if separator and key.strip() == 'model name':
                    return value.strip()
        except OSError:
            pass
        return platform.processor() or None

    @staticmethod
    def _diff_hash(root):
        try:
            result = subprocess.run(['git', '-C', str(root), 'diff', '--binary', 'HEAD'],
                                    capture_output=True, check=False)
        except OSError:
            return None
        return hashlib.sha256(result.stdout).hexdigest() if result.returncode == 0 else None

    @classmethod
    def _untracked(cls, root):
        try:
            result = subprocess.run(['git', '-C', str(root), 'ls-files', '--others', '--exclude-standard', '-z'],
                                    capture_output=True, check=False)
        except OSError:
            return None
        if result.returncode:
            return None
        return {os.fsdecode(name): cls.hash_file(root / os.fsdecode(name))
                for name in result.stdout.split(b'\0') if name}

    @staticmethod
    def _command(command):
        try:
            result = subprocess.run(command, capture_output=True, text=True, check=False)
        except OSError as error:
            return {'error': str(error)}
        return {'returncode': result.returncode, 'stdout': result.stdout, 'stderr': result.stderr}

    @staticmethod
    def hash_file(path):
        try:
            with open(path, 'rb') as source:
                digest = hashlib.sha256()
                for block in iter(lambda: source.read(1024 * 1024), b''):
                    digest.update(block)
                return digest.hexdigest()
        except OSError:
            return None

    def record(self, **event):
        self.events.append({'sequence': len(self.events), **event})
        return self.events[-1]

    def inputs(self, cwd, command):
        """Identify source files after each compilation, including generated and edited sources."""
        cwd = Path(cwd)
        paths = {path for suffix in ('*.swg', '*.swgs', '*.c', '*.rs', '*.go')
                 for path in cwd.glob(suffix)}
        modules = cwd / 'ws/modules'
        if modules.is_dir():
            paths.update(modules.rglob('*.swg'))
        for item in command:
            path = Path(item)
            if path.suffix in ('.swg', '.swgs', '.c', '.rs', '.go'):
                path = path if path.is_absolute() else cwd / path
                if path.is_file():
                    paths.add(path)
        return [{'path': str(path), 'sha256': self.hash_file(path)} for path in sorted(paths)]

    def close(self, error=None):
        self.data['status'] = 'failed' if error is not None else 'complete'
        if error is not None:
            self.data['error'] = str(error)
        json.dump(self.data, self.file, indent=2, ensure_ascii=True)
        self.file.write('\n')
        self.file.close()
