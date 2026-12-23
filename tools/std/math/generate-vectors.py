#!/usr/bin/env python3
"""Generate the reference values that test the runtime math functions.

Writes `bin/unittests/native/intrinsics/math_vectors.swg`: for every function, arguments that stress it
(around its thresholds, close to the multiples of pi / 2, next to one, at both ends of the range) and
the correctly rounded result, computed with 60 digits or more by mpmath.

    python tools/std/math/generate-vectors.py           # write the file
    python tools/std/math/generate-vectors.py --check   # exit 1 if the committed file differs

Needs mpmath (`pip install mpmath`).
"""
import argparse
import random
import struct
import sys
from pathlib import Path

try:
    from mpmath import mp, mpf
    import mpmath as m
except ImportError:
    sys.exit("generate-vectors.py needs mpmath: pip install mpmath")

OUTPUT = Path(__file__).resolve().parents[3] / 'bin' / 'unittests' / 'native' / 'intrinsics' / 'math_vectors.swg'
FORMATS = {64: ('<d', '<Q', 53, -1074, 1024), 32: ('<f', '<I', 24, -149, 128)}


def bits(value, size):
    real, integer, *_ = FORMATS[size]
    return struct.unpack(integer, struct.pack(real, value))[0]


def number(value, size):
    real, integer, *_ = FORMATS[size]
    return struct.unpack(real, struct.pack(integer, value))[0]


def rounded(value, size):
    """The bits of the closest number of a format, with one rounding even for a subnormal."""
    _, _, digits, lowest, highest = FORMATS[size]
    if value == 0:
        return 0
    sign = 1 << (size - 1) if value < 0 else 0
    value = abs(value)
    step = max(int(m.floor(m.log(value, 2))) - digits + 1, lowest)
    # The logarithm of a value next to a power of two may land on the wrong side.
    if value < mpf(2) ** (step + digits - 1) and step > lowest:
        step -= 1
    result = m.nint(value / mpf(2) ** step) * mpf(2) ** step
    if result >= mpf(2) ** highest:
        return sign | bits(float('inf'), size)
    return sign | bits(float(result), size)


FUNCTIONS = {
    'sin': m.sin, 'cos': m.cos, 'tan': m.tan, 'sinh': m.sinh, 'cosh': m.cosh, 'tanh': m.tanh,
    'asin': m.asin, 'acos': m.acos, 'atan': m.atan, 'asinh': m.asinh, 'acosh': m.acosh, 'atanh': m.atanh,
    'log': m.log, 'log2': lambda x: m.log(x) / m.log(2), 'log10': lambda x: m.log(x) / m.log(10),
    'exp': m.exp, 'exp2': lambda x: mpf(2) ** x, 'pow': lambda x, y: x ** y, 'atan2': m.atan2,
    'expm1': m.expm1, 'log1p': m.log1p, 'cbrt': lambda x: m.sign(x) * m.cbrt(abs(x)), 'hypot': m.hypot,
}


def neighbours(values, size):
    for value in values:
        value = number(bits(value, size), size)
        yield value
        yield number(bits(value, size) + 1, size)
        yield number(bits(value, size) - 1, size)


def arguments(name, size, source):
    """The arguments of a function: both sides of every threshold, then random ones."""
    def between(low, high, count):
        return [number(bits(source.uniform(low, high), size), size) for _ in range(count)]

    def powers(low, high, count):
        return [number(bits(source.uniform(1, 2) * 2.0 ** source.randint(low, high), size), size) for _ in range(count)]

    last = FORMATS[size][4] - 1
    first = FORMATS[size][3]
    if name in ('sin', 'cos', 'tan'):
        edges = [m.pi / 4, m.pi / 2, m.pi, 3 * m.pi / 2, 100 * m.pi, 2 ** 28, 0.125, 2 ** -27, 2 ** -12]
        found = list(neighbours([float(x) for x in edges], size)) + between(-10, 10, 24) + powers(20, last, 24) + powers(first, 0, 8)
        # The arguments closest to a multiple of pi / 2, for each format.
        found += [5.319372648326541e+255, 6381956970095103 * 2.0 ** 797] if size == 64 else [16367173 * 2.0 ** 72, 8238360 * 2.0 ** 20]
    elif name in ('sinh', 'cosh', 'tanh'):
        limit = 710.4 if size == 64 else 89.4
        found = list(neighbours([0.25, 1, 20, 40, limit, 2 ** -27], size)) + between(-5, 5, 24) + between(5, limit, 16) + powers(first, 0, 12)
    elif name in ('asin', 'acos'):
        found = list(neighbours([0.5, 2 ** -27, 2 ** -12], size)) + [1.0, -1.0, number(bits(1.0, size) - 1, size)]
        found += between(-1, 1, 40) + between(0.99, 1, 8) + powers(first, -1, 8)
    elif name == 'asinh':
        found = list(neighbours([0.25, 1, 2 ** -27, 2 ** 28], size)) + between(-10, 10, 30) + powers(first, last, 24)
    elif name == 'acosh':
        found = list(neighbours([1.25, 2, 2 ** 28], size)) + [number(bits(1.0, size) + i, size) for i in (0, 1, 2, 5)]
        found += between(1, 1.01, 12) + between(1, 10, 24) + powers(3, last, 16)
    elif name == 'atanh':
        found = list(neighbours([0.25, 0.5, 2 ** -27], size)) + [number(bits(1.0, size) - 1, size), number(bits(-1.0, size) - 1, size)]
        found += between(-1, 1, 40) + between(0.99, 1, 8) + powers(first, -3, 8)
    elif name == 'atan':
        found = list(neighbours([0.0625, 1, 16, 2 ** -27, 2 ** 60], size)) + between(-10, 10, 30) + powers(first, last, 24)
    elif name in ('log', 'log2', 'log10'):
        found = list(neighbours([1, 2, 10, 0.5, 100, 2.0 ** (first + FORMATS[size][2] - 1)], size)) + between(0.9, 1.1, 24) + between(1, 100, 12) + powers(first, last, 24)
        found += [number(1, size), number(bits(float('inf'), size) - 1, size)]
    elif name in ('exp', 'exp2'):
        scale = float(m.log(2)) if name == 'exp' else 1.0
        top, bottom = scale * (last + 1), scale * (first - 1)
        found = list(neighbours([1, 0.5, 2 ** -54], size)) + between(-2, 2, 16) + between(bottom + 1, top - 1, 30)
        found += between(bottom, scale * (first + FORMATS[size][2] - 1), 16)
    elif name == 'expm1':
        found = list(neighbours([0.1875, 0.25, 1, 2 ** -54, 64], size)) + between(-0.3, 0.3, 24) + between(-40, last * 0.69, 24) + powers(first, 0, 8)
    elif name == 'log1p':
        found = list(neighbours([1, 2 ** -36, 2 ** -25, 2 ** -53], size)) + [number(bits(-1.0, size) - 1, size)]
        found += between(-0.99, 1, 30) + powers(first, last, 24)
    elif name == 'cbrt':
        found = list(neighbours([1, 8, 27, 1000], size)) + between(-100, 100, 16) + powers(first, last, 32) + [number(1, size)]
    elif name == 'pow':
        found = []
        for _ in range(48):
            x = powers(-40, 40, 1)[0]
            limit = 0.9 * last / abs(float(m.log(x, 2)))
            found.append((x, between(-limit, limit, 1)[0]))
        for _ in range(24):
            x = between(0.95, 1.05, 1)[0]
            found.append((x, between(0, first / float(m.log(x, 2)), 1)[0]))
        found += [(-3.0, 5.0), (-3.0, 4.0), (-2.0, -3.0), (10.0, 2.0), (2.0, 0.5), (0.5, float(-first)), (1.0, 1e10)]
    else:
        found = [(y, x) for y, x in zip(between(-10, 10, 40), between(-10, 10, 40))]
        found += [(y, y * source.uniform(-0.1, 0.1)) for y in powers(-30, 30, 12)] + [(y * source.uniform(-0.05, 0.05), -y) for y in powers(-30, 30, 12)]
        found += [(y, x) for y, x in zip(powers(first + 60, last, 12), powers(first + 60, last, 12))]
        found = [tuple(number(bits(v, size), size) for v in pair) for pair in found]
    return [x for x in found if x != 0]


def source():
    generator = random.Random(20240229)
    lines = [
        '// Generated by tools/std/math/generate-vectors.py. Do not edit.',
        '//',
        '// The correctly rounded results of the math functions, on arguments chosen to stress them. A result may be the',
        '// neighbour of the correct one: that is an error below one unit in the last place.',
        '',
        '#global private',
        '',
    ]
    mp.dps = 60
    for size in (64, 32):
        width = size // 4
        for name, function in FUNCTIONS.items():
            pairs = name in ('pow', 'atan2', 'hypot')
            rows = []
            for argument in arguments(name, size, generator):
                values = argument if pairs else (argument,)
                # A huge angle needs its integer part, and 2 / pi as far.
                mp.dps = 60 + max(0, int(abs(m.log(abs(mpf(values[0])), 10)))) if name in ('sin', 'cos', 'tan') else 60
                result = rounded(function(*[mpf(v) for v in values]), size)
                rows.append(', '.join(f'0x{b:0{width}X}' for b in [*(bits(v, size) for v in values), result]))
            columns = 3 if pairs else 2
            lines += [f'const {name.capitalize()}{size}: [{len(rows) * columns}] u{size} = [']
            lines += [f'    {row}{"]" if row is rows[-1] else ","}' for row in rows]
            lines += ['']
    for size in (64, 32):
        lines += [
            '// The bits of a number, ordered like the numbers.',
            f'func rank{size}(value: f{size})->s64',
            '{',
            f'    let bits = cast(s64, cast #bit (s{size}, value))',
            f'    return bits < 0 ? {"Swag.S64.Min" if size == 64 else "-0x8000_0000"} - #wrap bits : bits',
            '}',
            '',
            '#test',
            '{',
        ]
        for name in FUNCTIONS:
            pairs = name in ('pow', 'atan2', 'hypot')
            columns = 3 if pairs else 2
            table = f'{name.capitalize()}{size}'
            read = [f'cast #bit (f{size}, {table}[i * {columns}{f" + {k}" if k else ""}])' for k in range(columns)]
            lines += [
                f'    for i in {table}.count / {columns}',
                '    {',
                f'        let got = Swag.{name}({", ".join(read[:-1])})',
                f'        Swag.require(Swag.abs(rank{size}(got) - rank{size}({read[-1]})) <= 1, "{name}")',
                '    }',
                '',
            ]
        lines[-1] = '}'
        lines += ['']
    while not lines[-1]:
        lines.pop()
    return '\r\n'.join(lines + [''])


def main():
    parser = argparse.ArgumentParser(description='Generate the reference values of the runtime math functions.')
    parser.add_argument('--check', action='store_true', help='exit 1 if the committed file differs')
    arguments = parser.parse_args()
    text = source().encode('utf-8')
    if arguments.check:
        # A checkout may use either line ending.
        same = OUTPUT.exists() and OUTPUT.read_bytes().replace(b'\r\n', b'\n') == text.replace(b'\r\n', b'\n')
        print('up to date' if same else f'{OUTPUT} differs')
        return 0 if same else 1
    OUTPUT.write_bytes(text)
    print(f'wrote {OUTPUT}')
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
