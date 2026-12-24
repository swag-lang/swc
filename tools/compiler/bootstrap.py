"""Build swcs, the compiler written in Swag, from its frozen predecessor.

Usage: tool.py swcs [build|check|package] [--base FILE] [--output DIR]

build    The base compiler builds the current sources, then each result builds them again until two
         results in a row are identical. That one becomes `release/swcs`, and builds `devmode/swcs`.
check    Build, then run the tests of the compiler module with the result.
package  Check, then write one compiler for each system, with the file that pins them as the next base.

The base is, in this order, the file of --base or SWCS_BASE, the release that `swcs-base.json` pins,
or the `swc` of the checkout.
"""

import argparse
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import urllib.request


ROOT = Path(__file__).resolve().parents[2]
SOURCES = ROOT / 'tools/compiler/swcs'
PIN = ROOT / 'tools/compiler/swcs-base.json'
# swcs finds the runtime and `std` from the directories above its own.
OUTPUT = SOURCES / '.output'
SYSTEMS = {'windows': 'swcs-windows-x86_64.exe', 'linux': 'swcs-linux-x86_64'}
# The base gives the code of its own generation to the first result, so the second one can differ
# from it. The third one is built by the code of the current sources alone.
GENERATIONS = 3
# swc sometimes resolves an import too early (compiler.frontend.046).
SWC_ATTEMPTS = 3


def host():
    return 'windows' if sys.platform == 'win32' else 'linux'


def program(directory, name='swcs'):
    return directory / (name + ('.exe' if host() == 'windows' else ''))


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def pinned_base(pin, output):
    """Return the base that `pin` names, from `output` when its content is the expected one."""
    release = json.loads(pin.read_text(encoding='utf-8'))
    asset = release['assets'].get(host())
    if asset is None:
        raise ValueError(f'{pin.name} pins no compiler for {host()}')
    target = program(output / 'base')
    if target.is_file() and digest(target) == asset['sha256']:
        return target
    target.parent.mkdir(parents=True, exist_ok=True)
    partial = target.with_name(target.name + '.partial')
    print(f'download {release["tag"]} {asset["url"]}', flush=True)
    with urllib.request.urlopen(asset['url'], timeout=60) as source, partial.open('wb') as copy:
        shutil.copyfileobj(source, copy)
    if digest(partial) != asset['sha256']:
        partial.unlink()
        raise ValueError(f'the content of {asset["url"]} is not the one that {pin.name} pins')
    partial.chmod(0o755)
    partial.replace(target)
    return target


def find_base(requested, output, pin=PIN):
    """Return the base compiler, and whether it is the C++ one."""
    requested = requested or os.environ.get('SWCS_BASE')
    if requested:
        base = Path(requested).absolute()
        if not base.is_file():
            raise ValueError(f'base compiler not found: {base}')
        return base, base.stem == 'swc'
    if pin.is_file():
        return pinned_base(pin, output), False
    base = program(ROOT / 'bin', 'swc')
    if not base.is_file():
        raise ValueError(f'no base compiler: {pin.name} pins none and {base} does not exist')
    return base, True


def build_command(compiler, is_swc, directory, configuration, system=None):
    if is_swc:
        return [str(compiler), 'build', '--module', str(SOURCES), '-bc', configuration, '-od', str(directory)]
    command = [str(compiler), 'build', '--workspace', str(ROOT / 'bin/std'), '--module', str(SOURCES),
               '--artifact-kind', 'executable', '--artifact-name', 'swcs', '-bc', configuration, '-od', str(directory)]
    return command + (['--os', system] if system else [])


def build(compiler, is_swc, directory, configuration='release', system=None):
    """Build the current sources with `compiler`, and return the program."""
    directory.mkdir(parents=True, exist_ok=True)
    name = 'swcs' + ('.exe' if (system or host()) == 'windows' else '')
    target = directory / name
    target.unlink(missing_ok=True)
    for attempt in range(SWC_ATTEMPTS if is_swc else 1):
        result = subprocess.run(build_command(compiler, is_swc, directory, configuration, system), cwd=ROOT,
                                stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, errors='replace', check=False)
        if result.returncode == 0 and target.is_file():
            return target
    print(result.stdout, end='')
    raise ValueError(f'{compiler} did not build {target}')


def install(source, target):
    """Replace `target` in one step, so that a command never starts half a compiler."""
    target.parent.mkdir(parents=True, exist_ok=True)
    partial = target.with_name(target.name + '.partial')
    shutil.copy2(source, partial)
    for old in target.parent.glob(target.name + '.old-*'):
        try:
            old.unlink()
        except OSError:
            pass  # A command still runs it.
    if target.is_file():
        # Windows refuses to replace a running program, but it can be renamed.
        target.rename(target.with_name(f'{target.name}.old-{os.getpid()}'))
    partial.rename(target)


def build_generations(base, is_swc, output):
    """Build until two results in a row are identical, and install the last one."""
    print(f'base {base} {digest(base)[:16]}', flush=True)
    previous = None
    compiler = base
    for number in range(1, GENERATIONS + 1):
        compiler = build(compiler, is_swc and number == 1, output / f'stage{number}')
        current = digest(compiler)
        print(f'stage {number} {current[:16]} {compiler.stat().st_size} bytes', flush=True)
        if current == previous:
            break
        previous = current
    else:
        raise ValueError(f'{GENERATIONS} generations gave no two identical compilers in a row')
    release = program(output / 'release')
    install(compiler, release)
    install(build(release, False, output / 'stage-devmode', 'devmode'), program(output / 'devmode'))
    print(f'ready {release}', flush=True)
    return release


def check(compiler):
    """Run the tests of the compiler module with `compiler`."""
    command = [str(compiler), 'test', '--workspace', str(ROOT / 'bin/std'), '--workspace-module', 'compiler',
               '-bc', 'release', '--num-cores', '0']
    if subprocess.run(command, cwd=ROOT, check=False).returncode:
        raise ValueError('the tests of the compiler module do not pass')


def package(compiler, output):
    """Write the compilers of the next release, and the pin that names them."""
    directory = output / 'package'
    shutil.rmtree(directory, ignore_errors=True)
    directory.mkdir(parents=True)
    commit = subprocess.run(['git', 'rev-parse', 'HEAD'], cwd=ROOT, stdout=subprocess.PIPE, text=True, check=True).stdout.strip()
    if subprocess.run(['git', 'status', '--porcelain'], cwd=ROOT, stdout=subprocess.PIPE, text=True, check=True).stdout.strip():
        raise ValueError('commit the changes of the checkout first: the release names its commit')
    tag = 'swcs-' + commit[:10]
    pin = {'tag': tag, 'commit': commit, 'assets': {}}
    for system, name in SYSTEMS.items():
        source = build(compiler, False, output / f'stage-{system}', system=system)
        shutil.copy2(source, directory / name)
        pin['assets'][system] = {'url': f'https://github.com/swag-lang/swc/releases/download/{tag}/{name}',
                                 'sha256': digest(directory / name)}
    (directory / PIN.name).write_text(json.dumps(pin, indent=4) + '\n', encoding='utf-8', newline='\n')
    print(f'packaged {tag} in {directory}', flush=True)


def main(arguments=None):
    parser = argparse.ArgumentParser(prog='tool.py swcs', description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('action', nargs='?', choices=('build', 'check', 'package'), default='build')
    parser.add_argument('--base', help='use this compiler as the base')
    parser.add_argument('--output', type=Path, default=OUTPUT, help='write the compilers in this directory')
    options = parser.parse_args(arguments)
    output = options.output.absolute()
    base, is_swc = find_base(options.base, output)
    compiler = build_generations(base, is_swc, output)
    if options.action != 'build':
        check(compiler)
    if options.action == 'package':
        package(compiler, output)
    return 0


if __name__ == '__main__':
    try:
        raise SystemExit(main())
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        print(f'error: {error}', file=sys.stderr, flush=True)
        raise SystemExit(1)
