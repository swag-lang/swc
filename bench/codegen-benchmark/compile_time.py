#!/usr/bin/env python3
"""Measure how long swc and the reference compilers take to answer.

Three measures: one generated file of 4,000 functions, two small kernels, and the start of a script.
Each cell is the best of three runs, in seconds. run.py calls this after the kernels, and it also runs
alone with `run.py --only compile`. Nothing is written in the checkout, and swc keeps the code that it
made in a temporary home, so the cache of the user is not touched. Each build of swc starts without this
code, but for the line that measures what it saves after a change.
"""
import os
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
RUNS = 3
FUNCTIONS = 4000
SCRIPTS = {
    'hello': '#main\n{\n    Swag.print("Hello, world!\\n")\n}\n',
    'core': '#import("core", location: "swag@std")\nusing Core\n\n#main\n{\n    Console.println("Hello")\n}\n',
}


def run(command, cwd, env):
    """Run `command` and return its duration. A failure stops the measure: its time would mean nothing."""
    start = time.perf_counter()
    result = subprocess.run(command, cwd=cwd, env=env, capture_output=True, text=True)
    elapsed = time.perf_counter() - start
    if result.returncode:
        raise SystemExit(f'{" ".join(command)}\n{result.stdout}{result.stderr}')
    return elapsed


def best(command, cwd, env, before=lambda: None):
    times = []
    for _ in range(RUNS):
        before()
        times.append(run(command, cwd, env))
    return min(times)


def swag_module(swc, work, name, source, env):
    """Make the module `name` of the workspace, with `source` as its only file."""
    run([swc, 'new', 'module', name, '--workspace', 'ws'], work, env)
    shutil.copy(source, work / 'ws/modules' / name / 'src/main.swg')
    return [swc, 'build', '-w', 'ws', '-m', name, '-bc']


def clear_builds(swc, work, env):
    """Remove what swc built, and the code of the functions that it keeps for the next build."""
    shutil.rmtree(work / 'ws/.output', ignore_errors=True)
    run([swc, 'clean', '--cache'], work, env)


def change_one_function(source):
    """Give one more turn to the loop of the first function."""
    text = source.read_text()
    source.write_text(text.replace('    for _ in 4\n', '    for _ in 5\n', 1))


def row(label, seconds):
    print(f'{label}\t{seconds:.3f}', flush=True)


def large_file(swc, work, env):
    subprocess.run([sys.executable, str(HERE / 'gen_compile_test.py'), str(FUNCTIONS), str(work)], check=True)
    clear = lambda: clear_builds(swc, work, env)
    build = swag_module(swc, work, 'gen', work / 'gen.swg', env)

    print(f'\none file of {FUNCTIONS} functions\tseconds')
    for label, command in (('swc devmode', build + ['devmode']), ('swc release', build + ['release']),
                           ('swc release -j 1', build + ['release', '-j', '1'])):
        row(label, best(command, work, env, clear))

    # Each run changes another function.
    clear()
    run(build + ['release'], work, env)
    source = work / 'ws/modules/gen/src/main.swg'
    row('swc release, one function changed', best(build + ['release'], work, env, lambda: change_one_function(source)))

    for label, command in (('gcc -O0', ['gcc', '-O0', '-o', 'gen.bin', 'gen.c']),
                           ('gcc -O2', ['gcc', '-O2', '-o', 'gen.bin', 'gen.c']),
                           ('clang -O2', ['clang', '-O2', '-o', 'gen.bin', 'gen.c']),
                           ('rustc -C opt-level=0', ['rustc', '-C', 'opt-level=0', '-o', 'gen.bin', 'gen.rs']),
                           ('rustc -O', ['rustc', '-O', '-o', 'gen.bin', 'gen.rs'])):
        if shutil.which(command[0]):
            row(label, best(command, work, os.environ))

    if shutil.which('go'):
        # go refuses a directory with C files, and keeps what it built, the executable included: each run starts
        # without it, from a cache that only holds the standard library.
        directory = work / 'go'
        directory.mkdir()
        shutil.copy(work / 'gen.go', directory)
        cache = directory / 'cache'
        go_env = dict(os.environ, GOCACHE=str(cache))

        def fresh():
            shutil.rmtree(cache, ignore_errors=True)
            (directory / 'gen.bin').unlink(missing_ok=True)
            run(['go', 'build', 'std'], directory, go_env)

        row('go build', best(['go', 'build', '-o', 'gen.bin', 'gen.go'], directory, go_env, fresh))


def small_programs(swc, work, env):
    print('\nsmall program\tseconds')
    kernels = HERE / 'kernels'
    for name in ('nbody', 'mandel'):
        build = swag_module(swc, work, name, kernels / 'swag' / f'{name}.swg', env)
        clear = lambda: clear_builds(swc, work, env)
        row(f'{name} swc release', best(build + ['release'], work, env, clear))
        for label, command in (('gcc -O2', ['gcc', '-O2', '-o', 'gen.bin', str(kernels / 'c' / f'{name}.c'), '-lm']),
                               ('clang -O2', ['clang', '-O2', '-o', 'gen.bin', str(kernels / 'c' / f'{name}.c'), '-lm']),
                               ('rustc -O3', ['rustc', '-C', 'opt-level=3', '-o', 'gen.bin',
                                              str(kernels / 'rust' / f'{name}.rs')])):
            if shutil.which(command[0]):
                row(f'{name} {label}', best(command, work, os.environ))


def scripts(swc, work, env):
    print('\nscript\tseconds')
    for name, text in SCRIPTS.items():
        (work / f'{name}.swgs').write_text(text)
        command = [swc, f'{name}.swgs']
        row(f'{name}, first run', best(command, work, env, lambda: run([swc, 'clean', '--cache'], work, env)))
        row(f'{name}, next runs', best(command, work, env))


def measure_all(swc, env):
    with tempfile.TemporaryDirectory(prefix='compile-bench-') as temp:
        work = Path(temp)
        home = work / 'home'
        home.mkdir()
        # Only swc gets this home: rustc and go find their installation from the real one.
        swag_env = dict(env, HOME=str(home))
        large_file(swc, work, swag_env)
        small_programs(swc, work, swag_env)
        scripts(swc, work, swag_env)
