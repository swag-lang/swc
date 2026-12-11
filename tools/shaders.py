#!/usr/bin/env python3
"""Precompile GLSL shaders to SPIR-V for a shipped Swag program, with glslangValidator.

Each source is compiled for Vulkan 1.3 and written as `<key>.spv` in the output directory, where
`<key>` is the precompiled key that `Shader.Source.key("")` computes at run time. A program then
loads the shader through `Shader.Cache` without a compiler. The stage comes from the extension.

    python3 tools/shaders.py compile --output DIR [--dialect implicit] [--define NAME[=VALUE] ...] [--entry main] SOURCE...
    python3 tools/shaders.py key [--dialect implicit] [--define NAME[=VALUE] ...] [--entry main] SOURCE

`--dialect implicit` compiles `Shader.Dialect.Implicit` sources, whose blocks, samplers and
varyings may omit bindings and locations. Prism writes such sources when it runs with
`SWAG_PRISM_SHADER_SOURCES=DIR`, one `<key>.<stage>` file per shader it compiles; compiling that
directory gives the precompiled set Prism loads from `SWAG_PRISM_SHADERS`, or from a
`prism-shaders` directory beside the executable.

`--define` selects one variant; run the command once per variant. glslangValidator comes from
the Vulkan SDK or the `glslang-tools` package; `--glslang` names another executable.
"""

import argparse
import hashlib
import os
import subprocess
import sys
import tempfile
from pathlib import Path

KEY_FORMAT = 'swag.shader.key.1'
TARGET = 'vulkan1.3'

# Extension, stage name used in keys, and the glslangValidator stage name.
STAGES = {
    '.vert': ('vertex', 'vert'),
    '.tesc': ('tesscontrol', 'tesc'),
    '.tese': ('tessevaluation', 'tese'),
    '.geom': ('geometry', 'geom'),
    '.frag': ('fragment', 'frag'),
    '.comp': ('compute', 'comp'),
    '.task': ('task', 'task'),
    '.mesh': ('mesh', 'mesh'),
}


def parse_defines(values):
    defines = []
    for value in values:
        name, _, body = value.partition('=')
        if not name:
            sys.exit(f'shaders: empty definition name in {value!r}')
        defines.append((name, body))
    return defines


def stage_of(path):
    stage = STAGES.get(path.suffix)
    if stage is None:
        sys.exit(f'shaders: {path} has no stage extension ({", ".join(STAGES)})')
    return stage


def shader_key(text, stage, entry, defines, compiler='', dialect='vulkan'):
    """Mirror of Shader.Source.key: keep both in step, and change KEY_FORMAT with any change."""
    lines = [KEY_FORMAT, f'stage={stage}', f'entry={entry}', f'target={TARGET}']
    if dialect != 'vulkan':
        lines.append(f'dialect={dialect}')
    for name, value in sorted(defines, key=lambda item: item[0].encode('latin-1')):
        lines.append(f'define={name}={value}')
    source = hashlib.sha256(text.replace(b'\r\n', b'\n')).hexdigest()
    lines += [f'source={source}', f'compiler={compiler}']
    return hashlib.sha256(('\n'.join(lines) + '\n').encode()).hexdigest()


def compile_source(glslang, path, output, entry, defines, dialect):
    stage, glslang_stage = stage_of(path)
    key = shader_key(path.read_bytes(), stage, entry, defines, dialect=dialect)
    target = output / f'{key}.spv'
    with tempfile.TemporaryDirectory() as scratch:
        # Compile from a copy with Unix line endings, the text the key describes.
        source = Path(scratch) / path.name
        source.write_bytes(path.read_bytes().replace(b'\r\n', b'\n'))
        temporary = Path(scratch) / 'out.spv'
        command = [glslang, '-V', '--target-env', TARGET, '-S', glslang_stage, '-e', entry,
                   '--source-entrypoint', entry, *[f'-D{n}={v}' if v else f'-D{n}' for n, v in defines],
                   # Implicit sources keep their names, which a remap matches stages by.
                   *(['--auto-map-bindings', '--auto-map-locations'] if dialect == 'implicit' else []),
                   '-o', str(temporary), str(source)]
        result = subprocess.run(command, capture_output=True, text=True)
        if result.returncode != 0:
            sys.exit(f'shaders: {path} does not compile:\n{result.stdout}{result.stderr}')
        os.replace(temporary, target)
    return key


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument('command', choices=('compile', 'key'))
    parser.add_argument('sources', nargs='+', type=Path)
    parser.add_argument('--output', type=Path, help='directory of the precompiled set')
    parser.add_argument('--define', action='append', default=[], help='NAME or NAME=VALUE')
    parser.add_argument('--entry', default='main', help='entry point name')
    parser.add_argument('--dialect', choices=('vulkan', 'implicit'), default='vulkan')
    parser.add_argument('--glslang', default='glslangValidator')
    args = parser.parse_args()

    defines = parse_defines(args.define)
    if args.command == 'key':
        for path in args.sources:
            print(shader_key(path.read_bytes(), stage_of(path)[0], args.entry, defines, dialect=args.dialect))
        return
    if args.output is None:
        parser.error('compile needs --output')
    args.output.mkdir(parents=True, exist_ok=True)
    for path in args.sources:
        key = compile_source(args.glslang, path, args.output, args.entry, defines, args.dialect)
        print(f'{path} -> {args.output / (key + ".spv")}')


if __name__ == '__main__':
    main()
