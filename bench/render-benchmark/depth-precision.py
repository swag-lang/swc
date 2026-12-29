#!/usr/bin/env python3
"""Compare perspective f32 depth conventions in camera space."""

from statistics import median
import struct

NEAR = 0.125
FAR = 100_000.0
GAP = 0.01
SAMPLES = 4096


def f32(value):
    return struct.unpack('=f', struct.pack('=f', value))[0]


def coefficients(convention, finite):
    if convention == 'reversed-direct':
        if finite:
            return NEAR / (FAR - NEAR), NEAR * FAR / (FAR - NEAR)
        return 0.0, NEAR
    if finite:
        return (FAR + NEAR) / (FAR - NEAR), 2 * NEAR * FAR / (FAR - NEAR)
    return 1.0, 2 * NEAR


def store(distance, convention, finite, fused):
    # Round the authored coefficients and model the clip Z multiply-add either way.
    a, b = map(f32, coefficients(convention, finite))
    direct = convention == 'reversed-direct'
    if direct:
        a = -a
    else:
        b = -b
    scaled = a * distance if fused else f32(a * distance)
    ndc = f32(f32(scaled + b) / distance)
    if direct:
        return ndc
    if convention == 'reversed-remapped':
        ndc = -ndc
    return f32((ndc + 1.0) * 0.5)


def reconstruct(encoded, convention, finite):
    a, b = coefficients(convention, finite)
    if convention == 'reversed-direct':
        return b / (encoded + a)
    # Use double precision to invert the ideal projection and isolate encoding error.
    reversed_window_depth = encoded if convention == 'reversed-remapped' else 1.0 - encoded
    return b / ((a - 1.0) + 2.0 * reversed_window_depth)


def measure(base, convention, finite, fused):
    errors = []
    separated = 0
    for index in range(SAMPLES):
        point = f32(base + index / SAMPLES)
        point_behind = f32(base + index / SAMPLES + GAP)
        assert point < point_behind
        encoded = store(point, convention, finite, fused)
        second = store(point_behind, convention, finite, fused)
        assert 0.0 <= encoded <= 1.0 and 0.0 <= second <= 1.0
        if convention == 'forward':
            assert encoded <= second
        else:
            assert encoded >= second
        separated += int(encoded != second)
        errors.append(abs(reconstruct(encoded, convention, finite) - point))
    return separated, median(errors), max(errors)


def main():
    print('projection clip-range arithmetic distance-m separate/4096 median-error-m max-error-m')
    for convention in ('forward', 'reversed-remapped', 'reversed-direct'):
        for finite in (True, False):
            for fused in (False, True):
                for base in (100, 1000, 10_000):
                    separated, median_error, maximum = measure(base, convention, finite, fused)
                    print(convention, 'finite' if finite else 'infinite', 'fused' if fused else 'separate',
                          base, f'{separated}/{SAMPLES}', f'{median_error:.8g}', f'{maximum:.8g}')


if __name__ == '__main__':
    main()
