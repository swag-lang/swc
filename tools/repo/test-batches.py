"""Run the headless tests of std and application modules in parallel batches of files.

Usage: tool.py batches [dm] [-bc release|devmode] [--debug] [--goldens|--vulkan [--long]] [--module WORKSPACE/NAME] [--workers N]

One process per module stops at the first test that panics and hides every failure after it. This
runner splits each module into batches of files, has the compiler build and run one executable per
batch, and resumes with the files that have not started after a failure. A single pass therefore
reports every failing file. The compiler selects tests when it builds, so an executable never holds
more than the files and tags of its batch. A batch that starts no test of its own files fails.

The time that each module took is kept in .output/batch-costs.json. The next pass splits an expensive
module into more batches, gives a cheap one a single batch, and starts the longest batches first, so
that no long batch runs alone at the end. A module without a kept time is split by the worker count.
The functional tests run by default and the goldens, in Release, with --goldens. --vulkan runs the
Vulkan integrations, in Release, on Linux with the lavapipe driver unless the caller chose one;
--long runs those too slow for a software driver.
A test tagged 'needs.<capability>' that the host cannot run is skipped, as linux-tests does. The other integrations keep their own pass.
"""

import argparse
import ctypes
import json
import math
import os
from pathlib import Path
import queue
import re
import subprocess
import sys
import tempfile
import threading
import time

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from tool import LONG_VULKAN_TAG, VULKAN_TAG, module_stage, probe_capabilities, vulkan_environment

WORKSPACES = ('std', 'apps')
HOST_DIRECTORIES = {'integration', 'journeys', 'desktop'}
MINIMUM_FREE_MEMORY = 1536 * 1024 * 1024
BATCHES_PER_WORKER = 2
# What one batch takes at its largest, by program configuration. Devmode batches that fill the memory swap, and
# the pass then takes longer than with fewer of them.
WORKER_MEMORY = {'release': 2 * 1024 * 1024 * 1024, 'devmode': 3 * 1024 * 1024 * 1024}
MAXIMUM_BATCHES_PER_WORKER = 6
BATCH_SECONDS = 30      # What one batch should take, its build included
BUILD_ONLY_TAG = 'batches.build-only'
# The compiler reports a selection without any test, which the build-only pass asks for.
NO_TEST = 'cmd_err_test_filter_no_match'
EVENT = re.compile(r'\[swag\.test\] event=(start|pass|fail) .*?name=(\S+)')
TALLY = re.compile(r'\[swag\.test\] executed=\d+ failed=\d+')
MESSAGE = re.compile(r'^message: (.*)$', re.MULTILINE)
GOLDEN = re.compile(r'Swag\.TestTag\(\s*"golden"\s*\)')
# A file that only the other host compiles: a batch holding only such files would start no test.
HOST_GUARD = re.compile(r'^#global if #os == Swag\.TargetOs\.(\w+)[ \t]*$', re.MULTILINE)


def windows_memory():
    """Return the memory status of a Windows host."""
    class Status(ctypes.Structure):
        _fields_ = [('length', ctypes.c_ulong), ('load', ctypes.c_ulong)] + [
            (name, ctypes.c_ulonglong) for name in
            ('total', 'available', 'commit_total', 'commit_free', 'virtual_total', 'virtual_free', 'extended')]
    status = Status()
    status.length = ctypes.sizeof(status)
    ctypes.windll.kernel32.GlobalMemoryStatusEx(ctypes.byref(status))
    return status


def linux_memory(field):
    """Return one size of /proc/meminfo, or None when the host does not say."""
    try:
        for line in Path('/proc/meminfo').read_text(encoding='ascii').splitlines():
            if line.startswith(field + ':'):
                return int(line.split()[1]) * 1024
    except OSError:
        pass
    return None


def free_memory():
    """Return the memory a new process can still commit, or None when the host does not say."""
    if sys.platform == 'win32':
        status = windows_memory()
        return min(status.commit_free, status.available * 2)
    return linux_memory('MemAvailable')


def total_memory():
    """Return the memory of the host that programs can use, or None when it does not say."""
    return windows_memory().total if sys.platform == 'win32' else linux_memory('MemTotal')


def default_workers(cores, memory, configuration, *, vulkan=False):
    """Return the batches to run side by side: tests run jobs of their own, and each batch takes memory."""
    if vulkan:
        # Those tests mostly wait for one another.
        return max(1, min(5, cores * 3 // 4))
    # A test does not fill a small machine by itself: from four cores on, two batches run side by side.
    workers = max(cores * 2 // 5, min(2, cores // 2))
    if memory is not None:
        # The system keeps a part of the memory that the host reports.
        workers = min(workers, round(memory / WORKER_MEMORY[configuration]))
    return max(1, min(8, workers))


def test_files(module, *, windows, tag=None, missing=()):
    """List the module's headless test sources, or those holding `tag`, relative to the module.

    Without a tag, a source whose tests are all goldens is left out, since the functional pass runs none.
    A source whose tests all carry a tag of `missing` is left out too.
    """
    tagged = tag and tagged_with(tag)
    hosted = HOST_DIRECTORIES if not tag or not tag.startswith('integration.') else ()
    foreign = '.linux.swg' if windows else '.win32.swg'
    files = []
    for source in sorted(module.rglob('*.swg')):
        relative = source.relative_to(module)
        if source.name.endswith(foreign) or set(hosted).intersection(relative.parts[:-1]) or relative.parts[0].startswith('.'):
            continue
        text = source.read_text(encoding='utf-8-sig', errors='replace')
        if any(host != ('Windows' if windows else 'Linux') for host in HOST_GUARD.findall(text)):
            continue
        tests = len(re.findall(r'^\s*#test\b', text, re.MULTILINE))
        if not tests or (tagged and not tagged.search(text)):
            continue
        if not tag and len(GOLDEN.findall(text)) >= tests:
            continue
        if missing and sum(len(tagged_with(name).findall(text)) for name in missing) >= tests:
            continue
        files.append(relative.as_posix())
    return files


def tagged_with(tag):
    return re.compile(r'Swag\.TestTag\(\s*"' + re.escape(tag) + r'"\s*\)')


def foreign_module(module, *, windows):
    """Tell whether a module holds the native declarations of the other host."""
    return module == ('linux' if windows else 'win32')


def batch_count(files, workers, cost):
    """Return how many batches a module makes, from the seconds it took when that is known."""
    wanted = workers * BATCHES_PER_WORKER if cost is None else \
        min(math.ceil(cost / BATCH_SECONDS), workers * MAXIMUM_BATCHES_PER_WORKER)
    return max(1, min(len(files), wanted))


def read_costs(path):
    try:
        costs = json.loads(path.read_text(encoding='utf-8'))
        return costs if isinstance(costs, dict) else {}
    except (OSError, ValueError):
        return {}


def batches(files, count):
    """Split the files. Events name a test by its base name, so a batch never repeats one.

    Files are dealt round robin, so that neighbors, which often share a subject and a cost, spread out.
    """
    result = [[] for _ in range(count)]
    names = [set() for _ in range(count)]
    for index, file in enumerate(files):
        name = base_name(file)
        for offset in range(len(result)):
            target = (index + offset) % len(result)
            if name not in names[target]:
                break
        else:
            target = len(result)
            result.append([])
            names.append(set())
        result[target].append(file)
        names[target].add(name)
    return [batch for batch in result if batch]


def base_name(file):
    return file.rsplit('/', 1)[-1].lower()


def read_events(output):
    """Return the started, passed and failed tests. A test that never ended counts as failed."""
    started, passed, failed = [], [], []
    for event, name in EVENT.findall(output):
        {'start': started, 'pass': passed, 'fail': failed}[event].append(name)
    if started and not TALLY.search(output) and started[-1] not in passed and started[-1] not in failed:
        failed.append(started[-1])
    return started, passed, failed


def started_files(files, started):
    """Return the files of a batch that a test event names."""
    seen = {name.rsplit(':', 1)[0].replace('\\', '/').rsplit('/', 1)[-1].lower() for name in started}
    return [file for file in files if base_name(file) in seen]


def unstarted(files, started):
    """Return the files of a stopped batch that no test event names."""
    named = set(started_files(files, started))
    return [file for file in files if file not in named]


def shader_checks(platform, configuration):
    """Return whether the functional pass of this host checks the shaders of the Prism tests.

    A check reports what a shader does with its inputs, which no host or program configuration changes,
    and it costs several times the shader. One pass of the four is enough: Release on Linux.
    """
    return platform.startswith('linux') and configuration == 'release'


def functional_environment(environment, platform, configuration, checks=None):
    """Return the environment of a functional pass. `checks` forces the shader checks on or off."""
    result = dict(environment)
    if checks is None:
        checks = shader_checks(platform, configuration)
    if checks:
        result.pop('PRISM_CPU_UNCHECKED', None)
    else:
        result['PRISM_CPU_UNCHECKED'] = '1'
    return result


class Runner:
    def __init__(self, source_root, compiler, configuration, workers, logs, timeout, tag=None, environment=None,
                 costs=None, missing=(), *, debug=False):
        self.compiler, self.tag, self.environment = compiler, tag, environment
        self.source_root, self.workers = source_root, workers
        self.logs, self.timeout = logs, timeout
        self.debug = debug
        self.compiler_flags = ['--build-cfg', configuration, '--no-test-jit']
        if debug:
            self.compiler_flags.append('--debug')
        self.jobs = queue.Queue()
        self.lock = threading.Lock()
        self.count = 0
        self.passed, self.failures, self.silent = {}, {}, {}
        self.costs, self.spent, self.pending = costs or {}, {}, []
        self.missing = tuple(sorted(missing))

    def add(self, workspace, module):
        files = test_files(self.source_root / workspace / 'modules' / module, windows=sys.platform == 'win32', tag=self.tag,
                           missing=self.missing)
        self.passed[workspace, module], self.failures[workspace, module], self.silent[workspace, module] = 0, 0, []
        cost = self.costs.get(f'{workspace}/{module}')
        split = batches(files, batch_count(files, self.workers, cost))
        for batch in split:
            expected = math.inf if cost is None else cost / len(split)
            self.pending.append((expected, (workspace, module, batch)))
        return len(files)

    def command(self, workspace, module, files, options):
        """Return the compiler command that builds and runs the tests of `files`."""
        selection = []
        for file in files:
            # A path that starts at the module keeps 'mesh.swg' from selecting 'usd.mesh.swg'.
            selection += ['--test-file', f'modules/{module}/{file}']
        tag = ['--test-tag', self.tag or '!golden']
        # Exclude only what these files declare: a filter that selects zero tests fails.
        texts = [(self.source_root / workspace / 'modules' / module / file).read_text(encoding='utf-8-sig', errors='replace')
                 for file in files] if self.missing else []
        for name in self.missing:
            if any(tagged_with(name).search(text) for text in texts):
                tag += ['--test-tag', '!' + name]
        options = [*self.compiler_flags, *selection, *tag, *options]
        return module_stage(self.compiler, self.source_root, workspace, 'test', module, options).command

    def execute(self, command):
        try:
            result = subprocess.run(command, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                    cwd=self.source_root, env=self.environment, timeout=self.timeout, check=False)
            return result.returncode, result.stdout.decode('utf-8', 'replace')
        except subprocess.TimeoutExpired as error:
            return 1, (error.stdout or b'').decode('utf-8', 'replace') + f'\nmessage: no end after {self.timeout} s\n'

    def build(self, workspace, module):
        """Build the module and what it imports once, before batches compile it side by side."""
        options = [*self.compiler_flags, '--test-tag', BUILD_ONLY_TAG]
        command = module_stage(self.compiler, self.source_root, workspace, 'test', module, options).command
        return self.execute(command)

    def launch(self, workspace, module, files):
        output_directory = self.logs / 'out' / threading.current_thread().name
        if self.debug:
            output_directory.mkdir(parents=True, exist_ok=True)
            output_directory = Path(tempfile.mkdtemp(prefix=f'{module}-', dir=output_directory))
        status, output = self.execute(self.command(workspace, module, files, ['--out-dir', str(output_directory)]))
        if self.debug:
            output = f'debug artifact directory: {output_directory}\n{output}'
        return status, output

    def report(self, workspace, module, name, status, message, log):
        print(f'fail {workspace}/{module} {name} exit={status & 0xffffffff:#x} {message} log={log}', flush=True)

    def run_batch(self, workspace, module, files):
        first = True
        while files:
            while (free := free_memory()) is not None and free < MINIMUM_FREE_MEMORY:
                time.sleep(2)
            begin = time.monotonic()
            status, output = self.launch(workspace, module, files)
            elapsed = time.monotonic() - begin
            started, passed, failed = read_events(output)
            ran = started_files(files, started)
            with self.lock:
                self.count += 1
                self.spent[workspace, module] = self.spent.get((workspace, module), 0) + elapsed
                log = self.logs / f'{module}-{self.count}.log'
                log.write_text(output, encoding='utf-8')
                self.passed[workspace, module] += len(passed)
                print(f'batch {workspace}/{module} files={len(files)} tests={len(started)} time={elapsed:.1f} s log={log}',
                      flush=True)
                match = MESSAGE.search(output)
                message = match.group(1)[:200] if match else ''
                if status:
                    names = failed or [f'files {", ".join(files)}']
                    self.failures[workspace, module] += len(names)
                    for name in names:
                        self.report(workspace, module, name, status, message, log)
                elif first and not ran:
                    # A selection that runs nothing proves nothing, whatever the exit status says.
                    self.failures[workspace, module] += 1
                    self.report(workspace, module, f'files {", ".join(files)}', 1, 'no test of these files started', log)
            remaining = unstarted(files, started)
            first = False
            if not ran or len(remaining) == len(files):
                break
            if not status:
                with self.lock:
                    self.silent[workspace, module] += remaining
                break
            files = remaining

    def work(self):
        while True:
            try:
                job = self.jobs.get_nowait()
            except queue.Empty:
                return
            self.run_batch(*job)

    def run(self):
        for _, job in sorted(self.pending, key=lambda entry: -entry[0]):
            self.jobs.put(job)
        threads = [threading.Thread(target=self.work, name=f'worker{index}') for index in range(self.workers)]
        for thread in threads:
            thread.start()
        for thread in threads:
            thread.join()


def select_modules(source_root, names):
    known = [(workspace, path.name) for workspace in WORKSPACES
             for path in sorted((source_root / workspace / 'modules').iterdir()) if path.is_dir()]
    if not names:
        return [entry for entry in known if not foreign_module(entry[1], windows=sys.platform == 'win32')]
    selected = [tuple(name.split('/', 1)) for name in names]
    for name, module in zip(names, selected):
        if module not in known:
            raise ValueError(f'unknown module {name!r}; use WORKSPACE/NAME with workspace std or apps')
    return selected


def main(arguments=None):
    parser = argparse.ArgumentParser(prog='tool.py batches', description=__doc__.split('\n\n', 1)[1],
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('-bc', '--build-cfg', choices=('release', 'devmode'))
    parser.add_argument('--debug', action='store_true', help='build with debug symbols and keep each batch executable')
    parser.add_argument('--goldens', action='store_true', help='run the goldens, in Release')
    parser.add_argument('--vulkan', action='store_true', help='run the Vulkan integrations, in Release')
    parser.add_argument('--long', action='store_true', help='with --vulkan, run the tests too slow for a software driver')
    parser.add_argument('--module', action='append', default=[], metavar='WORKSPACE/NAME')
    parser.add_argument('--shader-checks', action=argparse.BooleanOptionalAction,
                        help='check the shaders of the functional tests of Prism; by default, in Release on Linux only')
    parser.add_argument('--workers', type=int)
    parser.add_argument('--log-dir', type=Path, help='directory outside the checkout; temporary by default')
    parser.add_argument('--timeout', type=int, default=3600, help='seconds one batch may take, its build included')
    arguments = list(sys.argv[1:] if arguments is None else arguments)
    devmode = arguments[:1] == ['dm']
    args = parser.parse_args(arguments[1:] if devmode else arguments)
    if args.goldens and args.vulkan or args.long and not args.vulkan:
        raise ValueError('--goldens and --vulkan are two passes, and --long needs --vulkan')
    if args.goldens and args.build_cfg == 'devmode':
        raise ValueError('--goldens needs -bc release')
    args.build_cfg = args.build_cfg or ('release' if args.goldens or args.vulkan else 'devmode')
    tag = 'golden' if args.goldens else (LONG_VULKAN_TAG if args.long else VULKAN_TAG) if args.vulkan else None
    if args.workers is None:
        args.workers = default_workers(os.cpu_count() or 1, total_memory(), args.build_cfg, vulkan=args.vulkan)
    if args.workers < 1 or args.timeout < 1:
        raise ValueError('--workers and --timeout need a positive count')
    root = Path(__file__).resolve().parents[2]
    default = root / 'tools/compiler/swc/.output' / ('devmode' if devmode else 'release') / \
        ('swc.exe' if sys.platform == 'win32' else 'swc')
    compiler = Path(os.environ.get('SWC_DEVMODE_COMPILER' if devmode else 'SWC_COMPILER', str(default))).absolute()
    if not compiler.is_file():
        raise ValueError(f'no compiler at {compiler}; build it with `tool.py swc`')
    logs = (args.log_dir or Path(tempfile.mkdtemp(prefix='swag-batches-'))).absolute()
    logs.mkdir(parents=True, exist_ok=True)
    begin = time.monotonic()
    costs_path = root / '.output/batch-costs.json'
    costs = read_costs(costs_path)
    normal_pass = f'{tag or "functional"}-{args.build_cfg}{"-dm" if devmode else ""}'
    pass_name = f'{normal_pass}-debug' if args.debug else normal_pass
    # A test that needs a capability this host lacks is skipped, never reported as a failure.
    missing = {f'needs.{name}' for name, available in probe_capabilities().items() if not available}
    for name in sorted(missing):
        print(f'SKIPPED tests tagged {name}: this host lacks {name[len("needs."):]}', flush=True)
    environment = vulkan_environment(os.environ) if args.vulkan else None
    if tag is None:
        environment = functional_environment(os.environ, sys.platform, args.build_cfg, args.shader_checks)
        state = 'off' if 'PRISM_CPU_UNCHECKED' in environment else 'on'
        print(f'shader checks of the Prism tests: {state}', flush=True)
    runner = Runner(root, compiler, args.build_cfg, args.workers, logs, args.timeout, tag, environment,
                    costs.get(pass_name, costs.get(normal_pass)), missing, debug=args.debug)
    broken = 0
    for workspace, module in select_modules(root, args.module):
        if not test_files(root / workspace / 'modules' / module, windows=sys.platform == 'win32', tag=tag, missing=missing):
            continue
        status, output = runner.build(workspace, module)
        log = logs / f'build-{module}.log'
        log.write_text(output, encoding='utf-8')
        if status and NO_TEST not in output:
            broken += 1
            print(f'fail build {workspace}/{module} exit={status & 0xffffffff:#x} log={log}', flush=True)
            continue
        runner.add(workspace, module)
    print(f'built in {time.monotonic() - begin:.0f} s', flush=True)
    runner.run()
    # A module that failed may have stopped early: its time can raise the kept one, never lower it.
    times = costs.setdefault(pass_name, {})
    for (workspace, module), spent in runner.spent.items():
        kept = times.get(f'{workspace}/{module}', 0) if runner.failures[workspace, module] else 0
        times[f'{workspace}/{module}'] = round(max(spent, kept), 1)
    costs_path.parent.mkdir(parents=True, exist_ok=True)
    costs_path.write_text(json.dumps(costs, indent=1, sort_keys=True), encoding='utf-8')
    for (workspace, module), passed in runner.passed.items():
        silent = runner.silent[workspace, module]
        print(f'{workspace}/{module}: {passed} passed, {runner.failures[workspace, module]} failed')
        if silent:
            print(f'note {workspace}/{module}: no test ran in {", ".join(sorted(silent))}')
    print(f'done in {time.monotonic() - begin:.0f} s, logs in {logs}')
    return int(bool(broken or any(runner.failures.values())))


if __name__ == '__main__':
    try:
        raise SystemExit(main())
    except (OSError, ValueError) as error:
        print(f'error: {error}', file=sys.stderr)
        raise SystemExit(1)
