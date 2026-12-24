"""Build swc, the compiler written in Swag, from its frozen predecessor.

Usage: tool.py swc [build|check|package|package-apps] [--base FILE] [--output DIR]

build    The base compiler builds the current sources, then each result builds them again until two
         results in a row are identical. That one becomes `release/swc`, and builds `devmode/swc`.
check    Build, then run the tests of the compiler module with the result.
package  Give the compiler the next build number, check it, then write the files of a release: the compiler
         for both systems, the applications for this one, in release and in devmode, and the file that
         pins the next base.
package-apps  Build, then write the applications for this system, with the version of the sources. Run it
         on the other system, on the commit of the release.

The base is, in this order, the file of --base or SWC_BASE, the release that `swc-base.json` pins,
or the `swc-cpp` of the checkout.
"""

import argparse
from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tarfile
import urllib.request
import zipfile


ROOT = Path(__file__).resolve().parents[2]
SOURCES = ROOT / 'tools/compiler/swc'
PIN = ROOT / 'tools/compiler/swc-base.json'
VERSION = ROOT / 'bin/std/modules/compiler/src/version.swg'
BUILD_NUMBER = re.compile(r'(?<=const CompilerBuildNum = )\d+')
# The number that swc took from swc-cpp, before its first release.
FIRST_BUILD_NUMBER = 1197
# swc finds the runtime and `std` from the directories above its own.
OUTPUT = SOURCES / '.output'
SYSTEMS = ('windows', 'linux')
APPLICATIONS = ('swagcapture', 'swagscope', 'swagvault')
ARCHIVE_WORKERS = 6
# What a user reads first, in each archive and on the page of the release.
TEXTS = ROOT / 'tools/compiler/release'
# Files of a Windows build that the same directory can hold on Linux.
FOREIGN = ('.exe', '.dll', '.sys', '.msi', '.pdb')
# The base gives the code of its own generation to the first result, so the second one can differ
# from it. The third one is built by the code of the current sources alone.
GENERATIONS = 3
# swc-cpp sometimes resolves an import too early (compiler.frontend.046).
CPP_ATTEMPTS = 3


def host():
    return 'windows' if sys.platform == 'win32' else 'linux'


def program(directory, name='swc'):
    return directory / (name + ('.exe' if host() == 'windows' else ''))


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def extract(archive, member, target):
    """Write the file `member` of a release archive to `target`."""
    if zipfile.is_zipfile(archive):
        with zipfile.ZipFile(archive) as files, files.open(member) as source, target.open('wb') as copy:
            shutil.copyfileobj(source, copy)
        return
    with tarfile.open(archive) as files, files.extractfile(member) as source, target.open('wb') as copy:
        shutil.copyfileobj(source, copy)


def pinned_base(pin, output):
    """Return the base that `pin` names, from `output` when its content is the expected one.

    It is the compiler of the archive that users download.
    """
    release = json.loads(pin.read_text(encoding='utf-8'))
    asset = release['assets'].get(host())
    if asset is None:
        raise ValueError(f'{pin.name} pins no compiler for {host()}')
    target = program(output / 'base')
    if target.is_file() and digest(target) == asset['sha256']:
        return target
    target.parent.mkdir(parents=True, exist_ok=True)
    partial, archive = target.with_name(target.name + '.partial'), target.with_name('archive.partial')
    print(f'download {release["tag"]} {asset["url"]}', flush=True)
    with urllib.request.urlopen(asset['url'], timeout=60) as source, archive.open('wb') as copy:
        shutil.copyfileobj(source, copy)
    extract(archive, asset['program'], partial)
    archive.unlink()
    if digest(partial) != asset['sha256']:
        partial.unlink()
        raise ValueError(f'the content of {asset["url"]} is not the one that {pin.name} pins')
    partial.chmod(0o755)
    partial.replace(target)
    return target


def find_base(requested, output, pin=PIN):
    """Return the base compiler, and whether it is the C++ one."""
    requested = requested or os.environ.get('SWC_BASE')
    if requested:
        base = Path(requested).absolute()
        if not base.is_file():
            raise ValueError(f'base compiler not found: {base}')
        return base, base.stem == 'swc-cpp'
    if pin.is_file():
        return pinned_base(pin, output), False
    base = program(ROOT / 'bin', 'swc-cpp')
    if not base.is_file():
        raise ValueError(f'no base compiler: {pin.name} pins none and {base} does not exist')
    return base, True


def build_command(compiler, directory, configuration, system=None):
    command = [str(compiler), 'build', '--module', str(SOURCES), '-bc', configuration, '--out-dir', str(directory)]
    return command + (['--os', system] if system else [])


def build(compiler, is_cpp, directory, configuration='release', system=None):
    """Build the current sources with `compiler`, and return the program."""
    directory.mkdir(parents=True, exist_ok=True)
    name = 'swc' + ('.exe' if (system or host()) == 'windows' else '')
    target = directory / name
    target.unlink(missing_ok=True)
    for attempt in range(CPP_ATTEMPTS if is_cpp else 1):
        result = subprocess.run(build_command(compiler, directory, configuration, system), cwd=ROOT,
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


def build_generations(base, is_cpp, output):
    """Build until two results in a row are identical, and install the last one."""
    print(f'base {base} {digest(base)[:16]}', flush=True)
    previous = None
    compiler = base
    for number in range(1, GENERATIONS + 1):
        compiler = build(compiler, is_cpp and number == 1, output / f'stage{number}')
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


def next_version(source=VERSION, pin=PIN):
    """Give the sources the build number that follows the published one, and return the version.

    A second package before the release is published keeps the number.
    """
    published = json.loads(pin.read_text(encoding='utf-8'))['build'] if pin.is_file() else FIRST_BUILD_NUMBER
    text = source.read_bytes().decode('utf-8')
    source.write_bytes(BUILD_NUMBER.sub(str(published + 1), text).encode('utf-8'))
    return version_in(source), published + 1


def version_in(source=VERSION):
    """Return the version that the sources give to the compiler, such as `0.1.1198`."""
    text = source.read_text(encoding='utf-8')
    return '.'.join(re.search(rf'const Compiler{name}\s*= (\d+)', text).group(1) for name in ('Version', 'Revision', 'BuildNum'))


def library_files():
    """Return the whole `bin/` of the repository, which a user of the compiler needs beside it."""
    listed = subprocess.run(['git', 'ls-files', '-z', 'bin'], cwd=ROOT,
                            stdout=subprocess.PIPE, check=True).stdout.decode('utf-8').split('\0')
    return [(ROOT / name, name[len('bin/'):]) for name in listed if name]


def program_files(directory):
    """Return what a build left for its user in `directory`: the program, its symbols and its libraries."""
    return [(path, path.name) for path in sorted(directory.iterdir())
            if path.is_file() and not path.name.startswith('.') and path.suffix != '.swgsrc']


def guide(name, version, directory):
    """Write the text `name` of the release for its version, and return its path."""
    text = (TEXTS / f'{name}.md').read_text(encoding='utf-8').replace('{version}', version)
    target = directory / f'{name}.md'
    target.parent.mkdir(parents=True, exist_ok=True)
    target.write_text(text, encoding='utf-8', newline='\n')
    return target


def write_archive(target, name, files, programs):
    """Write `files` under the folder `name`, as a zip for Windows and as a tar for Linux."""
    files = [*files, (ROOT / 'LICENCE', 'LICENCE'), (ROOT / 'bin/THIRDPARTY.md', 'THIRDPARTY.md')]
    chosen = {place: source for source, place in reversed(files)}
    if target.suffix == '.zip':
        with zipfile.ZipFile(target, 'w', zipfile.ZIP_DEFLATED) as archive:
            for place, source in sorted(chosen.items()):
                archive.write(source, f'{name}/{place}')
        return

    def owner(entry):
        # The account that packages is nobody's concern, and Windows has no executable bit.
        entry.uid = entry.gid = 0
        entry.uname = entry.gname = ''
        entry.mode = 0o755 if entry.name.rsplit('/', 1)[-1] in programs else 0o644
        return entry
    with tarfile.open(target, 'w:gz', compresslevel=6) as archive:
        for place, source in sorted(chosen.items()):
            archive.add(source, f'{name}/{place}', filter=owner)


def archive_jobs(directory, version, system, configuration, app, files):
    suffix = '' if configuration == 'release' else '-' + configuration
    name = f'{app}-{version}-{system}-x86_64{suffix}'
    target = directory / (name + ('.zip' if system == 'windows' else '.tar.gz'))
    return target, name, files, {app}


def package_programs(compiler, output, version, system_builds):
    """Archive the compilers of `system_builds`, and the applications built for this system."""
    directory, texts = output / 'package', output / 'texts'
    jobs = []
    library = library_files() if system_builds else []
    for system in {system: None for system, _ in system_builds}:
        # `devmode/swc` finds the runtime and the modules in the folder above it.
        checked = [(path, 'devmode/' + name) for path, name in program_files(system_builds[system, 'devmode'])]
        files = [*program_files(system_builds[system, 'release']), *checked, (guide('swag', version, texts), 'README.md'), *library]
        target, name, files, _ = archive_jobs(directory, version, system, 'release', 'swag', files)
        jobs.append((target, name, files, {'swc'}))
    for configuration in ('release', 'devmode'):
        # An application evaluates code of its system while it compiles, so each system builds its own.
        subprocess.run([str(compiler), 'build', '--workspace', str(ROOT / 'bin/apps'), '-bc', configuration], cwd=ROOT,
                       stdout=subprocess.DEVNULL, check=True)
        for app in APPLICATIONS:
            built = ROOT / 'bin/apps/.output' / app / 'executable' / configuration / 'x86_64'
            if app == 'swagvault' and host() == 'windows':
                sys.path.insert(0, str(ROOT / 'tools'))
                from tool import package_vault
                package_vault(ROOT / 'bin', app, ['-bc', configuration])
            files = [entry for entry in program_files(built) if host() == 'windows' or not entry[1].endswith(FOREIGN)]
            files.append((guide(app, version, texts), 'README.md'))
            jobs.append(archive_jobs(directory, version, host(), configuration, app, files))
    with ThreadPoolExecutor(ARCHIVE_WORKERS) as pool:
        list(pool.map(lambda job: write_archive(*job), jobs))
    for target, *_ in jobs:
        print(f'archive {target.name} {target.stat().st_size} bytes', flush=True)


def package(compiler, output, version, number):
    """Write the files of the release `version`, and the pin that names its bases."""
    directory = output / 'package'
    shutil.rmtree(directory, ignore_errors=True)
    directory.mkdir(parents=True)
    tag = 'swc-' + version
    pin = {'tag': tag, 'build': number, 'assets': {}}
    builds = {}
    for system in SYSTEMS:
        for configuration in ('release', 'devmode'):
            place = output / f'stage-{system}-{configuration}'
            shutil.rmtree(place, ignore_errors=True)
            source = build(compiler, False, place, configuration, system)
            builds[system, configuration] = place
            if configuration == 'release':
                target, name, *_ = archive_jobs(directory, version, system, configuration, 'swag', [])
                pin['assets'][system] = {'url': f'https://github.com/swag-lang/swc/releases/download/{tag}/{target.name}',
                                         'program': f'{name}/{source.name}', 'sha256': digest(source)}
    (directory / PIN.name).write_text(json.dumps(pin, indent=4) + '\n', encoding='utf-8', newline='\n')
    guide('page', version, output / 'texts')
    package_programs(compiler, output, version, builds)
    print(f'packaged {tag} in {directory}', flush=True)
    print(f'commit {VERSION.relative_to(ROOT).as_posix()}, add the archives of the other system, publish the release on that '
          f'commit, then commit {PIN.name}', flush=True)


def main(arguments=None):
    parser = argparse.ArgumentParser(prog='tool.py swc', description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('action', nargs='?', choices=('build', 'check', 'package', 'package-apps'), default='build')
    parser.add_argument('--base', help='use this compiler as the base')
    parser.add_argument('--output', type=Path, default=OUTPUT, help='write the compilers in this directory')
    options = parser.parse_args(arguments)
    output = options.output.absolute()
    base, is_cpp = find_base(options.base, output)
    if options.action.startswith('package'):
        if ROOT.is_relative_to(Path.home()):
            raise ValueError(f'the programs hold the path of their sources, and {ROOT} names an account: use a checkout elsewhere')
        changes = subprocess.run(['git', 'status', '--porcelain', '--', '.', f':!{VERSION.relative_to(ROOT).as_posix()}'],
                                 cwd=ROOT, stdout=subprocess.PIPE, text=True, check=True).stdout
        if changes.strip():
            raise ValueError('commit the changes of the checkout first: a release is built from a commit')
    if options.action == 'package':
        version, number = next_version()
    compiler = build_generations(base, is_cpp, output)
    if options.action in ('check', 'package'):
        check(compiler)
    if options.action == 'package':
        package(compiler, output, version, number)
    if options.action == 'package-apps':
        (output / 'package').mkdir(parents=True, exist_ok=True)
        package_programs(compiler, output, version_in(), {})
    return 0


if __name__ == '__main__':
    try:
        raise SystemExit(main())
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        print(f'error: {error}', file=sys.stderr, flush=True)
        raise SystemExit(1)
