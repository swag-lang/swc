"""Build the Release Scope executable with a statically linked Shaderc compiler."""

import argparse
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile


ROOT = Path(__file__).resolve().parents[3]


def tool(name, explicit):
    path = shutil.which(explicit or name)
    if path is None:
        raise ValueError(f'Cannot find {explicit or name} on PATH')
    return Path(path).resolve()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--shaderc-include', required=True, type=Path)
    parser.add_argument('--shaderc-library', required=True, type=Path)
    parser.add_argument('--swc', type=Path)
    parser.add_argument('--cxx')
    parser.add_argument('--linker')
    args = parser.parse_args()
    windows = os.name == 'nt'
    swc = args.swc or os.environ.get('SWC_COMPILER') or ROOT / 'bin' / ('swc.exe' if windows else 'swc')

    try:
        include = args.shaderc_include.resolve(strict=True)
        library = args.shaderc_library.resolve(strict=True)
        if library.suffix != ('.lib' if windows else '.a') or not (include / 'shaderc/shaderc.h').is_file():
            raise ValueError('Provide Shaderc headers and a static Shaderc archive')
        cxx = tool('cl.exe' if windows else 'c++', args.cxx)
        linker = tool('link.exe' if windows else 'c++', args.linker or (None if windows else str(cxx)))
        source = Path(__file__).with_name('shaderc-adapter.cpp')

        with tempfile.TemporaryDirectory(prefix='scope-link-') as scratch:
            directory = Path(scratch)
            adapter = directory / ('scope-shaderc.obj' if windows else 'scope-shaderc.o')
            if windows:
                command = [cxx, '/nologo', '/std:c++17', '/O2', '/MT', '/EHsc', '/c', f'/I{include}', f'/Fo{adapter}', source]
                options = [f'"{library.as_posix()}"']
            else:
                command = [cxx, '-std=c++17', '-O2', '-fPIC', '-c', '-I', include, '-o', adapter, source]
                options = [f'"{library.as_posix()}"', '-static-libstdc++', '-static-libgcc']
            subprocess.run(command, cwd=directory, check=True)

            response = directory / 'scope-link.rsp'
            response.write_text('\n'.join(options) + '\n', encoding='utf-8')
            subprocess.run([
                sys.executable, ROOT / 'tools/tool.py', 'apps', 'build', 'swagscope',
                '-bc', 'release', '--rebuild-module',
                '--tag', f'Swag.NativeLinker: string = {linker.as_posix()}',
                '--tag', f'Swag.NativeLinkResponse: string = {response.as_posix()}',
                '--tag', f'Scope.ShadercAdapter: string = {adapter.as_posix()}',
            ], cwd=ROOT, env=dict(os.environ, SWC_COMPILER=str(Path(swc).resolve())), check=True)
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        print(f'scope-standalone: {error}', file=sys.stderr)
        return 1
    return 0


if __name__ == '__main__':
    sys.exit(main())
