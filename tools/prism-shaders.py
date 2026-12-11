#!/usr/bin/env python3
"""Compile every Prism shader for Vulkan, and each of its variants, to SPIR-V 1.6 to check them.

The shaders that only the explicit backends of std/prism run are written in GLSL 4.60 (4.50
without ray queries) against `src/renderer/shaders/bindless.glsl`. A source is a stage file
(`.vert`, `.frag`, `.comp`, ...) whose first line is `#version 460` or `#version 450`; it names its includes with `#include "name"` under
`GL_GOOGLE_include_directive`, found beside it or in the shader directories of the module. Each
line `// variant: NAME[=VALUE] ...` of a source names one set of definitions to compile it with;
a source without such a line compiles once, without definitions, and `// variant:` alone names
that empty set beside the others.

    python3 tools/prism-shaders.py                      every source of the module
    python3 tools/prism-shaders.py FILE...              the given sources, wherever they are
    python3 tools/prism-shaders.py --define NAME=VALUE  one more definition for every variant
    python3 tools/prism-shaders.py --output DIR         keep the SPIR-V, one file per variant

Each variant is compiled with `glslangValidator -V --target-env vulkan1.3`, then validated with
`spirv-val --target-env vulkan1.3` when it is installed. One line is printed per variant; the
exit status is non-zero when any fails.
"""

import argparse
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
PRISM = ROOT / 'bin' / 'std' / 'modules' / 'prism'
INCLUDE_DIRECTORIES = [PRISM / 'src' / 'renderer' / 'shaders', PRISM / 'src' / 'lighting' / 'shaders']
TARGET = 'vulkan1.3'
STAGES = {'.vert': 'vert', '.tesc': 'tesc', '.tese': 'tese', '.geom': 'geom', '.frag': 'frag', '.comp': 'comp',
          '.task': 'task', '.mesh': 'mesh', '.rgen': 'rgen', '.rchit': 'rchit', '.rahit': 'rahit', '.rmiss': 'rmiss'}
VARIANT = re.compile(r'^\s*//\s*variant:(.*)$')


def is_source(path):
    """Report whether `path` is a GLSL stage of the explicit backends."""
    if path.suffix not in STAGES:
        return False
    with path.open('rb') as file:
        return file.readline().strip() in (b'#version 450', b'#version 460')


def variants(path):
    """Return the definition sets the source names, one list of (name, value) per variant."""
    result = []
    for line in path.read_text(encoding='utf-8').splitlines():
        match = VARIANT.match(line)
        if match:
            result.append([tuple(item.partition('=')[::2]) for item in match.group(1).split()])
    return result or [[]]


def label(defines):
    return ' '.join(f'{name}={value}' if value else name for name, value in defines) or '(default)'


def compile_variant(args, path, defines, scratch):
    """Compile and validate one variant; return the log of a failure, or None."""
    output = scratch / 'out.spv'
    command = [args.glslang, '-V', '--target-env', TARGET, '-S', STAGES[path.suffix], '-o', str(output)]
    command += [f'-I{directory}' for directory in [*INCLUDE_DIRECTORIES, *args.include]]
    command += [f'-D{name}={value}' if value else f'-D{name}' for name, value in defines]
    command.append(str(path))
    result = subprocess.run(command, capture_output=True, text=True)
    if result.returncode != 0:
        return result.stdout + result.stderr
    if args.spirv_val:
        result = subprocess.run([args.spirv_val, '--target-env', TARGET, str(output)], capture_output=True, text=True)
        if result.returncode != 0:
            return result.stdout + result.stderr
    if args.output:
        suffix = '.'.join(name.lower() for name, _ in defines)
        name = f'{path.name}.{suffix}.spv' if suffix else f'{path.name}.spv'
        shutil.copyfile(output, args.output / name)
    return None


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument('sources', nargs='*', type=Path, help='stage files; default: every Vulkan GLSL source of std/prism')
    parser.add_argument('--define', action='append', default=[], help='NAME or NAME=VALUE added to every variant')
    parser.add_argument('--include', '-I', action='append', default=[], type=Path, help='another include directory')
    parser.add_argument('--output', type=Path, help='directory that keeps the SPIR-V of each variant')
    parser.add_argument('--glslang', default='glslangValidator')
    parser.add_argument('--spirv-val', default=shutil.which('spirv-val'), help='validator; empty to skip')
    args = parser.parse_args()

    if shutil.which(args.glslang) is None:
        sys.exit(f'prism-shaders: {args.glslang} is not installed (glslang-tools, or the Vulkan SDK)')
    sources = args.sources or sorted(path for path in (PRISM / 'src').rglob('*') if path.is_file() and is_source(path))
    if not sources:
        sys.exit('prism-shaders: no Vulkan GLSL source found')
    if args.output:
        args.output.mkdir(parents=True, exist_ok=True)

    extra = [tuple(item.partition('=')[::2]) for item in args.define]
    failures = 0
    count = 0
    with tempfile.TemporaryDirectory() as scratch:
        for path in sources:
            if path.suffix not in STAGES:
                sys.exit(f'prism-shaders: {path} has no stage extension ({", ".join(STAGES)})')
            shown = path.resolve().relative_to(ROOT) if path.resolve().is_relative_to(ROOT) else path
            for defines in variants(path):
                defines = [*defines, *extra]
                log = compile_variant(args, path, defines, Path(scratch))
                count += 1
                if log is None:
                    print(f'ok {shown} [{label(defines)}]')
                else:
                    failures += 1
                    print(f'error {shown} [{label(defines)}]')
                    print(log.rstrip())
    print(f'{count - failures}/{count} variants compiled for {TARGET}')
    sys.exit(1 if failures else 0)


if __name__ == '__main__':
    main()
