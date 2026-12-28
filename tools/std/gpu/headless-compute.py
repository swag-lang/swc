"""Check the native compute examples without a display or a Vulkan driver on glibc Linux."""

import argparse
import os
from pathlib import Path
import re
import signal
import subprocess
import sys
import tempfile


ROOT = Path(__file__).resolve().parents[3]
VULKAN_LIBRARY = re.compile(r'\bfile=(?:[^;\n]*/)?libvulkan\.so(?:\.\d+)*(?=\s|$)')
VULKAN_FAILURES = (
    'No usable Vulkan driver could create a Vulkan 1.3 instance',
    'The Vulkan loader libvulkan.so.1 is unavailable',
)


def run_example(name, output, compiler, timeout, *, requires_vulkan=False):
    directory = output / name
    native = directory / 'out' / name
    for folder in ('out', 'work', 'tmp'):
        (directory / folder).mkdir(parents=True)

    environment = os.environ.copy()
    # With no home directory in the child environment, swc leaves the user's cache alone.
    for variable in ('HOME', 'DISPLAY', 'WAYLAND_DISPLAY', 'VK_ADD_DRIVER_FILES', 'SWC_COMPILER'):
        environment.pop(variable, None)
    if compiler is not None:
        environment['SWC_COMPILER'] = str(compiler)
    missing_icd = str(directory / 'missing-icd.json')
    environment.update(
        TMPDIR=str(directory / 'tmp'),
        VK_DRIVER_FILES=missing_icd,
        VK_ICD_FILENAMES=missing_icd,
        SWAG_GPU_VALIDATION='0',
        LD_DEBUG='libs,files',
        LD_DEBUG_OUTPUT=str(directory / 'loader'),
    )
    command = [sys.executable, str(ROOT / 'tools/tool.py'), 'scripts', 'run', name,
               '-bc', 'release', '-e', 'native', '--out-dir', str(native.parent),
               '--work-dir', str(directory / 'work')]
    log = directory / 'run.log'
    with log.open('wb') as stream:
        process = subprocess.Popen(command, cwd=ROOT, env=environment,
                                   stdout=stream, stderr=subprocess.STDOUT, start_new_session=True)
        try:
            code = process.wait(timeout=timeout)
        except (subprocess.TimeoutExpired, KeyboardInterrupt) as error:
            try:
                os.killpg(process.pid, signal.SIGKILL)
            except ProcessLookupError:
                pass
            process.wait()
            if isinstance(error, KeyboardInterrupt):
                raise
            return report_failure(name, f'run timed out after {timeout} seconds', log)

    # LD_DEBUG also traces Python and the compiler. Identify the native executable's own record.
    traces = []
    for path in directory.glob('loader.*'):
        trace = path.read_text(errors='replace')
        if f'needed by {native} [0]' in trace:
            traces.append(trace)
    if len(traces) != 1:
        return report_failure(name, 'expected one glibc loader trace for the native executable', log)

    output_text = log.read_text(errors='replace')
    probed_vulkan = VULKAN_LIBRARY.search(traces[0]) is not None
    if requires_vulkan:
        if code == 0 or 'error[cmd_err_native_artifact_failed]' not in output_text or not probed_vulkan:
            return report_failure(name, 'expected a native failure after probing Vulkan', log)
        if not any(f'error: {message}' in output_text for message in VULKAN_FAILURES):
            return report_failure(name, 'expected the missing Vulkan loader or driver diagnostic', log)
        print(f'{name} reported unavailable Vulkan after probing the loader')
    else:
        if code != 0 or 'run ok: native' not in output_text:
            return report_failure(name, 'expected a successful native run', log)
        if probed_vulkan:
            return report_failure(name, 'the CPU run probed the Vulkan loader', log)
        print(f'{name} passed without probing Vulkan')
    return True


def report_failure(name, reason, log):
    print(f'{name} failed. {reason}. See {log}.', file=sys.stderr)
    print(log.read_text(errors='replace'), end='', file=sys.stderr)
    return False


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output-dir', type=Path, help='New directory outside the checkout for test evidence.')
    parser.add_argument('--compiler', type=Path, help='Override the checkout Release compiler.')
    parser.add_argument('--timeout', type=int, default=120, help='Time limit in seconds for each example.')
    args = parser.parse_args()
    if not sys.platform.startswith('linux'):
        parser.error('the loader trace requires glibc Linux')
    if args.timeout <= 0:
        parser.error('--timeout must be positive')

    if args.output_dir is None:
        output = Path(tempfile.mkdtemp(prefix='swag-headless-compute-')).resolve()
    else:
        output = args.output_dir.resolve()
        if output.is_relative_to(ROOT) or output.exists():
            parser.error('--output-dir must be a new directory outside the checkout')
        output.mkdir(parents=True)
    print(f'Output in {output}', flush=True)

    compiler = args.compiler.resolve() if args.compiler is not None else None
    results = [run_example('parallel-compute', output, compiler, args.timeout),
               run_example('pixel-compute', output, compiler, args.timeout),
               run_example('gpu-compute', output, compiler, args.timeout, requires_vulkan=True)]
    return 0 if all(results) else 1


if __name__ == '__main__':
    try:
        sys.exit(main())
    except OSError as error:
        print(f'headless-compute failed. {error}', file=sys.stderr)
        sys.exit(1)
