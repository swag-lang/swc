"""Exercise the linker of swcs with a static archive of C and C++ objects."""

import argparse
import os
from pathlib import Path
import subprocess
import tempfile


C_SOURCE = 'int foreign_c(int value) { return value + 5; }\n'
CPP_SOURCE = '''#include <cstdio>
#include <stdexcept>
#include <string>

static std::string message = "static C++ constructor";

struct ShutdownProbe
{
    ~ShutdownProbe()
    {
        if (auto* marker = std::fopen("native-shutdown.txt", "w"))
        {
            std::fputs("destructor ran\\n", marker);
            std::fclose(marker);
        }
    }
};

static ShutdownProbe shutdownProbe;

extern "C" int foreign_cpp()
{
    try { throw std::runtime_error(message); }
    catch (const std::runtime_error& error) { return static_cast<int>(std::string(error.what()).size()); }
}
'''
SWAG_SOURCE = '''#[Swag.Foreign("interop", link: "@ARCHIVE@", callconv: .C)]
func foreign_c(value: s32)->s32;

#[Swag.Foreign("interop", link: "@ARCHIVE@", callconv: .C)]
func foreign_cpp()->s32;

#main
{
    if foreign_c(4) != 9 or foreign_cpp() != 22
    {
        Swag.panic("unexpected result from the native archive", #curlocation)
    }
}
'''


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    root = Path(__file__).resolve().parents[2]
    default = root / 'tools/compiler/swcs/.output/release' / ('swcs.exe' if os.name == 'nt' else 'swcs')
    parser.add_argument('--compiler', default=default, type=Path)
    args = parser.parse_args()
    windows = os.name == 'nt'
    options = ['--tag', 'Swag.StaticWindowsRuntime'] if windows else []

    with tempfile.TemporaryDirectory(prefix='swc-native-link-') as scratch:
        directory = Path(scratch)
        archive = directory / ('interop.lib' if windows else 'libinterop.a')
        (directory / 'interop.c').write_text(C_SOURCE, encoding='ascii')
        (directory / 'interop.cpp').write_text(CPP_SOURCE, encoding='ascii')
        source = SWAG_SOURCE.replace('@ARCHIVE@', archive.as_posix())
        if not windows:
            source = '#foreignlib("libstdc++.so.6")\n#foreignlib("libgcc_s.so.1")\n\n' + source
        (directory / 'interop.swg').write_text(source, encoding='utf-8')
        if windows:
            commands = [['cl', '/nologo', '/MT', '/c', '/Focpart.obj', 'interop.c'],
                        ['cl', '/nologo', '/MT', '/EHsc', '/c', '/Focpppart.obj', 'interop.cpp'],
                        ['lib', '/nologo', '/OUT:interop.lib', 'cpart.obj', 'cpppart.obj']]
        else:
            commands = [['cc', '-fPIC', '-c', '-o', 'cpart.o', 'interop.c'],
                        ['c++', '-fPIC', '-c', '-o', 'cpppart.o', 'interop.cpp'],
                        ['ar', 'rcs', 'libinterop.a', 'cpart.o', 'cpppart.o']]
        for command in commands:
            subprocess.run(command, cwd=directory, check=True)
        subprocess.run([
            args.compiler.resolve(), 'run', '-f', 'interop.swg', '-bc', 'release',
            '--out-dir', str(directory / 'out'), '--work-dir', str(directory / 'work'),
            *options,
        ], cwd=directory, check=True)
        marker = directory / 'native-shutdown.txt'
        if not marker.is_file() or marker.read_text(encoding='ascii') != 'destructor ran\n':
            raise RuntimeError('the C++ static destructor did not run')


if __name__ == '__main__':
    main()
