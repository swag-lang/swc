"""Windows operations used by the repository command runner."""

import argparse
import os
from pathlib import Path
import shutil
import subprocess


def find_msbuild():
    executable = shutil.which('MSBuild.exe')
    if executable:
        return executable
    program_files = os.environ.get('ProgramFiles(x86)')
    if program_files:
        vswhere = Path(program_files) / 'Microsoft Visual Studio/Installer/vswhere.exe'
        if vswhere.is_file():
            matches = subprocess.check_output(
                [str(vswhere), '-latest', '-products', '*',
                 '-requires', 'Microsoft.VisualStudio.Component.VC.Tools.x86.x64',
                 '-find', r'MSBuild\**\Bin\amd64\MSBuild.exe', '-utf8'],
                encoding='utf-8-sig').splitlines()
            if matches:
                return matches[0]
    raise ValueError('MSBuild with the Visual C++ x64 tools was not found')


def build_compiler(root, arguments):
    parser = argparse.ArgumentParser(prog='tool.py compiler')
    parser.add_argument('--configuration', type=str.lower, choices=('devmode', 'release'), default='devmode')
    args, msbuild_options = parser.parse_known_args(arguments)
    configuration = 'DevMode' if args.configuration == 'devmode' else 'Release'
    return subprocess.call([find_msbuild(), 'swc.sln', '/m', f'/p:Configuration={configuration}',
                            '/p:Platform=x64', *msbuild_options], cwd=root)


def setup(root, arguments):
    parser = argparse.ArgumentParser(prog='tool.py setup')
    parser.parse_args(arguments)
    import winreg

    library = root / 'bin'
    directories = (str(library), str(library / 'published/windows'))
    with winreg.CreateKeyEx(winreg.HKEY_CURRENT_USER, 'Environment', 0,
                           winreg.KEY_QUERY_VALUE | winreg.KEY_SET_VALUE) as registry:
        try:
            path, kind = winreg.QueryValueEx(registry, 'Path')
        except FileNotFoundError:
            path, kind = '', winreg.REG_EXPAND_SZ
        if kind not in (winreg.REG_SZ, winreg.REG_EXPAND_SZ):
            raise ValueError('the user PATH needs a string registry value')
        normalized = {os.path.normcase(os.path.normpath(item)) for item in path.split(';') if item}
        missing = [directory for directory in directories if os.path.normcase(os.path.normpath(directory)) not in normalized]
        if missing:
            existing = path.rstrip(';')
            winreg.SetValueEx(registry, 'Path', 0, kind, ';'.join([existing, *missing] if existing else missing))
    # setx also notifies other Windows processes of the user environment change.
    code = subprocess.call(['setx', 'SWAG_PATH', str(library)], stdout=subprocess.DEVNULL)
    if code == 0:
        print(f'Registered "{directories[0]}" and "{directories[1]}" in the user PATH and set SWAG_PATH.')
        print('Restart the terminal to use the updated environment.')
    return code
