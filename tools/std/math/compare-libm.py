#!/usr/bin/env python3
"""Compare the runtime math functions with MPFR and with the C library of a Linux host.

    python tools/std/math/compare-libm.py accuracy --compiler <swc>     # f64, on many kinds of arguments
    python tools/std/math/compare-libm.py exhaustive --compiler <swc>   # f32, all 2^32 arguments, or as many random pairs: an hour
    python tools/std/math/compare-libm.py speed --compiler <swc>        # throughput and latency, in TSC ticks

Run it after any change to `bin/runtime/math*.swg`. `--functions sin,cos` narrows a run. The accuracy
run fails on a result of the wrong kind or above one unit in the last place; the exhaustive run fails
above 0.501. Needs gcc and the MPFR headers (`libmpfr-dev`).
"""
import argparse
import os
import subprocess
import sys
import tempfile
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

HERE = Path(__file__).resolve().parent
UNARY = 'sin cos tan sinh cosh tanh asin acos atan log log2 log10 exp exp2 asinh acosh atanh expm1 log1p cbrt'.split()
BINARY = ['pow', 'atan2', 'hypot']
FUNCTIONS = UNARY + BINARY
# The arguments of the speed run, then more cases: another range takes another path of the function.
RANGES = {
    'sin': (-3, 3), 'cos': (-3, 3), 'tan': (-3, 3), 'sinh': (-10, 10), 'cosh': (-10, 10), 'tanh': (-5, 5),
    'asin': (-1, 1), 'acos': (-1, 1), 'atan': (-10, 10), 'log': (0.01, 100), 'log2': (0.01, 100),
    'log10': (0.01, 100), 'exp': (-20, 20), 'exp2': (-20, 20),
    'asinh': (-10, 10), 'acosh': (1, 20), 'atanh': (-1, 1),
    'expm1': (-20, 20), 'log1p': (-1, 100), 'cbrt': (-100, 100), 'hypot': (-10, 10), 'pow': (0.01, 100), 'atan2': (-10, 10),
}
CASES = [(name, name, *RANGES[name]) for name in FUNCTIONS]
CASES += [('sin-1e5', 'sin', -1e5, 1e5), ('sin-1e20', 'sin', 1e15, 1e20), ('cos-small', 'cos', -0.7, 0.7)]


def real(value):
    return f'{float(value)!r}_f64'


def declarations():
    lines = ['#foreignlib("compare")', '#foreignlib("m")', '', 'namespace Native', '{']
    lines += ['    #[Swag.CallingConvention(.C)]', '    alias Unary = func(f64)->f64', '']
    lines += ['    #[Swag.CallingConvention(.C)]', '    alias Binary = func(f64, f64)->f64', '']
    lines += ['    #[Swag.Foreign(module: "libcompare.so", link: "compare", callconv: Swag.CallConv.C)]', '    {']
    lines += ['        func compareUnary(id: s32, function: Unary)', '        func compareBinary(id: s32, function: Binary)']
    lines += ['        func compareFunction()->s32', '        func comparePart()->s32', '        func compareTicks()->f64', '    }', '']
    lines += ['    #[Swag.Foreign(module: "libm.so.6", link: "m", callconv: Swag.CallConv.C)]', '    {']
    for name in FUNCTIONS:
        parameters = 'x' if name in UNARY else 'x, y'
        lines += [f'        func {name}({parameters}: f64)->f64', f'        func {name}f({parameters}: f32)->f32']
    return lines + ['    }', '}', '']


def accuracy_source():
    lines = declarations()
    for name in FUNCTIONS:
        parameters = 'x' if name in UNARY else 'x, y'
        lines += ['#[Swag.CallingConvention(.C)]', f'func {name}Entry({parameters}: f64)->f64 => Swag.{name}({parameters})', '']
    lines += ['#main', '{', '    switch Native.compareFunction()', '    {']
    for i, name in enumerate(FUNCTIONS):
        lines.append(f'    case {i}: Native.compare{"Unary" if name in UNARY else "Binary"}({i}, ref {name}Entry)')
    return lines + ['    }', '}']


def exhaustive_source():
    lines = declarations() + ['''
// The error of 'got' in units of the last place of an f32, or a huge number for a result of another kind. The f64
// function of the C library is exact enough to judge it.
func error(got: f32, exact: f64)->f64
{
    let want     = cast(f32, exact)
    let gotBits  = cast #bit (u32, got)
    let wantBits = cast #bit (u32, want)
    let gotNan   = (gotBits & 0x7FFF_FFFF) > 0x7F80_0000
    let wantNan  = (wantBits & 0x7FFF_FFFF) > 0x7F80_0000
    if gotNan or wantNan
    {
        return gotNan and wantNan ? 0 : 1.0e9
    }

    let gotInfinite  = (gotBits & 0x7FFF_FFFF) == 0x7F80_0000
    let wantInfinite = (wantBits & 0x7FFF_FFFF) == 0x7F80_0000
    if gotInfinite or wantInfinite or (gotBits ^ wantBits) >> 31
    {
        return gotBits == wantBits ? 0 : 1.0e9
    }

    let exponent = Swag.max((wantBits >> 23) & 0xFF, 1)
    let unit     = cast #bit (f64, cast(u64, exponent + 1023 - 127 - 23) << 52)
    return Swag.abs(cast(f64, got) - exact) / unit
}
''']
    for name in UNARY:
        lines.append(f'''func {name}Sweep(low, high: u64)
{{
    var worst, worstLib: f64
    var at: u32
    var missed, missedLib: u64
    for i in low until high
    {{
        let x     = cast #bit (f32, cast(u32, i))
        let exact = Native.{name}(cast(f64, x))
        let mine  = error(Swag.{name}(x), exact)
        let lib   = error(Native.{name}f(x), exact)
        if mine > worst
        {{
            worst = mine
            at    = cast(u32, i)
        }}

        worstLib = Swag.max(worstLib, lib)
        missed += mine > 0.5 ? 1 : 0
        missedLib += lib > 0.5 ? 1 : 0
    }}

    Swag.print("{name} ", worst, " ", worstLib, " ", missed, " ", missedLib, " ", cast #bit (f32, at), "\\n")
}}
''')
    for name in BINARY:
        lines.append(f'''func {name}Sweep(low, high: u64)
{{
    var worst, worstLib: f64
    var at, atY: f32
    var missed, missedLib: u64
    for i in low until high
    {{
        // Any bits for both numbers, then a second one that keeps most results finite and far from a limit.
        var random = (i + #wrap 1) * #wrap 0x9E37_79B9_7F4A_7C15
        random = (random ^ (random >> 30)) * #wrap 0xBF58_476D_1CE4_E5B9
        random = (random ^ (random >> 27)) * #wrap 0x94D0_49BB_1331_11EB
        random ^= random >> 31
        let x = cast #bit (f32, cast(u32, random >> 32))
        var y = cast #bit (f32, cast(u32, random & 0xFFFF_FFFF))
        if i & 3
        {{
            let part = cast(f32, cast(s32, random & 0xFF_FFFF) - 0x80_0000) / 0x80_0000
            y = {'part * 150 / Swag.max(Swag.abs(cast(f32, Native.log2(cast(f64, Swag.abs(x))))), 1.0e-7)' if name == 'pow' else 'x * part * (i & 4 ? 1_f32 : 40_f32)'}
            {'y = i & 4 ? cast(f32, cast(s32, Swag.max(Swag.min(y, 1.0e9), -1.0e9))) : y' if name == 'pow' else ''}
        }}

        let exact = Native.{name}(cast(f64, x), cast(f64, y))
        let mine  = error(Swag.{name}(x, y), exact)
        let lib   = error(Native.{name}f(x, y), exact)
        if mine > worst
        {{
            worst = mine
            at    = x
            atY   = y
        }}

        worstLib = Swag.max(worstLib, lib)
        missed += mine > 0.5 ? 1 : 0
        missedLib += lib > 0.5 ? 1 : 0
    }}

    Swag.print("{name} ", worst, " ", worstLib, " ", missed, " ", missedLib, " ", at, ",", atY, "\\n")
}}
''')
    lines += ['#main', '{', '    let low  = cast(u64, Native.comparePart()) << 28', '    let high = low + (1_u64 << 28)']
    lines += ['    switch Native.compareFunction()', '    {']
    lines += [f'    case {i}: {name}Sweep(low, high)' for i, name in enumerate(FUNCTIONS)]
    return lines + ['    }', '}']


def speed_source(names):
    lines = declarations() + ['''// Read from memory, so that a latency run keeps the dependency of an argument on the previous result.
var tiny64: f64 = 1.0e-300
var tiny32: f32 = 1.0e-30

func fill(buffer: [..] f64, low, high: f64, seed: u64)
{
    var state = seed
    for i in 4096
    {
        state = (state * #wrap 6364136223846793005) + #wrap 1442695040888963407
        buffer[i] = low + (high - low) * (cast(f64, state >> 11) * 1.1102230246251565e-16)
    }
}
''']
    cases = [case for case in CASES if case[1] in names]
    for size in (64, 32):
        for index, (_, name, low, high) in enumerate(cases):
            y_low, y_high = (-10, 10) if name == 'pow' else (low, high)
            lines += [f'func case{index}Size{size}(x64, y64: [..] f64, x32, y32: [..] f32)->f64', '{']
            lines += [f'    fill(x64, {real(low)}, {real(high)}, 1)', f'    fill(y64, {real(y_low)}, {real(y_high)}, 2)']
            lines += ['    for i in 4096', '    {', '        x32[i] = cast(f32, x64[i])', '        y32[i] = cast(f32, y64[i])', '    }', '']
            lines += ['    var sink: f64']
            for latency in (False, True):
                for library in (False, True):
                    function = f'Native.{name}{"f" if size == 32 else ""}' if library else f'Swag.{name}'
                    argument = f'x{size}[i]' + (f' + total * tiny{size}' if latency else '')
                    if name in BINARY:
                        argument += f', y{size}[i]'
                    lines += ['    scope', '    {', f'        var total: f{size}', '        var best = 1.0e30_f64', '        for 100', '        {']
                    lines += ['            let start = Native.compareTicks()', '            for i in 4096', '            {']
                    lines += [f'                total {"=" if latency else "+="} {function}({argument})', '            }', '']
                    lines += ['            best = Swag.min(best, Native.compareTicks() - start)', '        }', '']
                    lines += ['        sink += cast(f64, total)', '        Swag.print(best / 4096, " ")', '    }', '']
            lines += ['    return sink', '}', '']
    lines += ['#main', '{', '    var x64, y64: [4096] f64', '    var x32, y32: [4096] f32', '    var sink: f64']
    for size in (64, 32):
        for index, (label, *_) in enumerate(cases):
            lines += [f'    Swag.print("{label}/f{size} ")', f'    sink += case{index}Size{size}(x64, y64, x32, y32)', '    Swag.print("\\n")']
    return lines + ['    Swag.print("sink ", sink, "\\n")', '}']


def build(compiler, folder, lines):
    subprocess.run(['gcc', '-O2', '-shared', '-fPIC', HERE / 'compare-libm.c', '-o', folder / 'libcompare.so', '-lmpfr', '-lm'], check=True)
    (folder / 'compare.swg').write_text('\n'.join(lines) + '\n', encoding='utf-8')
    environment = dict(os.environ, LIBRARY_PATH=str(folder), LD_LIBRARY_PATH=str(folder))
    environment.setdefault('SWAG_PATH', str(HERE.parents[2] / 'bin'))
    result = subprocess.run([compiler, 'build', '-f', folder / 'compare.swg', '-od', folder / 'out', '-bc', 'release'],
                            env=environment, capture_output=True, text=True)
    if result.returncode:
        sys.exit(result.stdout + result.stderr)
    return folder / 'out' / 'compare', environment


def run_all(program, environment, jobs, workers):
    def run(job):
        function, part, count = job
        variables = dict(environment, COMPARE_FUNCTION=str(function), COMPARE_PART=str(part), COMPARE_COUNT=str(count))
        result = subprocess.run([program], env=variables, capture_output=True, text=True)
        if result.returncode:
            sys.exit(f'{FUNCTIONS[function]}: the program failed with {result.returncode}\n{result.stderr}')
        return result.stdout

    with ThreadPoolExecutor(workers) as pool:
        yield from pool.map(run, jobs)


def accuracy(program, environment, names, options):
    failed = False
    jobs = [(FUNCTIONS.index(name), 0, options.count) for name in names]
    for output in run_all(program, environment, jobs, options.jobs):
        print(output, end='', flush=True)
        for line in output.splitlines():
            words = line.split()
            failed |= words[0] == 'wrong:' or (words[0] in FUNCTIONS and (words[-1] != '0' or float(line.split('swag ')[1].split()[0]) >= 1))
    return failed


def exhaustive(program, environment, names, options):
    failed = False
    jobs = [(FUNCTIONS.index(name), part, 0) for name in names for part in range(16)]
    results = run_all(program, environment, jobs, options.jobs)
    for name in names:
        rows = [next(results).split() for _ in range(16)]
        worst = max(rows, key=lambda row: float(row[1]))
        failed |= float(worst[1]) > 0.501
        print(f'{name:<6} swag {float(worst[1]):.5f} ({sum(int(r[3]) for r in rows)} misrounded)  '
              f'libm {max(float(r[2]) for r in rows):.5f} ({sum(int(r[4]) for r in rows)})  worst at {worst[5]}', flush=True)
    return failed


def speed(program, environment):
    output = subprocess.run([program], env=environment, capture_output=True, text=True, check=True).stdout
    print(f'{"":<14}{"throughput":>12}{"libm":>8}{"ratio":>7}{"latency":>12}{"libm":>8}{"ratio":>7}')
    for line in output.splitlines():
        words = line.split()
        if words[0] != 'sink':
            a, b, c, d = map(float, words[1:])
            print(f'{words[0]:<14}{a:>12.1f}{b:>8.1f}{a / b:>7.2f}{c:>12.1f}{d:>8.1f}{c / d:>7.2f}')
    return False


def main():
    parser = argparse.ArgumentParser(description='Compare the runtime math functions with MPFR and the C library.')
    parser.add_argument('mode', choices=['accuracy', 'exhaustive', 'speed'])
    parser.add_argument('--compiler', type=Path, required=True, help='swc executable, with its runtime beside it')
    parser.add_argument('--functions', default=','.join(FUNCTIONS), help='comma-separated names; all by default')
    parser.add_argument('--count', type=int, default=200000, help='random arguments per range of the accuracy run')
    parser.add_argument('--jobs', type=int, default=os.cpu_count(), help='processes of the accuracy and exhaustive runs')
    options = parser.parse_args()
    names = options.functions.split(',')
    for name in names:
        if name not in FUNCTIONS:
            parser.error(f'unknown function {name}')

    with tempfile.TemporaryDirectory(prefix='compare-libm-') as folder:
        lines = {'accuracy': accuracy_source, 'exhaustive': exhaustive_source, 'speed': lambda: speed_source(names)}[options.mode]()
        program, environment = build(options.compiler.resolve(), Path(folder), lines)
        if options.mode == 'speed':
            return int(speed(program, environment))
        return int({'accuracy': accuracy, 'exhaustive': exhaustive}[options.mode](program, environment, names, options))


if __name__ == '__main__':
    raise SystemExit(main())
