"""Check the native compute examples without a display or a Vulkan driver on glibc Linux."""

import argparse
import os
from pathlib import Path
import platform
import re
import shutil
import signal
import subprocess
import sys
import tempfile


ROOT = Path(__file__).resolve().parents[3]
GLIBC_INTERPRETER = '/lib64/ld-linux-x86-64.so.2'
GLIBC_LIBC = re.compile(r'^\s*libc\.so\.6 => (/.+) \(', re.MULTILINE)
VULKAN_LIBRARY = re.compile(r'\bfile=(?:[^;\n]*/)?libvulkan\.so(?:\.\d+)*(?=\s|$)')
SOFTWARE_RESULT = re.compile(r'^Computed and verified 13 values on .+ \(software adapter\)\.$', re.MULTILINE)
MISSING_DRIVER = 'No usable Vulkan driver could create a Vulkan 1.3 instance'
MISSING_LOADER = 'The Vulkan loader libvulkan.so.1 is unavailable'
MISSING_HARDWARE = 'Vulkan found no integrated or discrete GPU'
NATIVE_RUNTIME_ERROR = 102
GPU_UNAVAILABLE = 'GPU unavailable: '


def run_logged(command, log, timeout, environment):
    with log.open('wb') as stream:
        process = subprocess.Popen(command, cwd=ROOT, env=environment,
                                   stdout=stream, stderr=subprocess.STDOUT, start_new_session=True)
        try:
            return process.wait(timeout=timeout)
        except (subprocess.TimeoutExpired, KeyboardInterrupt) as error:
            try:
                os.killpg(process.pid, signal.SIGKILL)
            except ProcessLookupError:
                pass
            process.wait()
            if isinstance(error, KeyboardInterrupt):
                raise
            return None


def run_example(name, output, compiler, timeout, bwrap, *, unavailable_exit=None,
                expected_line=None, software_icd=None):
    directory = output / name
    native = directory / 'out' / name
    for folder in ('out', 'work', 'tmp'):
        (directory / folder).mkdir(parents=True)

    environment = os.environ.copy()
    # With no home directory in the child environment, swc leaves the user's cache alone.
    for variable in ('HOME', 'DISPLAY', 'WAYLAND_DISPLAY', 'SWC_COMPILER', 'SWAG_VULKAN_ADAPTER',
                     'VK_ADD_DRIVER_FILES', 'VK_LOADER_DRIVERS_SELECT', 'VK_LOADER_DRIVERS_DISABLE'):
        environment.pop(variable, None)
    if compiler is not None:
        environment['SWC_COMPILER'] = str(compiler)
    manifest = str(software_icd if software_icd is not None else directory / 'missing-icd.json')
    environment.update(
        TMPDIR=str(directory / 'tmp'),
        VK_DRIVER_FILES=manifest,
        VK_ICD_FILENAMES=manifest,
        SWAG_GPU_VALIDATION='0',
        LD_DEBUG='libs,files',
        LD_DEBUG_OUTPUT=str(directory / 'loader'),
    )
    command = [sys.executable, str(ROOT / 'tools/tool.py'), 'scripts', 'run', name,
               '-bc', 'release', '-e', 'native', '--out-dir', str(native.parent),
               '--work-dir', str(directory / 'work')]
    log = directory / 'run.log'
    code = run_logged(command, log, timeout, environment)
    if code is None:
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
    if unavailable_exit is not None:
        prefix = GPU_UNAVAILABLE if unavailable_exit == 0 else 'error: '
        messages = (MISSING_HARDWARE,) if software_icd is not None else (MISSING_DRIVER, MISSING_LOADER)
        status = 'run ok: native' if unavailable_exit == 0 else 'error[cmd_err_native_artifact_failed]'
        if (code == 0) != (unavailable_exit == 0) or status not in output_text or not probed_vulkan:
            return report_failure(name, 'unexpected exit status when Vulkan was unavailable', log)
        diagnostics = tuple(prefix + message for message in messages)
        if not any(line.startswith(diagnostics) for line in output_text.splitlines()):
            return report_failure(name, 'expected a Vulkan availability diagnostic', log)
        print(f'{name} reported unavailable hardware after probing Vulkan')
    else:
        if code != 0 or 'run ok: native' not in output_text:
            return report_failure(name, 'expected a successful native run', log)
        if software_icd is not None:
            result = SOFTWARE_RESULT.search(output_text)
            if not probed_vulkan or result is None:
                return report_failure(name, 'expected verified results on a Vulkan software adapter', log)
            print(f'{name} reported {result[0]!r}')
            return True
        if probed_vulkan:
            return report_failure(name, 'the CPU run probed the Vulkan loader', log)
        if expected_line is not None and expected_line not in output_text.splitlines():
            return report_failure(name, f'expected the output line {expected_line!r}', log)
        print(f'{name} passed without probing Vulkan')
    return bwrap is None or run_without_loader(native, bwrap, timeout, unavailable_exit=unavailable_exit,
                                               expected_line=expected_line)


def run_without_loader(native, bwrap, timeout, *, unavailable_exit, expected_line):
    directory = native.parent.parent
    name = native.name
    environment = {key: value for key, value in os.environ.items() if not key.startswith('LD_')}
    dependencies = directory / 'linked-libraries.log'
    code = run_logged(['ldd', str(native)], dependencies, timeout, environment)
    libc = GLIBC_LIBC.search(dependencies.read_text(errors='replace'))
    if code != 0 or libc is None or not Path(libc[1]).is_file():
        return report_failure(name, 'ldd could not locate libc.so.6 for the native executable', dependencies)

    # Mount only the two glibc files and the executable.
    command = [bwrap, '--unshare-user', '--unshare-pid', '--die-with-parent', '--clearenv',
               '--dev', '/dev', '--proc', '/proc', '--chdir', '/',
               '--ro-bind', GLIBC_INTERPRETER, GLIBC_INTERPRETER,
               '--ro-bind', libc[1], '/lib/libc.so.6',
               '--ro-bind', str(native), '/compute',
               '--setenv', 'LD_LIBRARY_PATH', '/lib', '--setenv', 'LD_DEBUG', 'libs,files',
               '--', '/compute', 'swag.sandbox']
    log = directory / 'without-loader.log'
    code = run_logged(command, log, timeout, environment)
    if code is None:
        return report_failure(name, f'loader-free run timed out after {timeout} seconds', log)

    trace = log.read_text(errors='replace')
    if 'needed by /compute [0]' not in trace:
        return report_failure(name, 'expected a glibc loader trace inside the bubblewrap sandbox', log)
    probed_vulkan = VULKAN_LIBRARY.search(trace) is not None
    if unavailable_exit is not None:
        prefix = GPU_UNAVAILABLE if unavailable_exit == 0 else 'error: '
        reported = any(line.startswith(prefix + MISSING_LOADER) for line in trace.splitlines())
        if code != unavailable_exit or not probed_vulkan or not reported:
            return report_failure(name, 'expected the native missing Vulkan loader diagnostic', log)
        print(f'{name} reported the missing Vulkan loader inside bubblewrap (exit {code})')
    else:
        if code != 0 or probed_vulkan:
            return report_failure(name, 'expected a successful sandbox run without a Vulkan probe', log)
        if expected_line is not None and expected_line not in trace.splitlines():
            return report_failure(name, f'expected the output line {expected_line!r}', log)
        print(f'{name} passed inside bubblewrap without probing Vulkan')
    return True


def report_failure(name, reason, log):
    print(f'{name} failed. {reason}. See {log}.', file=sys.stderr)
    print(log.read_text(errors='replace'), end='', file=sys.stderr)
    return False


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output-dir', type=Path, help='New directory outside the checkout for test evidence.')
    parser.add_argument('--compiler', type=Path, help='Override the checkout Release compiler.')
    parser.add_argument('--timeout', type=int, default=120, help='Time limit in seconds for each subprocess.')
    parser.add_argument('--without-loader', action='store_true',
                        help='Also run each native executable in bubblewrap without libvulkan (x86-64 Linux).')
    parser.add_argument('--software-icd', type=Path, metavar='PATH',
                        help='Also verify software Vulkan with the selected ICD manifest.')
    args = parser.parse_args()
    if not sys.platform.startswith('linux'):
        parser.error('the loader trace requires glibc Linux')
    if args.timeout <= 0:
        parser.error('--timeout must be positive')

    software_icd = args.software_icd.resolve() if args.software_icd is not None else None
    if software_icd is not None and not software_icd.is_file():
        parser.error(f'Vulkan ICD manifest does not exist: {software_icd}')

    bwrap = None
    if args.without_loader:
        if platform.machine() != 'x86_64' or not Path(GLIBC_INTERPRETER).is_file():
            parser.error('--without-loader requires the x86-64 glibc interpreter')
        bwrap = shutil.which('bwrap')
        if bwrap is None or shutil.which('ldd') is None:
            parser.error('--without-loader requires bubblewrap (bwrap) and ldd')

    if args.output_dir is None:
        output = Path(tempfile.mkdtemp(prefix='swag-headless-compute-')).resolve()
    else:
        output = args.output_dir.resolve()
        if output.is_relative_to(ROOT) or output.exists():
            parser.error('--output-dir must be a new directory outside the checkout')
        output.mkdir(parents=True)
    print(f'Output in {output}', flush=True)

    compiler = args.compiler.resolve() if args.compiler is not None else None
    results = [run_example('parallel-compute', output, compiler, args.timeout, bwrap),
               run_example('parallel-compute-gpu', output, compiler, args.timeout, bwrap, unavailable_exit=0),
               run_example('pixel-compute', output, compiler, args.timeout, bwrap),
               run_example('pixel-compute-batch', output, compiler, args.timeout, bwrap,
                           expected_line='placement=ComputePlacement.Cpu pixels=209'),
               run_example('gpu-compute', output, compiler, args.timeout, bwrap, unavailable_exit=NATIVE_RUNTIME_ERROR)]
    if software_icd is not None:
        print(f'Software Vulkan ICD {software_icd}', flush=True)
        software_output = output / 'software-vulkan'
        results.append(run_example('gpu-compute', software_output, compiler, args.timeout, None,
                                   software_icd=software_icd))
        results.append(run_example('parallel-compute-gpu', software_output, compiler, args.timeout, None,
                                   unavailable_exit=0, software_icd=software_icd))
    return 0 if all(results) else 1


if __name__ == '__main__':
    try:
        sys.exit(main())
    except OSError as error:
        print(f'headless-compute failed. {error}', file=sys.stderr)
        sys.exit(1)
