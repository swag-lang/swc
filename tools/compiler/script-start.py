"""Run the example scripts as `swc script.swgs` does, for a few frames.

Usage: script-start.py <compiler> <folder> [--script <name>] [--frames <count>] [--jobs <count>] [--timeout <seconds>]

`swc smoke` writes an executable. This one goes through the start of a script, which can run before all of its functions
are compiled. The cache is a new one, so that nothing comes from another run. The first script of a cache starts whole,
and the next ones leave for later the functions that the others did not use.
"""

import argparse
from concurrent.futures import ThreadPoolExecutor
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time


def run(compiler, script, home, frames, timeout):
    environment = {**os.environ, 'HOME': str(home), 'LOCALAPPDATA': str(home)}
    command = [str(compiler), str(script), f'swag.smoke={frames}', 'swag.sandbox']
    start = time.monotonic()
    try:
        result = subprocess.run(command, capture_output=True, text=True, errors='replace', env=environment, timeout=timeout)
        code, output = result.returncode, result.stdout + result.stderr
    except subprocess.TimeoutExpired as error:
        parts = [part.decode(errors='replace') if isinstance(part, bytes) else part or '' for part in (error.stdout, error.stderr)]
        code, output = None, ''.join(parts)
    seconds = time.monotonic() - start
    if code == 0:
        print(f'ok: {script.stem}, {seconds:.1f} s', flush=True)
        return True
    print(f'error: {script.stem}, ' + (f'no end after {timeout} s' if code is None else f'exit code {code}, {seconds:.1f} s') +
          '\n' + output.strip(), flush=True)
    return False


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('compiler', type=Path)
    parser.add_argument('folder', type=Path)
    parser.add_argument('--script', action='append', default=[])
    parser.add_argument('--frames', type=int, default=5)
    parser.add_argument('--jobs', type=int, default=min(3, os.cpu_count() or 1))
    parser.add_argument('--timeout', type=int, default=180)
    options = parser.parse_args()
    scripts = [script for script in sorted(options.folder.glob('*.swgs')) if not options.script or script.stem in options.script]
    if not scripts:
        print('error: no script to run')
        return 1

    def run_group(group):
        with tempfile.TemporaryDirectory(prefix='swag-start-', ignore_cleanup_errors=True) as home:
            return [run(options.compiler.resolve(), script, home, options.frames, options.timeout) for script in group]

    groups = [group for group in (scripts[i::options.jobs] for i in range(options.jobs)) if group]
    with ThreadPoolExecutor(len(groups)) as pool:
        results = [result for part in pool.map(run_group, groups) for result in part]
    print(f'{"ok" if all(results) else "error"}: {sum(results)} of {len(results)} scripts started and ended')
    return 0 if all(results) else 1


if __name__ == '__main__':
    sys.exit(main())
