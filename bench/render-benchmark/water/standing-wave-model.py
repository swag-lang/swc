#!/usr/bin/env python3
"""Compare fluxes in a fully wet, one-dimensional, flat-bottom standing wave."""

import math

import numpy as np


GRAVITY = 9.80665
LENGTH = 9.6
DEPTH = 0.25
PERIOD = LENGTH / math.sqrt(DEPTH * GRAVITY)


def face_states(state, reconstruction, mirrored_walls):
    reflect = np.array([1.0, -1.0])
    padded = np.vstack((state[0] * reflect, state, state[-1] * reflect))
    left = padded[:-1].copy()
    right = padded[1:].copy()
    if reconstruction == "constant":
        return left, right

    back = state - padded[:-2]
    forward = padded[2:] - state
    lower = np.minimum(back, forward)
    upper = np.maximum(back, forward)

    def limit(offset):
        return np.where(lower > 0, np.minimum(offset, lower), np.where(upper < 0, np.maximum(offset, upper), 0))

    if reconstruction == "linear":
        near = far = limit(0.25 * back + 0.25 * forward)
    else:
        near = limit(back / 3 + forward / 6)
        far = limit(back / 6 + forward / 3)

    if mirrored_walls:
        left[1:] = state + far
        right[:-1] = state - near
        left[0] = right[0] * reflect
        right[-1] = left[-1] * reflect
    else:
        count = len(state)
        left[2:count - 1] = state[1:count - 2] + far[1:count - 2]
        right[2:count - 1] = state[2:count - 1] - near[2:count - 1]
    return left, right


def flux_divergence(state, reconstruction, solver, mirrored_walls):
    left, right = face_states(state, reconstruction, mirrored_walls)
    u0, u1 = left[:, 1] / left[:, 0], right[:, 1] / right[:, 0]
    c0, c1 = np.sqrt(GRAVITY * left[:, 0]), np.sqrt(GRAVITY * right[:, 0])
    f0, f1 = left * u0[:, None], right * u1[:, None]
    f0[:, 1] += 0.5 * GRAVITY * left[:, 0] ** 2
    f1[:, 1] += 0.5 * GRAVITY * right[:, 0] ** 2
    if solver == "hll":
        roe_velocity = (c0 * u0 + c1 * u1) / (c0 + c1)
        roe_wave = np.sqrt(0.5 * (c0 * c0 + c1 * c1))
        lower = np.minimum.reduce([u0 - c0, u1 - c1, roe_velocity - roe_wave, np.zeros_like(u0)])[:, None]
        upper = np.maximum.reduce([u0 + c0, u1 + c1, roe_velocity + roe_wave, np.zeros_like(u0)])[:, None]
        flux = (upper * f0 - lower * f1 + lower * upper * (right - left)) / (upper - lower)
    else:
        speed = np.maximum(np.abs(u0) + c0, np.abs(u1) + c1)[:, None]
        flux = 0.5 * (f0 + f1 - speed * (right - left))
    return flux[:-1] - flux[1:]


def run(count, reconstruction, integrator, solver, mirrored_walls=False):
    spacing = LENGTH / count
    basis = np.cos(2 * np.pi * (np.arange(count) + 0.5) / count)
    state = np.column_stack((DEPTH + 0.001 * basis, np.zeros(count)))
    initial = (state[:, 0] - DEPTH) @ basis
    previous = initial
    elapsed = 0.0
    crossing = 0.0
    retention = []

    for cycle in range(1, 4):
        end = cycle * PERIOD
        while end - elapsed > 1e-8:
            frame = min(1 / 60, end - elapsed)
            remaining = frame
            while remaining > 1e-8:
                depth, discharge = state.T
                speed = np.max(np.abs(discharge / depth) + 2 * np.sqrt(GRAVITY * depth))
                seconds = min(remaining, 1 / 45, 0.4 * spacing / speed)
                scale = seconds / spacing
                predicted = state + scale * flux_divergence(state, reconstruction, solver, mirrored_walls)
                if integrator == "rk2":
                    corrected = predicted + scale * flux_divergence(predicted, reconstruction, solver, mirrored_walls)
                    state = 0.5 * (state + corrected)
                else:
                    state = predicted
                if not np.all(np.isfinite(state)) or np.any(state[:, 0] <= 0):
                    raise ValueError("standing wave left the fully wet regime")
                remaining -= seconds

            projected = (state[:, 0] - DEPTH) @ basis
            if crossing == 0 and previous > 0 and projected <= 0:
                crossing = elapsed + frame * previous / (previous - projected)
            elapsed += frame
            previous = projected
        retention.append(previous / initial)

    return 100 * retention[0], 100 * retention[2], 100 * abs(crossing / PERIOD - 0.25)


def main():
    variants = [
        ("constant", "euler", "llf", False),
        ("constant", "rk2", "llf", False),
        ("constant", "euler", "hll", False),
        ("linear", "euler", "llf", False),
        ("linear", "rk2", "llf", False),
        ("linear", "rk2", "llf", True),
        ("quadratic", "rk2", "llf", False),
        ("quadratic", "rk2", "llf", True),
    ]
    print("cells reconstruction integrator flux mirrored-walls retained-1-percent retained-3-percent phase-error-percent")
    for count in (32, 64):
        for variant in variants:
            results = run(count, *variant)
            print(count, *variant, *(f"{value:.5f}" for value in results))


if __name__ == "__main__":
    main()
