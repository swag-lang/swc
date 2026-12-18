"""Exercise the host linker with a static archive of C and C++ objects."""

import argparse
import os
from pathlib import Path
import shutil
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
    parser.add_argument('--swc', required=True, type=Path)
    parser.add_argument('--linker')
    args = parser.parse_args()
    windows = os.name == 'nt'
    linker = shutil.which(args.linker or ('link.exe' if windows else 'c++'))
    if not linker:
        parser.error('the native linker was not found')

    with tempfile.TemporaryDirectory(prefix='swc-native-link-') as scratch:
        directory = Path(scratch)
        archive = directory / ('interop.lib' if windows else 'libinterop.a')
        (directory / 'interop.c').write_text(C_SOURCE, encoding='ascii')
        (directory / 'interop.cpp').write_text(CPP_SOURCE, encoding='ascii')
        source = SWAG_SOURCE.replace('@ARCHIVE@', archive.as_posix())
        if not windows:
            source = '#foreignlib("libm.so.6")\n\n' + source
        (directory / 'interop.swg').write_text(source, encoding='utf-8')
        if windows:
            commands = [['cl', '/nologo', '/MT', '/c', '/Focpart.obj', 'interop.c'],
                        ['cl', '/nologo', '/MT', '/EHsc', '/c', '/Focpppart.obj', 'interop.cpp'],
                        ['lib', '/nologo', '/OUT:interop.lib', 'cpart.obj', 'cpppart.obj']]
        else:
            commands = [['cc', '-c', '-o', 'cpart.o', 'interop.c'],
                        ['c++', '-c', '-o', 'cpppart.o', 'interop.cpp'],
                        ['ar', 'rcs', 'libinterop.a', 'cpart.o', 'cpppart.o']]
        for command in commands:
            subprocess.run(command, cwd=directory, check=True)
        subprocess.run([
            args.swc.resolve(), 'run', '-f', 'interop.swg', '-bc', 'release',
            '--out-dir', str(directory / 'out'), '--work-dir', str(directory / 'work'),
            '--tag', f'Swag.NativeLinker: string = {Path(linker).resolve().as_posix()}',
        ], cwd=directory, check=True)
        marker = directory / 'out' / 'native-shutdown.txt'
        if not marker.is_file() or marker.read_text(encoding='ascii') != 'destructor ran\n':
            raise RuntimeError('the C++ static destructor did not run')


if __name__ == '__main__':
    main()
