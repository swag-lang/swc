"""Build the C++ compiler on Windows with MSBuild.

Usage: tool.py compiler [--configuration release|devmode] [MSBuild options]
"""

import argparse
import os
from pathlib import Path
import shutil
import subprocess
import sys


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


def main(arguments=None):
    parser = argparse.ArgumentParser(prog='tool.py compiler')
    parser.add_argument('--configuration', type=str.lower, choices=('devmode', 'release'), default='devmode')
    args, msbuild_options = parser.parse_known_args(arguments)
    configuration = 'DevMode' if args.configuration == 'devmode' else 'Release'
    return subprocess.call([find_msbuild(), 'swc.sln', '/m', f'/p:Configuration={configuration}',
                            '/p:Platform=x64', *msbuild_options], cwd=Path(__file__).resolve().parents[1])


if __name__ == '__main__':
    try:
        raise SystemExit(main())
    except (OSError, ValueError) as error:
        print(f'error: {error}', file=sys.stderr)
        raise SystemExit(1)
