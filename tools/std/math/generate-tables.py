#!/usr/bin/env python3
"""Generate the tables and polynomials of the runtime math functions.

`bin/runtime/math.swg` computes the transcendental functions of `Swag` (`Swag.sin` to `Swag.pow`)
from the constants in `bin/runtime/math.tables.swg`, which this script writes. Every table is
evaluated with 60 digits, and every polynomial is a minimax fit found by the Remez exchange, with its
coefficients rounded one at a time while the others are fitted again. Nothing is copied from another
math library.

    python tools/std/math/generate-tables.py           # write the file and print the fit errors
    python tools/std/math/generate-tables.py --check   # exit 1 if the committed file differs

Needs mpmath (`pip install mpmath`).
"""
import argparse
import struct
import sys
from pathlib import Path

try:
    from mpmath import mp, mpf, matrix, lu_solve
    import mpmath as m
except ImportError:
    sys.exit("generate-tables.py needs mpmath: pip install mpmath")

mp.dps = 60
OUTPUT = Path(__file__).resolve().parents[3] / 'bin' / 'runtime' / 'math.tables.swg'
LN2 = m.log(2)
EXP_BITS = 7
LOG_BITS = 7
CIRCLE = 256
# Bits of the smallest mantissa of the logarithm's range [z, 2z): 1.0 falls inside a table interval.
LOG_BASE = 0x3FE6955500000000


def bits(value):
    return struct.unpack('<Q', struct.pack('<d', value))[0]


def from_bits(value):
    return struct.unpack('<d', struct.pack('<Q', value))[0]


def cut(value, step):
    """Rounds `value` to a multiple of the power of two `step`."""
    return float(m.nint(value / step) * step)


def remez(target, weight, low, high, count, fixed=()):
    """Fits the coefficients after `fixed` of a polynomial with `count` of them, and returns the
    coefficients with the largest weighted error."""
    low, high = mpf(low), mpf(high)
    free = count - len(fixed)
    points = [(low + high) / 2 - (high - low) / 2 * m.cos(m.pi * (2 * i + 1) / (2 * free + 2)) for i in range(free + 1)]
    # A point where the weight vanishes constrains nothing.
    points = [x if abs(x) > (high - low) / 1000 else (high - low) / 1000 for x in points]
    grid = [(low + high) / 2 - (high - low) / 2 * m.cos(m.pi * i / 400) for i in range(401)]
    grid = [x for x in grid if abs(x) > (high - low) / 1000]
    known = [(x, target(x), weight(x)) for x in grid]
    coefficients = None
    for _ in range(12):
        system, right = matrix(free + 1, free + 1), matrix(free + 1, 1)
        for row, x in enumerate(points):
            for column in range(free):
                system[row, column] = x ** (column + len(fixed))
            system[row, free] = (-1) ** row / abs(weight(x))
            right[row] = target(x) - sum(c * x ** i for i, c in enumerate(fixed))
        solution = lu_solve(system, right)
        coefficients = list(fixed) + [solution[i] for i in range(free)]
        errors = [(x, w * (m.polyval(coefficients[::-1], x) - t)) for x, t, w in known]
        # One extremum for each run of errors of one sign.
        extrema = []
        for x, error in errors:
            if extrema and (extrema[-1][1] > 0) == (error > 0):
                if abs(error) > abs(extrema[-1][1]):
                    extrema[-1] = (x, error)
            else:
                extrema.append((x, error))
        while len(extrema) > free + 1:
            extrema.pop(0 if abs(extrema[0][1]) < abs(extrema[-1][1]) else -1)
        if len(extrema) < free + 1:
            break
        points = [x for x, _ in extrema]
        sizes = [abs(error) for _, error in extrema]
        if max(sizes) < min(sizes) * mpf('1.001'):
            break
    return coefficients, max(abs(w * (m.polyval(coefficients[::-1], x) - t)) for x, t, w in known)


def fit(name, what, target, weight, low, high, count):
    grid = [mpf(low) + (mpf(high) - mpf(low)) * i / 1000 for i in range(1001)]
    known = [(x, target(x), weight(x)) for x in grid]
    optimum, _ = remez(target, weight, low, high, count)
    error, fixed = None, None

    # Fitting again after rounding a coefficient helps while enough of them remain: keep the best.
    for refits in range(min(count - 1, 4)):
        rounded, coefficients = [], optimum
        try:
            while len(rounded) < count:
                rounded.append(mpf(float(coefficients[len(rounded)])))
                if len(rounded) <= refits:
                    coefficients, _ = remez(target, weight, low, high, count, rounded)
        except ZeroDivisionError:
            continue
        largest = max(abs(w * (m.polyval(rounded[::-1], x) - t)) for x, t, w in known)
        if error is None or largest < error:
            error, fixed = largest, rounded

    print(f'{name:<10} {count} terms, error 2^{float(m.log(error, 2)):.1f}')
    lines = [f'    // {what}']
    lines += [f'    const {name}{i} = {float(c)!r}_f64' for i, c in enumerate(fixed)]
    return lines + ['']


def direct(function, order, at_zero):
    """(f(x) - its first terms) / x**order; `function` returns the numerator, extra digits absorb the
    cancellation."""
    def value(x):
        if x == 0:
            return mpf(at_zero)
        with m.workdps(110):
            return function(x) / x ** order
    return value


def array(name, comment, kind, values):
    lines = [f'    // {line}' for line in comment] + [f'    const {name}: [{len(values)}] {kind} = [']
    for start in range(0, len(values), 4):
        row = ', '.join(values[start:start + 4])
        lines.append(f'        {row}{"]" if start + 4 >= len(values) else ","}')
    return lines + ['']


def constants():
    half_pi = m.pi / 2
    first = float(half_pi)
    second = float(half_pi - first)
    third = float(half_pi - first - second)
    ln2_high = cut(LN2, mpf(2) ** -42)
    inverse_ln2 = float(1 / LN2)
    inverse_ln10 = float(1 / m.log(10))
    rows = [
        ('HalfPi1', first, 'pi / 2, as the sum of three numbers.'),
        ('HalfPi2', second, None),
        ('HalfPi3', third, None),
        ('AngleInvStep', float(CIRCLE / 4 / half_pi), 'The step pi / 128 of the table of sines, as the sum of three numbers, and its inverse.'),
        ('AngleStep1', first * 4 / CIRCLE, None),
        ('AngleStep2', second * 4 / CIRCLE, None),
        ('AngleStep3', third * 4 / CIRCLE, None),
        ('Ln2', float(LN2), None),
        ('Ln2High', ln2_high, 'ln(2), whose first part leaves room to multiply it by an exponent exactly.'),
        ('Ln2Low', float(LN2 - ln2_high), None),
        ('InvLn2', inverse_ln2, '1 / ln(2) and 1 / ln(10), each with the rest of its value.'),
        ('InvLn2Low', float(1 / LN2 - inverse_ln2), None),
        ('InvLn10', inverse_ln10, None),
        ('InvLn10Low', float(1 / m.log(10) - inverse_ln10), None),
    ]
    size = 1 << EXP_BITS
    step_high = float(LN2 / size)
    rows += [
        ('ExpInvStep', float(size / LN2), 'The step ln(2) / 128 of the exponential table, and its inverse.'),
        ('ExpStep', step_high, None),
        ('ExpStepLow', float(LN2 / size - step_high), None),
    ]
    lines = []
    for name, value, comment in rows:
        if comment:
            lines.append(f'    // {comment}')
        lines.append(f'    const {name} = {value!r}_f64')
    return lines + ['']


def exp_table():
    size = 1 << EXP_BITS
    values = []
    for i in range(size):
        exact = mpf(2) ** (mpf(i) / size)
        near = float(exact)
        values += [f'0x{bits(float(exact / near - 1)):016X}', f'0x{(bits(near) - (i << (52 - EXP_BITS))) & (2 ** 64 - 1):016X}']
    return array('ExpTable', [
        "For every i, the relative rest of 2^(i / 128), then the bits of its nearest 'f64' minus",
        "'i << 45': adding 'k << 45' to them gives 2^(k / 128) for any k equal to i modulo 128."], 'u64', values)


def log_table():
    size = 1 << LOG_BITS
    width = 1 << (52 - LOG_BITS)
    values = []
    binary = []
    largest = 0
    for i in range(size):
        first, last = from_bits(LOG_BASE + i * width), from_bits(LOG_BASE + (i + 1) * width - 1)
        if first <= 1 <= last:
            inverse = 1.0
        else:
            # Few enough bits for z * inverse - 1 to be exact.
            inverse = cut(2 / (mpf(first) + mpf(last)), mpf(2) ** (-8 if first >= 1 else -7))
        largest = max(largest, abs(mpf(first) * inverse - 1), abs(mpf(last) * inverse - 1))
        exact = -m.log(mpf(inverse))
        high = cut(exact, mpf(2) ** -42)
        values += [repr(inverse), repr(high), repr(float(exact - high))]
        binary += [repr(inverse), repr(float(exact / LN2))]
    print(f'LogTable   largest reduced argument {float(largest):.6f}')
    assert largest < mpf('0.00575')
    return array('LogTable', [
        'For every interval of the mantissa, a short approximation of its inverse 1 / c, then ln(c) in two parts.'],
        'f64', values) + array('Log2Table', ["The same inverses, then log2(c), for the 'f32' functions."], 'f64', binary)


def atan_table():
    values = []
    for octave in range(-4, 4):
        for i in range(8):
            center = mpf(2) ** octave * (1 + (mpf(i) + 0.5) / 8)
            exact = m.atan(center)
            high = float(exact)
            values += [repr(float(center)), repr(high), repr(float(exact - high))]
    return array('AtanTable', [
        'For every eighth of an octave from 1 / 16 to 16, its center c, then atan(c) in two parts.'], 'f64', values)


def sin_table():
    values = []
    for i in range(CIRCLE):
        # The multiples of pi / 2 have no rest, not even one from the working precision.
        exact = mpf([0, 1, 0, -1][i * 4 // CIRCLE]) if i % (CIRCLE // 4) == 0 else m.sin(2 * m.pi * i / CIRCLE)
        high = float(exact)
        values += [repr(high), repr(float(exact - high))]
    return array('SinTable', [
        'For every i around the circle, sin(i * pi / 128) in two parts. The cosine is 64 entries further.'], 'f64', values)


def two_over_pi_steps():
    with m.workdps(200):
        values = [int(m.floor(2 / m.pi * mpf(2) ** (8 * i + 62))) & (2 ** 64 - 1) for i in range(22)]
    return array('TwoOverPiSteps', ["The bits of 2 / pi from the one of weight 2^(1 - 8 * i), for the exponents of an 'f32'."],
                 'u64', [f'0x{value:016X}' for value in values])


def two_over_pi():
    with m.workdps(500):
        digits = int(m.floor(2 / m.pi * mpf(2) ** 1280))
    words = ['0x0000000000000000'] + [f'0x{(digits >> (1280 - 64 * (i + 1))) & (2 ** 64 - 1):016X}' for i in range(20)]
    return array('TwoOverPiBits', ['A zero word, then the bits of 2 / pi after the binary point.'], 'u64', words)


def polynomials():
    sine = direct(lambda x: m.sin(x) - x, 3, mpf(-1) / 6)
    cosine = direct(lambda x: m.cos(x) - 1, 2, mpf(-1) / 2)
    arcsine = direct(lambda x: m.asin(x) - x, 3, mpf(1) / 6)
    arctangent = direct(lambda x: m.atan(x) - x, 3, mpf(-1) / 3)
    sinh = direct(lambda x: m.sinh(x) - x, 3, mpf(1) / 6)
    tanh = direct(lambda x: m.tanh(x) - x, 3, mpf(-1) / 3)
    arcsinh = direct(lambda x: m.asinh(x) - x, 3, mpf(-1) / 6)
    arctanh = direct(lambda x: m.atanh(x) - x, 3, mpf(1) / 3)
    exponential = direct(lambda x: m.exp(x) - 1 - x, 2, mpf(1) / 2)
    growth = direct(lambda x: m.exp(x) - 1 - x - x * x / 2, 3, mpf(1) / 6)
    power_of_two = direct(lambda x: mpf(2) ** x - 1, 1, LN2)
    logarithm = direct(lambda x: m.log(1 + x) - x + x * x / 2, 3, mpf(1) / 3)
    steps = direct(lambda x: m.exp(x * LN2 / (1 << EXP_BITS)) - 1, 1, LN2 / (1 << EXP_BITS))

    def even(function):
        return lambda u: function(m.sqrt(u))

    def square(value):
        return mpf(value) ** 2

    angle = square(m.pi / CIRCLE * mpf('1.001'))
    step = LN2 / (2 << EXP_BITS) * mpf('1.001')
    half_step = mpf(1) / (2 << EXP_BITS) * mpf('1.001')
    reduced = mpf('0.00575')
    u = lambda u: u
    lines = []
    lines += fit('Sin', '(sin(x) - x) / x^3 in x^2, within half a step of the table.', even(sine), u, 0, angle, 3)
    lines += fit('Cos', '(cos(x) - 1) / x^2 in x^2, within half a step of the table.', even(cosine), u, 0, angle, 3)
    lines += fit('Asin', '(asin(x) - x) / x^3 in x^2, up to 1 / 2.', even(arcsine), u, 0, square(0.5), 14)
    lines += fit('Atan', '(atan(x) - x) / x^3 in x^2, up to 1 / 16.', even(arctangent), u, 0, square(mpf(1) / 16), 6)
    lines += fit('Sinh', '(sinh(x) - x) / x^3 in x^2, up to 1.', even(sinh), u, 0, 1, 7)
    lines += fit('Tanh', '(tanh(x) - x) / x^3 in x^2, up to 1 / 4.', even(tanh), u, 0, square(0.25), 9)
    lines += fit('Asinh', '(asinh(x) - x) / x^3 in x^2, up to 1 / 4.', even(arcsinh), u, 0, square(0.25), 9)
    lines += fit('Atanh', '(atanh(x) - x) / x^3 in x^2, up to 1 / 4.', even(arctanh), u, 0, square(0.25), 10)
    lines += fit('Exp', '(exp(x) - 1 - x) / x^2, within half a step of the table.', exponential, lambda x: x * x, -step, step, 4)
    lines += fit('Exp2', '(2^x - 1) / x, within half a step of the table.', power_of_two, u, -half_step, half_step, 5)
    lines += fit('Log', '(ln(1 + x) - x + x^2 / 2) / x^3, up to 0.00575.', logarithm, lambda x: x * x, -reduced, reduced, 6)
    lines += fit('Growth', '(exp(x) - 1 - x - x^2 / 2) / x^3, up to 3 / 16.', growth, lambda x: x * x, -0.1875, 0.1875, 10)
    lines += fit('Root', '1 / cbrt(x) from 1 to 2, roughly.', lambda x: 1 / m.cbrt(x), m.cbrt, 1, 2, 5)
    lines += ["    // The same functions, to the precision an 'f32' result needs.", '']
    lines += fit('SinF', '(sin(x) - x) / x^3 in x^2, within half a step of the table.', even(sine), u, 0, angle, 2)
    lines += fit('CosF', '(cos(x) - 1) / x^2 in x^2, within half a step of the table.', even(cosine), u, 0, angle, 2)
    lines += fit('AsinF', '(asin(x) - x) / x^3 in x^2, up to 1 / 2.', even(arcsine), u, 0, square(0.5), 8)
    lines += fit('AtanF', '(atan(x) - x) / x^3 in x^2, up to 1 / 16.', even(arctangent), u, 0, square(mpf(1) / 16), 3)
    lines += fit('SinhF', '(sinh(x) - x) / x^3 in x^2, up to 1.', even(sinh), u, 0, 1, 5)
    lines += fit('TanhF', '(tanh(x) - x) / x^3 in x^2, up to 1 / 4.', even(tanh), u, 0, square(0.25), 5)
    lines += fit('AsinhF', '(asinh(x) - x) / x^3 in x^2, up to 1 / 4.', even(arcsinh), u, 0, square(0.25), 5)
    lines += fit('AtanhF', '(atanh(x) - x) / x^3 in x^2, up to 1 / 4.', even(arctanh), u, 0, square(0.25), 5)
    lines += fit('ExpF', '(2^(x / 128) - 1) / x, up to 1 / 2.', steps, u, -0.501, 0.501, 3)
    lines += fit('GrowthF', '(exp(x) - 1 - x) / x^2, up to 1 / 4.', exponential, u, -0.25, 0.25, 7)
    lines += fit('LogF', '(ln(1 + x) - x + x^2 / 2) / x^3, up to 0.00575.', logarithm, lambda x: x * x, -reduced, reduced, 3)
    return lines


def source():
    lines = [
        '// Generated by tools/std/math/generate-tables.py. Do not edit.',
        '// swc-format off',
        '',
        '// Constants, tables and minimax polynomials of the math functions in math.swg.',
        'namespace __Math',
        '{',
    ]
    lines += constants() + polynomials() + exp_table() + log_table() + sin_table() + atan_table() + two_over_pi() + two_over_pi_steps()
    while not lines[-1]:
        lines.pop()
    return '\r\n'.join(lines + ['}', ''])


def main():
    parser = argparse.ArgumentParser(description='Generate the tables of the runtime math functions.')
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
