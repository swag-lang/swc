"""Prepare the bundled static Shaderc archive for Scope builds."""

import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import zipfile


def windows_linker():
    linker = shutil.which('link.exe')
    if linker:
        return Path(linker).resolve()
    program_files = os.environ.get('ProgramFiles(x86)')
    if program_files:
        vswhere = Path(program_files) / 'Microsoft Visual Studio/Installer/vswhere.exe'
        if vswhere.is_file():
            matches = subprocess.check_output(
                [str(vswhere), '-latest', '-products', '*', '-requires',
                 'Microsoft.VisualStudio.Component.VC.Tools.x86.x64', '-find',
                 r'VC\Tools\MSVC\**\bin\Hostx64\x64\link.exe', '-utf8'],
                encoding='utf-8-sig').splitlines()
            if matches:
                return Path(matches[0]).resolve()
    raise ValueError('Scope needs the Visual C++ x64 linker')


def digest(path):
    result = hashlib.sha256()
    with path.open('rb') as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b''):
            result.update(chunk)
    return result.hexdigest()


def linux_runtime_options():
    cxx = shutil.which('g++-14') or shutil.which('c++')
    if not cxx:
        raise ValueError('Scope needs the GCC static C++ runtime archives')

    options = []
    for tag, name in (('Scope.ShadercCxxRuntime', 'libstdc++.a'),
                      ('Scope.ShadercGccRuntime', 'libgcc.a'),
                      ('Scope.ShadercUnwindRuntime', 'libgcc_eh.a')):
        filename = subprocess.check_output([cxx, '-print-file-name=' + name], text=True).strip()
        archive = Path(filename)
        if not archive.is_absolute() or not archive.is_file():
            raise ValueError(f'Scope needs the GCC static runtime archive {name}')
        options += ['--tag', f'{tag}: string = {archive.resolve().as_posix()}']
    return options


def link_options(bin_root, windows):
    platform = 'windows-x64' if windows else 'linux-x64'
    vendor = bin_root / 'apps/modules/swagscope/datas/shaderc'
    manifest = json.loads((vendor / 'archives.json').read_text(encoding='utf-8'))
    entry = manifest[platform]
    archive = vendor / (platform + '.zip')
    # The path is part of the compiler's cache key, so replacing an archive relinks Scope.
    directory = bin_root / 'apps/.output/shaderc' / platform / entry['sha256']
    library = directory / entry['file']
    if not library.is_file() or digest(library) != entry['sha256']:
        directory.mkdir(parents=True, exist_ok=True)
        with tempfile.NamedTemporaryFile(dir=directory, delete=False) as temporary:
            temporary_path = Path(temporary.name)
            try:
                with zipfile.ZipFile(archive) as bundle, bundle.open(entry['file']) as source:
                    shutil.copyfileobj(source, temporary)
            except BaseException:
                temporary.close()
                temporary_path.unlink(missing_ok=True)
                raise
        try:
            if digest(temporary_path) != entry['sha256']:
                raise ValueError(f'Invalid bundled Shaderc archive for {platform}')
            temporary_path.replace(library)
        finally:
            temporary_path.unlink(missing_ok=True)

    options = ['--tag', f'Scope.ShadercAdapter: string = {library.resolve().as_posix()}']
    if windows:
        options += ['--tag', f'Swag.NativeLinker: string = {windows_linker().as_posix()}']
    else:
        options += linux_runtime_options()
    return options
