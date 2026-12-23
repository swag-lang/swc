"""Run the headless tests of std and application modules in parallel batches of files.

Usage: tool.py batches [dm] [-bc release|devmode] [--goldens|--vulkan [--long]] [--module WORKSPACE/NAME] [--workers N]

One process per module stops at the first test that panics and hides every failure after it. This
runner builds each test executable once, runs it over small batches of files, and resumes with the
files that have not started after a failure. A single pass therefore reports every failing file.
The functional tests run by default and the goldens, in Release, with --goldens. --vulkan runs the
Vulkan integrations, in Release, on Linux with the lavapipe driver unless the caller chose one;
--long runs those too slow for a software driver. The other integrations keep their own pass.
"""

import argparse
import ctypes
import os
from pathlib import Path
import queue
import re
import subprocess
import sys
import tempfile
import threading
import time

WORKSPACES = ('std', 'apps')
HOST_DIRECTORIES = {'integration', 'journeys', 'desktop'}
MINIMUM_FREE_MEMORY = 1536 * 1024 * 1024
MAXIMUM_BATCH = 12
EVENT = re.compile(r'\[swag\.test\] event=(start|pass|fail) .*?name=(\S+)')
VULKAN_TAG = 'integration.renderer.vulkan'
LONG_VULKAN_TAG = VULKAN_TAG + '.long'
LAVAPIPE = Path('/usr/share/vulkan/icd.d/lvp_icd.json')
TALLY = re.compile(r'\[swag\.test\] executed=\d+ failed=\d+')
MESSAGE = re.compile(r'^message: (.*)$', re.MULTILINE)


def free_memory():
    """Return the memory a new process can still commit, or None when the host does not say."""
    if sys.platform == 'win32':
        class Status(ctypes.Structure):
            _fields_ = [('length', ctypes.c_ulong), ('load', ctypes.c_ulong)] + [
                (name, ctypes.c_ulonglong) for name in
                ('total', 'available', 'commit_total', 'commit_free', 'virtual_total', 'virtual_free', 'extended')]
        status = Status()
        status.length = ctypes.sizeof(status)
        ctypes.windll.kernel32.GlobalMemoryStatusEx(ctypes.byref(status))
        return min(status.commit_free, status.available * 2)
    try:
        for line in Path('/proc/meminfo').read_text(encoding='ascii').splitlines():
            if line.startswith('MemAvailable:'):
                return int(line.split()[1]) * 1024
    except OSError:
        pass
    return None


def vulkan_environment(environment):
    """Return `environment` set to run Vulkan tests under the validation layer, on Linux on lavapipe."""
    result = dict(environment)
    # Devices that Prism opens for itself, as a View does, run under the validation layer too, and
    # stop the test on any message.
    result.setdefault('SWAG_PRISM_VALIDATION', '1')
    # Render on the Mesa CPU driver unless the caller chose drivers.
    if LAVAPIPE.exists() and not result.get('VK_ICD_FILENAMES') and not result.get('VK_DRIVER_FILES'):
        result['VK_DRIVER_FILES'] = str(LAVAPIPE)
    return result


def test_files(module, *, windows, tag=None):
    """List the module's headless test sources, or those holding `tag`, relative to the module."""
    tagged = tag and re.compile(r'Swag\.TestTag\(\s*"' + re.escape(tag) + r'"\s*\)')
    hosted = HOST_DIRECTORIES if not tag or not tag.startswith('integration.') else ()
    foreign = '.linux.swg' if windows else '.win32.swg'
    files = []
    for source in sorted(module.rglob('*.swg')):
        relative = source.relative_to(module)
        if source.name.endswith(foreign) or set(hosted).intersection(relative.parts[:-1]) or relative.parts[0].startswith('.'):
            continue
        text = source.read_text(encoding='utf-8-sig', errors='replace')
        if re.search(r'^\s*#test\b', text, re.MULTILINE) and (not tagged or tagged.search(text)):
            files.append(relative.as_posix())
    return files


def foreign_module(module, *, windows):
    """Tell whether a module holds the native declarations of the other host."""
    return module == ('linux' if windows else 'win32')


def batches(files, workers):
    """Split the files. Events name a test by its base name, so a batch never repeats one."""
    size = max(1, min(MAXIMUM_BATCH, len(files) // (workers * 4) + 1))
    result, names = [], set()
    for file in files:
        name = file.rsplit('/', 1)[-1].lower()
        if not result or len(result[-1]) == size or name in names:
            result.append([])
            names = set()
        result[-1].append(file)
        names.add(name)
    return result


def build_file(module, files):
    """Return a file whose tests always run, since a filter that selects none is an error."""
    for file in files:
        source = (module / file).read_text(encoding='utf-8-sig', errors='replace')
        if '#global if' not in source and 'Swag.TestTag' not in source:
            return file
    return files[0]


def read_events(output):
    """Return the started, passed and failed tests. A test that never ended counts as failed."""
    started, passed, failed = [], [], []
    for event, name in EVENT.findall(output):
        {'start': started, 'pass': passed, 'fail': failed}[event].append(name)
    if started and not TALLY.search(output) and started[-1] not in passed and started[-1] not in failed:
        failed.append(started[-1])
    return started, passed, failed


def unstarted(files, started):
    """Return the files of a stopped batch that no test event names."""
    seen = {name.rsplit(':', 1)[0].replace('\\', '/').rsplit('/', 1)[-1].lower() for name in started}
    return [file for file in files if file.rsplit('/', 1)[-1].lower() not in seen]


class Runner:
    def __init__(self, bin_root, configuration, workers, logs, timeout, tag=None, environment=None):
        self.tag, self.environment = tag, environment
        self.bin_root, self.configuration, self.workers = bin_root, configuration, workers
        self.logs, self.timeout = logs, timeout
        self.jobs = queue.Queue()
        self.lock = threading.Lock()
        self.count = 0
        self.passed, self.failures = {}, {}

    def add(self, workspace, module):
        files = test_files(self.bin_root / workspace / 'modules' / module, windows=sys.platform == 'win32', tag=self.tag)
        self.passed[workspace, module], self.failures[workspace, module] = 0, 0
        for batch in batches(files, self.workers):
            self.jobs.put((workspace, module, batch))
        return len(files)

    def launch(self, workspace, module, files):
        suffix = '.exe' if sys.platform == 'win32' else ''
        executable = (self.bin_root / workspace / '.output' / module / 'test' / self.configuration / 'x86_64' /
                      (module + '.test' + suffix))
        # A path that starts at the module keeps 'mesh.swg' from selecting 'usd.mesh.swg'.
        selection = ['swag.test-file=' + normalize(f'modules/{module}/{file}') for file in files]
        command = [str(executable), 'swag.test', 'swag.test-tag=' + (self.tag or '!golden'), *selection, 'swag.sandbox',
                   'swag.sandbox.corpus=' + str(self.bin_root / workspace)]
        try:
            result = subprocess.run(command, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                    cwd=self.bin_root.parent, env=self.environment, timeout=self.timeout, check=False)
            return result.returncode, result.stdout.decode('utf-8', 'replace')
        except subprocess.TimeoutExpired as error:
            return 1, (error.stdout or b'').decode('utf-8', 'replace') + f'\nmessage: no end after {self.timeout} s\n'

    def run_batch(self, workspace, module, files):
        while files:
            while (free := free_memory()) is not None and free < MINIMUM_FREE_MEMORY:
                time.sleep(2)
            status, output = self.launch(workspace, module, files)
            started, passed, failed = read_events(output)
            with self.lock:
                self.count += 1
                log = self.logs / f'{module}-{self.count}.log'
                log.write_text(output, encoding='utf-8')
                self.passed[workspace, module] += len(passed)
                if status:
                    names = failed or [f'files {", ".join(files)}']
                    self.failures[workspace, module] += len(names)
                    message = MESSAGE.search(output)
                    for name in names:
                        print(f'fail {workspace}/{module} {name} exit={status & 0xffffffff:#x} '
                              f'{message.group(1)[:200] if message else ""} log={log}', flush=True)
            if not status or not started:
                return
            files = unstarted(files, started)

    def work(self):
        while True:
            try:
                job = self.jobs.get_nowait()
            except queue.Empty:
                return
            self.run_batch(*job)

    def run(self):
        threads = [threading.Thread(target=self.work) for _ in range(self.workers)]
        for thread in threads:
            thread.start()
        for thread in threads:
            thread.join()


def normalize(path):
    return path.lower() if sys.platform == 'win32' else path


def select_modules(bin_root, names):
    known = [(workspace, path.name) for workspace in WORKSPACES
             for path in sorted((bin_root / workspace / 'modules').iterdir()) if path.is_dir()]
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
    parser.add_argument('--goldens', action='store_true', help='run the goldens, in Release')
    parser.add_argument('--vulkan', action='store_true', help='run the Vulkan integrations, in Release')
    parser.add_argument('--long', action='store_true', help='with --vulkan, run the tests too slow for a software driver')
    parser.add_argument('--module', action='append', default=[], metavar='WORKSPACE/NAME')
    parser.add_argument('--workers', type=int)
    parser.add_argument('--log-dir', type=Path, help='directory outside the checkout; temporary by default')
    parser.add_argument('--timeout', type=int, default=900, help='seconds one batch may take')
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
        # The headless tests run parallel jobs of their own. Those of Vulkan mostly wait for one another.
        cores = os.cpu_count() or 1
        args.workers = max(1, min(5, cores * 3 // 4 if args.vulkan else cores // 4))
    if args.workers < 1 or args.timeout < 1:
        raise ValueError('--workers and --timeout need a positive count')
    root = Path(__file__).resolve().parent.parent
    logs = args.log_dir or Path(tempfile.mkdtemp(prefix='swag-batches-'))
    logs.mkdir(parents=True, exist_ok=True)
    begin = time.monotonic()
    runner = Runner(root / 'bin', args.build_cfg, args.workers, logs, args.timeout, tag,
                    vulkan_environment(os.environ) if args.vulkan else None)
    broken = 0
    for workspace, module in select_modules(root / 'bin', args.module):
        files = test_files(root / 'bin' / workspace / 'modules' / module, windows=sys.platform == 'win32', tag=tag)
        if not files:
            continue
        # The executable holds every test, whatever the filter: one file is enough to build it.
        log = logs / f'build-{module}.log'
        with log.open('wb') as stream:
            status = subprocess.call([sys.executable, str(root / 'tools/tool.py'), workspace, *(['dm'] if devmode else []),
                                      'test', module, '-bc', args.build_cfg, '--test-file',
                                      f'modules/{module}/{build_file(root / "bin" / workspace / "modules" / module, files)}'], stdout=stream, stderr=subprocess.STDOUT)
        if status and 'event=start' not in log.read_text(encoding='utf-8', errors='replace'):
            broken += 1
            print(f'fail build {workspace}/{module} exit={status & 0xffffffff:#x} log={log}', flush=True)
            continue
        runner.add(workspace, module)
    print(f'built in {time.monotonic() - begin:.0f} s', flush=True)
    runner.run()
    for (workspace, module), passed in runner.passed.items():
        print(f'{workspace}/{module}: {passed} passed, {runner.failures[workspace, module]} failed')
    print(f'done in {time.monotonic() - begin:.0f} s, logs in {logs}')
    return int(bool(broken or any(runner.failures.values())))


if __name__ == '__main__':
    try:
        raise SystemExit(main())
    except (OSError, ValueError) as error:
        print(f'error: {error}', file=sys.stderr)
        raise SystemExit(1)
