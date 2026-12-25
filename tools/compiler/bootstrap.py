"""Build swc, the compiler written in Swag, from its frozen predecessor.

Usage: tool.py swc [build|check|package|package-apps|published] [--base FILE] [--output DIR]

build    The base compiler builds the current sources, then each result builds them again until two
         results in a row are identical. That one becomes `release/swc`, and builds `devmode/swc`.
check    Build, then run the tests of the compiler module with the result.
package  Build, check, then write the files of a release: the compiler for both systems, the applications
         for this one, in release and in devmode, and the file that pins the next base.
package-apps  Build, then write the applications for this system, with the version of the sources. Run it
         on the other system, on the commit of the release.
published  Once the release is public, pin it as the base and give the sources the next build number.

The base is the file of --base or SWC_BASE, else the release that `swc-base.json` pins. When this file has a `step`, the
release builds the sources of that commit, and the result is the base. With a list, each result builds the next commit.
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
import tempfile
import urllib.request
import zipfile


ROOT = Path(__file__).resolve().parents[2]
SOURCES = ROOT / 'tools/compiler/swc'
PIN = ROOT / 'tools/compiler/swc-base.json'
VERSION = ROOT / 'std/modules/compiler/src/version.swg'
BUILD_NUMBER = re.compile(r'(?<=const CompilerBuildNum = )\d+')
# What makes the compiler: a change there that has no commit is said in its version.
COMPILER_SOURCES = ('tools/compiler/swc', 'runtime', 'std/modules/core', 'std/modules/compiler')
# What `core` imports, beside them.
STEP_SOURCES = ('std/modules/linux', 'std/modules/win32')
# swc finds the runtime and `std` from the directories above its own.
OUTPUT = SOURCES / '.output'
LIBRARY_FOLDERS = ('runtime', 'std', 'examples', 'reference')
SYSTEMS = ('windows', 'linux')
APPLICATIONS = ('swagcapture', 'swagscope', 'swagvault')
ARCHIVE_WORKERS = 6
# The list, inside each archive, of the files that the archive installs. A program that updates itself
# removes the files that the list of the installed version names and the list of the new one does not.
FILE_LIST = 'files.txt'
# What a user reads first, in each archive and on the page of the release.
TEXTS = ROOT / 'tools/compiler/release'
# Files of a Windows build that the same directory can hold on Linux.
FOREIGN = ('.exe', '.dll', '.sys', '.msi', '.pdb')
# The base gives the code of its own generation to the first result, so the second one can differ
# from it. The third one is built by the code of the current sources alone.
GENERATIONS = 3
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
    """Return the base compiler."""
    requested = requested or os.environ.get('SWC_BASE')
    if requested:
        base = Path(requested).absolute()
        if not base.is_file():
            raise ValueError(f'base compiler not found: {base}')
        return base
    if not pin.is_file():
        raise ValueError(f'no base compiler: {pin.name} does not exist')
    base = pinned_base(pin, output)
    steps = json.loads(pin.read_text(encoding='utf-8')).get('step') or []
    for commit in [steps] if isinstance(steps, str) else steps:
        base = build_step(base, commit, output)
    return base


def build_step(base, commit, output):
    """Return the compiler that `base` makes from the sources of `commit`, which it can read."""
    target = program(output / f'step-{digest(base)[:8]}-{commit[:10]}')
    if target.is_file():
        return target
    print(f'step {commit}', flush=True)
    if subprocess.run(['git', 'cat-file', '-e', commit + '^{commit}'], cwd=ROOT, stderr=subprocess.DEVNULL, check=False).returncode:
        subprocess.run(['git', 'fetch', '--quiet', '--depth=1', 'origin', commit], cwd=ROOT, check=True)
    with tempfile.TemporaryDirectory(prefix='swc-step-') as directory:
        tree = Path(directory) / 'tree'
        archive = Path(directory) / 'sources.zip'
        subprocess.run(['git', 'archive', '--format=zip', '-o', str(archive), commit, *COMPILER_SOURCES, *STEP_SOURCES],
                       cwd=ROOT, check=True)
        with zipfile.ZipFile(archive) as files:
            files.extractall(tree)
        # The compiler takes the runtime and `std` from the directories above its own, so it goes with the old ones.
        compiler = program(tree / 'base')
        compiler.parent.mkdir()
        shutil.copy2(base, compiler)
        environment = {key: value for key, value in os.environ.items() if key.upper() != 'SWAG_PATH'}
        command = [str(compiler), 'build', '--module', str(tree / 'tools/compiler/swc'), '-bc', 'release', '--out-dir', str(tree / 'built')]
        result = subprocess.run(command, cwd=tree, env=environment, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True,
                                errors='replace', check=False)
        built = program(tree / 'built')
        if result.returncode or not built.is_file():
            print(result.stdout, end='')
            raise ValueError(f'{base} did not build the sources of {commit}')
        install(built, target)
    return target


def git(*arguments):
    return subprocess.run(['git', *arguments], cwd=ROOT, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                          text=True, check=True).stdout.strip()


def stamp(is_release=False):
    """Return what follows the version of the compiler, such as `-dev (652d12a275, 2026-12-24)`.

    It holds the date of the commit and not the one of the build, so that two builds of the same
    sources stay identical.
    """
    state = [] if is_release else ['-dev']
    try:
        commit = git('log', '-1', '--abbrev=10', '--format=%h, %cs')
        changed = git('status', '--porcelain', '--', *COMPILER_SOURCES)
    except (OSError, subprocess.CalledProcessError):
        return ''.join(state)  # The sources come from an archive.
    return ' '.join([*state, f'({commit}{", modified" if changed else ""})'])


def build_command(compiler, directory, configuration, system=None, origin='-dev'):
    command = [str(compiler), 'build', '--module', str(SOURCES), '-bc', configuration, '--out-dir', str(directory),
               '--tag', f'Swag.CompilerStamp:string={origin}']
    return command + (['--os', system] if system else [])


def build(compiler, directory, configuration='release', system=None, origin='-dev'):
    """Build the current sources with `compiler`, and return the program."""
    directory.mkdir(parents=True, exist_ok=True)
    name = 'swc' + ('.exe' if (system or host()) == 'windows' else '')
    target = directory / name
    target.unlink(missing_ok=True)
    result = subprocess.run(build_command(compiler, directory, configuration, system, origin), cwd=ROOT,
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


def build_generations(base, output, origin='-dev'):
    """Build until two results in a row are identical, and install the last one."""
    print(f'base {base} {digest(base)[:16]}', flush=True)
    previous = None
    compiler = base
    for number in range(1, GENERATIONS + 1):
        compiler = build(compiler, output / f'stage{number}', origin=origin)
        current = digest(compiler)
        print(f'stage {number} {current[:16]} {compiler.stat().st_size} bytes', flush=True)
        if current == previous:
            break
        previous = current
    else:
        raise ValueError(f'{GENERATIONS} generations gave no two identical compilers in a row')
    release = program(output / 'release')
    install(compiler, release)
    install(build(release, output / 'stage-devmode', 'devmode', origin=origin), program(output / 'devmode'))
    print(f'ready {release}', flush=True)
    return release


def check_started_by_name(compiler):
    """Start `compiler` as a shell does when `PATH` found it, with its bare name as argument zero.

    It runs away from the checkout and without SWAG_PATH, so only its own file leads to the standard library.
    """
    environment = {key: value for key, value in os.environ.items() if key.upper() != 'SWAG_PATH'}
    with tempfile.TemporaryDirectory(prefix='swc-by-name-') as directory:
        result = subprocess.run([compiler.name, 'info'], executable=str(compiler), cwd=directory, env=environment,
                                capture_output=True, text=True, check=False)
    if result.returncode or 'Standard library: (not found)' in result.stdout:
        raise ValueError('swc started by its name does not find the standard library')


def check(compiler):
    """Run the tests of the compiler module with `compiler`."""
    check_started_by_name(compiler)
    command = [str(compiler), 'test', '--workspace', str(ROOT / 'std'), '--workspace-module', 'compiler',
               '-bc', 'release', '--num-cores', '0']
    if subprocess.run(command, cwd=ROOT, check=False).returncode:
        raise ValueError('the tests of the compiler module do not pass')


def mark_published(packaged, source=VERSION, pin=PIN):
    """Pin the release that `packaged` describes, give the sources the number that follows, and return their version.

    A compiler built from then on cannot be taken for the published one.
    """
    if not packaged.is_file():
        raise ValueError(f'no release to pin: {packaged} does not exist')
    number = json.loads(packaged.read_text(encoding='utf-8'))['build']
    if number < json.loads(pin.read_text(encoding='utf-8'))['build']:
        raise ValueError(f'{packaged} is older than the release that {pin.name} pins')
    shutil.copyfile(packaged, pin)
    text = source.read_bytes().decode('utf-8')
    source.write_bytes(BUILD_NUMBER.sub(str(number + 1), text).encode('utf-8'))
    return version_in(source)


def version_in(source=VERSION):
    """Return the version that the sources give to the compiler, such as `0.1.1198`."""
    text = source.read_text(encoding='utf-8')
    return '.'.join(re.search(rf'const Compiler{name}\s*= (\d+)', text).group(1) for name in ('Version', 'Revision', 'BuildNum'))


def library_files():
    """Return what a user of the compiler needs beside it: the runtime, the standard library without its tests, the
    examples and the reference."""
    listed = subprocess.run(['git', 'ls-files', '-z', *LIBRARY_FOLDERS, ':(exclude)std/modules/*/tests/*'], cwd=ROOT,
                            stdout=subprocess.PIPE, check=True).stdout.decode('utf-8').split('\0')
    return [(ROOT / name, name) for name in listed if name]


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
    """Write `files` under the folder `name`, as a zip for Windows and as a tar for Linux.

    The folder also holds `FILE_LIST`: one path per line, relative to the folder and with `/`, itself included.
    """
    files = [*files, (ROOT / 'LICENCE', 'LICENCE'), (ROOT / 'THIRDPARTY.md', 'THIRDPARTY.md')]
    chosen = {place: source for source, place in reversed(files)}
    with tempfile.TemporaryDirectory() as scratch:
        listing = Path(scratch) / FILE_LIST
        listing.write_text(''.join(f'{place}\n' for place in sorted({*chosen, FILE_LIST})), encoding='utf-8',
                           newline='\n')
        chosen[FILE_LIST] = listing
        write_entries(target, name, chosen, programs)


def write_entries(target, name, chosen, programs):
    """Write each source of `chosen` at its place under the folder `name` of the archive `target`."""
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
    """Return the archive to write for `app`.

    Installed programs look for their update by this name: `<app>-<version>-<system>-x86_64[-devmode]`, with `.zip`
    for Windows and `.tar.gz` for Linux. Changing it strands the versions already published.
    """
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
        subprocess.run([str(compiler), 'build', '--workspace', str(ROOT / 'apps'), '-bc', configuration], cwd=ROOT,
                       stdout=subprocess.DEVNULL, check=True)
        for app in APPLICATIONS:
            built = ROOT / 'apps/.output' / app / 'executable' / configuration / 'x86_64'
            if app == 'swagvault' and host() == 'windows':
                sys.path.insert(0, str(ROOT / 'tools'))
                from tool import package_vault
                package_vault(ROOT, app, ['-bc', configuration])
            files = [entry for entry in program_files(built) if host() == 'windows' or not entry[1].endswith(FOREIGN)]
            files.append((guide(app, version, texts), 'README.md'))
            jobs.append(archive_jobs(directory, version, host(), configuration, app, files))
    with ThreadPoolExecutor(ARCHIVE_WORKERS) as pool:
        list(pool.map(lambda job: write_archive(*job), jobs))
    for target, *_ in jobs:
        print(f'archive {target.name} {target.stat().st_size} bytes', flush=True)


def package(compiler, output, version, origin):
    """Write the files of the release `version`, and the pin that names its bases."""
    directory = output / 'package'
    shutil.rmtree(directory, ignore_errors=True)
    directory.mkdir(parents=True)
    tag = 'swc-' + version
    pin = {'tag': tag, 'build': int(version.rsplit('.', 1)[1]), 'assets': {}}
    builds = {}
    for system in SYSTEMS:
        for configuration in ('release', 'devmode'):
            place = output / f'stage-{system}-{configuration}'
            shutil.rmtree(place, ignore_errors=True)
            source = build(compiler, place, configuration, system, origin)
            builds[system, configuration] = place
            if configuration == 'release':
                target, name, *_ = archive_jobs(directory, version, system, configuration, 'swag', [])
                pin['assets'][system] = {'url': f'https://github.com/swag-lang/swc/releases/download/{tag}/{target.name}',
                                         'program': f'{name}/{source.name}', 'sha256': digest(source)}
    (directory / PIN.name).write_text(json.dumps(pin, indent=4) + '\n', encoding='utf-8', newline='\n')
    guide('page', version, output / 'texts')
    package_programs(compiler, output, version, builds)
    print(f'packaged {tag} in {directory}', flush=True)
    print(f'add the archives of the other system, publish the release on the commit {git("rev-parse", "HEAD")}, then run '
          '`tool.py swc published`', flush=True)


def main(arguments=None):
    parser = argparse.ArgumentParser(prog='tool.py swc', description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('action', nargs='?', choices=('build', 'check', 'package', 'package-apps', 'published'), default='build')
    parser.add_argument('--base', help='use this compiler as the base')
    parser.add_argument('--output', type=Path, default=OUTPUT, help='write the compilers in this directory')
    options = parser.parse_args(arguments)
    output = options.output.absolute()
    if options.action == 'published':
        print(f'the sources are now {mark_published(output / "package" / PIN.name)}: commit {PIN.relative_to(ROOT).as_posix()} '
              f'and {VERSION.relative_to(ROOT).as_posix()}', flush=True)
        return 0
    base = find_base(options.base, output)
    if options.action.startswith('package'):
        if ROOT.is_relative_to(Path.home()):
            raise ValueError(f'the programs hold the path of their sources, and {ROOT} names an account: use a checkout elsewhere')
        if git('status', '--porcelain'):
            raise ValueError('commit the changes of the checkout first: a release is built from a commit')
    is_release = options.action == 'package'
    version = version_in()
    if is_release and int(version.rsplit('.', 1)[1]) <= json.loads(PIN.read_text(encoding='utf-8'))['build']:
        raise ValueError(f'{version} is already published: run `tool.py swc published` and commit the new number')
    origin = stamp(is_release)
    compiler = build_generations(base, output, origin)
    if options.action in ('check', 'package'):
        check(compiler)
    if options.action == 'package':
        package(compiler, output, version, origin)
    if options.action == 'package-apps':
        (output / 'package').mkdir(parents=True, exist_ok=True)
        package_programs(compiler, output, version, {})
    return 0


if __name__ == '__main__':
    try:
        raise SystemExit(main())
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        print(f'error: {error}', file=sys.stderr, flush=True)
        raise SystemExit(1)
