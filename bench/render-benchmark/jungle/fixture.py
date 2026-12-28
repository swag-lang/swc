#!/usr/bin/env python3
"""Generate the original Prism jungle catalog from a fixed seed, using only Python."""

import argparse
import json
import math
from pathlib import Path
import random
import struct

CELL = 24
COLUMNS = 9
ROWS = range(-2, 3)
ZONES = 3


def add(a, b):
    return tuple(x + y for x, y in zip(a, b))


def mul(a, k):
    return tuple(x * k for x in a)


def cross(a, b):
    x, y, z = a
    u, v, w = b
    return y * w - z * v, z * u - x * w, x * v - y * u


def unit(a):
    return mul(a, 1 / math.hypot(*a))


def basis(direction):
    up = (0, 1, 0) if abs(direction[1]) < 0.9 else (0, 0, 1)
    side = unit(cross(up, direction))
    return side, cross(direction, side)


def trail(x):
    return 12 + 3.4 * math.sin(x * 0.065) + 1.1 * math.sin(x * 0.155)


def terrain_height(x, z):
    ridge = min(1.0, abs(z - trail(x)) / 11)
    return (0.55 * math.sin(x * 0.076) + 0.38 * math.cos(z * 0.24 + x * 0.067)
            + ridge * (0.52 * math.sin(x * 0.16 - z * 0.28) + 0.33 * math.cos(x * 0.37 + z * 0.29)))


class Surface:
    def __init__(self, distant=False):
        self.distant = distant
        self.positions = []
        self.normals = []
        self.uv = []
        self.colors = bytearray()
        self.indices = []

    def vertex(self, point, normal, uv, color):
        self.positions.append(point)
        self.normals.append(normal)
        self.uv.append(uv)
        self.colors.extend(round(255 * min(1, max(0, v))) for v in color)
        self.colors.append(255)

    def patch(self, rows, columns, sample, back=False):
        base = len(self.positions)
        for row in range(rows + 1):
            for column in range(columns + 1):
                self.vertex(*sample(row / rows, column / columns))
        for row in range(rows):
            for column in range(columns):
                a = base + row * (columns + 1) + column
                b, c = a + columns + 1, a + 1
                d = b + 1
                self.indices.extend((a, c, b, b, c, d) if back else (a, b, c, b, d, c))

    def tube(self, origin, tip, radius, end, rows, sides, phase=0, bend=(0, 0, 0)):
        axis = add(tip, mul(origin, -1))
        side, up = basis(unit(axis))

        def sample(t, u):
            a = math.tau * u
            normal = add(mul(side, math.cos(a)), mul(up, math.sin(a)))
            flute = math.sin(5 * a + phase + t * 1.2) + 0.35 * math.cos(11 * a - t * 5)
            width = (radius * (1 - t) ** 1.4 + end * t) * (1 + 0.15 * flute)
            point = add(add(origin, mul(axis, t)), add(mul(normal, width), mul(bend, math.sin(t * math.pi))))
            shade = 0.76 + 0.16 * flute
            return point, normal, (u * 2, t * 3), (shade, shade, shade)

        if self.distant:
            slender = radius < 0.10
            rows, sides = min(rows, 2 if slender else 5), min(sides, 5 if slender else 8)
        self.patch(rows, sides, sample, back=True)

    def blade(self, origin, direction, length, width, lift, tint, rows=7, ribs=4):
        forward = unit(direction)
        side, normal = basis(forward)
        if normal[1] < 0:
            side, normal = mul(side, -1), mul(normal, -1)

        def sample(t, u):
            signed = 2 * u - 1
            margin = 1 + 0.052 * math.sin(t * 41 + signed * 1.3) + 0.032 * math.sin(t * 77 - signed)
            width_at = width * max(0.018, math.sin(t * math.pi)) ** 0.84 * (1.07 - 0.28 * t) * margin
            wave = 0.085 * width_at * math.sin(t * math.tau * 3 + u * 4)
            crown = width_at * (0.23 * (1 - abs(signed)) + wave)
            arch = lift * math.sin(t * math.pi) - 0.48 * lift * t * t
            point = add(add(origin, mul(forward, length * t)),
                        add(mul(side, width_at * signed), mul(normal, arch + crown)))
            slope = (lift * math.pi * math.cos(t * math.pi) - 0.96 * lift * t) / length
            bent = unit(add(add(normal, mul(forward, -slope)), mul(side, signed * 0.27)))
            return point, bent, (u, t), tint

        # Keep each leaf and its UVs. Distant silhouettes still need the widest section and tip.
        self.patch(2 if self.distant else rows, 1 if self.distant else ribs, sample)


def broadleaf(rng, variant, distant=False):
    wood, leaves = Surface(distant), Surface(distant)
    height = (10.4, 12.6, 9.5)[variant]
    crown = (4.3, 5.2, 4.7)[variant]
    top = (0.6, height, -0.3)
    wood.tube((0, -0.35, 0), top, 0.56, 0.045, 25, 30, variant, (0.47, 0, 0.22))
    for i in range(7):
        a = i * 2.4
        wood.tube((0, 0.9, 0), (2.1 * math.cos(a), -0.18, 2.1 * math.sin(a)),
                  0.23, 0.018, 12, 12, a, (0, 0.32, 0))
    for branch in range(16):
        a = branch * 2.39996 + 0.29 * math.sin(branch * 3.78 + variant)
        t = branch / 16
        reach = crown * (1.12 - 0.50 * t) * rng.uniform(0.70, 1.05)
        joint = (0.36, height * (0.48 + 0.42 * t), 0.08)
        tip = (reach * math.cos(a), height * (0.77 + 0.26 * t), reach * math.sin(a))
        arm = add(tip, mul(joint, -1))
        wood.tube(joint, tip, 0.29 - t * 0.16, 0.021, 14, 14, a, (0, 0.25, 0))
        for twig in range(5):
            b = a + (twig % 2 * 2 - 1) * (0.52 + 0.11 * twig)
            anchor = add(joint, mul(arm, 0.48 + 0.12 * twig))
            end = add(anchor, ((1.38 - 0.12 * twig) * math.cos(b), 0.55 + rng.random() * 0.45,
                               (1.38 - 0.12 * twig) * math.sin(b)))
            wood.tube(anchor, end, 0.057, 0.009, 7, 7, b)
            for leaf in range(18):
                f = 0.30 + 0.70 * leaf / 17
                a_leaf = b + rng.uniform(-1.85, 1.85) + (leaf % 2 - 0.5) * 2
                pos = add(anchor, mul(add(end, mul(anchor, -1)), f))
                pos = add(pos, (rng.uniform(-0.15, 0.15), rng.uniform(-0.2, 0.2), rng.uniform(-0.15, 0.15)))
                light = rng.uniform(0.50, 1)
                leaves.blade(pos, (math.cos(a_leaf), rng.uniform(-0.5, 0.25), math.sin(a_leaf)),
                             rng.uniform(0.28, 0.76), rng.uniform(0.052, 0.16), rng.uniform(0.04, 0.15),
                             (light * rng.uniform(0.75, 1), light, light * 0.87))
    return wood, leaves


def pinnate(rng, variant, palm, distant=False):
    stem, leaves = Surface(distant), Surface(distant)
    height = (5.5 + variant * 0.65) if palm else 0.06
    spread = (3.3 + variant * 0.15) if palm else (1.04 + variant * 0.19)
    heart = (0.52, height, -0.17) if palm else (0, height, 0)
    if palm:
        stem.tube((0, -0.12, 0), heart, 0.24, 0.095, 42, 24, 2, (-0.33, 0, 0.22))
    for frond in range(15 if palm else 11):
        a = frond * 2.39996
        side = (math.cos(a), 0, math.sin(a))
        outward = spread * rng.uniform(0.73, 1.14)
        lift = spread * rng.uniform(0.34, 0.72)
        count = 23 if palm else 17

        def spine(t):
            return add(add(heart, mul(side, outward * t)), (0, lift * (2.65 * t - 2.53 * t * t), 0))

        if distant:
            for segment in range(6):
                t = segment / 6
                stem.tube(spine(t), spine((segment + 1) / 6),
                          (0.031 if palm else 0.010) * (1.05 - t), 0.002, 1, 3, a)
        last = heart
        for pair in range(count):
            t = (pair + 1) / count
            p = spine(t)
            if not distant:
                stem.tube(last, p, (0.031 if palm else 0.010) * (1.05 - t), 0.002, 2, 5, a)
            last = p
            for sign in (-1, 1):
                angle = a + sign * (1.24 - 0.65 * t)
                length = spread * (0.35 if palm else 0.26) * max(0.11, math.sin(math.pi * t ** 0.83))
                green = rng.uniform(0.58, 1)
                leaves.blade(p, (math.cos(angle), -0.55 if palm else -0.08, math.sin(angle)),
                             length, max(0.007, length * (0.115 if palm else 0.24)), length * 0.19,
                             (green * 0.93, green, green * 0.71), rows=7 if palm else 5)
    return stem, leaves


def understory(distant=False):
    """Low waxy leaves form a broad silhouette beneath the divided palm fronds."""
    mesh = Surface(distant)
    rng = random.Random(47817)
    for index in range(17):
        angle = index * 2.39996
        tier = index / 16
        horizontal = 1.0 - 0.63 * tier
        direction = (horizontal * math.cos(angle), 0.24 + 0.49 * tier, horizontal * math.sin(angle))
        origin = (0.07 * math.cos(angle), 0.03 + 0.20 * tier, 0.07 * math.sin(angle))
        shade = rng.uniform(0.66, 1.0)
        mesh.blade(origin, direction, rng.uniform(0.66, 1.09), rng.uniform(0.10, 0.17),
                   rng.uniform(0.09, 0.17), (shade * 0.79, shade, shade * 0.88), rows=14, ribs=8)
    return mesh


def deadfall():
    mesh = Surface()
    mesh.tube((0, 0.21, 0), (3.15, 0.15, 0.22), 0.28, 0.14, 24, 21, 0.6, (0, 0.18, 0.2))
    mesh.tube((1.0, 0.25, 0.22), (1.76, 0.78, 0.93), 0.10, 0.025, 12, 12, 1.1)
    mesh.tube((2.08, 0.16, 0.24), (2.65, 0.42, -0.61), 0.095, 0.014, 12, 12, 0.2)
    return mesh


def rock(variant, distant=False):
    stone = Surface()

    def sample(t, u):
        # Avoid coincident vertices at the ends of the nearly closed spheroid.
        theta, a = math.pi * (0.004 + 0.992 * t), math.tau * u
        x = math.sin(theta) * math.cos(a)
        y = math.cos(theta)
        z = math.sin(theta) * math.sin(a)
        n = math.sin(11 * x + 7 * y + variant) * math.cos(10 * z - 6 * y)
        broad = math.sin(4 * x + 2.5 * z - variant) + math.sin(5 * z + 3 * y)
        radius = 1 + 0.14 * broad + 0.036 * n + 0.018 * math.sin(37 * (x + z))
        normal = unit((x + 0.12 * n, 1.52 * y, z - 0.11 * n))
        moss = min(1, max(0, 1.5 * (y - 0.1) + 0.34 * broad + n * 0.28))
        shade = 0.67 + 0.18 * n
        color = (shade * (1 - 0.53 * moss), shade * (1 - 0.12 * moss), shade * (1 - 0.58 * moss))
        return (radius * 1.35 * x, 0.41 + radius * 0.61 * y, radius * z), normal, (u * 3, t * 2), color

    stone.patch(12 if distant else 64, 16 if distant else 90, sample, back=True)
    return stone


def ground(column, row):
    mesh = Surface()

    def sample(t, u):
        x, z = (column + u) * CELL, (row + t) * CELL
        h = terrain_height(x, z)
        normal = unit((h - terrain_height(x + 0.015, z), 0.015, h - terrain_height(x, z + 0.015)))
        grain = 0.045 * math.sin(x * 4 + z) * math.sin(z * 4 - x)
        trail_edge = abs(z - trail(x)) + 0.28 * math.sin(x * 1.2 + z)
        litter = min(1, max(0, (trail_edge - 1.1) / 1.25))
        color = (0.63 - litter * 0.28 + grain, 0.54 - litter * 0.17 + grain, 0.40 - litter * 0.19)
        return (u * CELL, h, t * CELL), normal, (x * 0.42, z * 0.42), color

    mesh.patch(24, 24, sample)
    return mesh


def forest_height(x, z):
    period = 4 * CELL
    x, z = math.tau * x / period, math.tau * z / period
    return 2.4 * math.sin(x) * math.cos(z) + 0.6 * math.cos(2 * x + z)


def forest_ground(column, row):
    mesh = Surface()

    def sample(t, u):
        x, z = (column + u) * CELL, (row + t) * CELL
        h = forest_height(x, z)
        normal = unit((h - forest_height(x + 0.015, z), 0.015, h - forest_height(x, z + 0.015)))
        shade = 0.73 + 0.14 * math.sin(x * 0.56) * math.cos(z * 0.62)
        return (u * CELL, h, t * CELL), normal, (x * 0.42, z * 0.42), (shade, shade, shade)

    mesh.patch(12, 12, sample)
    return mesh


def escarpment():
    """A limestone buttress with sloping bedding planes, broken ledges and recesses."""
    mesh, creepers = Surface(), Surface()
    rng = random.Random(1837)
    slabs = [rng.uniform(-0.15, 0.16) for _ in range(13)]

    def point(t, u):
        a = math.tau * u
        x, z = math.cos(a), math.sin(a)
        bedding = t * 9.4 + 0.19 * x - 0.41 * z + 0.16 * math.sin(3 * a + t * 4.7)
        seam = bedding - math.floor(bedding)
        panel = (u * len(slabs) + 0.14 * math.sin(t * 9 + a * 2)) % len(slabs)
        index = math.floor(panel)
        along = min(1, (panel - index) * 2.1)
        facing = slabs[index] * (1 - along) + slabs[(index + 1) % len(slabs)] * along
        ridge = 0.14 * math.sin(4 * a + t * 2.1) + 0.073 * math.cos(9 * a - t * 3) + facing
        cracks = 0.041 * math.sin(26 * a + t * 9) * math.cos(t * 47 + a * 4)
        strata = 0.42 + 0.58 * math.sin(a * 2.4 + math.floor(bedding) * 2.23) ** 2
        lip = strata * (0.12 * max(0, 1 - abs(seam - 0.20) * 2.8) - 0.062 * max(0, 1 - seam * 13))
        foot = 0.39 * math.exp(-t * 6.4)
        summit = math.sqrt(max(0.010, 1 - max(0, (t - 0.88) / 0.12) ** 2))
        radius = summit * (1.0 - 0.34 * t + ridge + cracks + lip + foot)
        height = 17 * t * (1 + 0.074 * math.sin(a * 2) + 0.044 * math.cos(a * 3 + 0.6))
        return (radius * 4.7 * x - t * 2.1, height - 0.9, radius * 3.8 * z + 0.9 * math.sin(t * 2.4))

    def sample(t, u):
        p = point(t, u)
        slope = add(point(min(1, t + 0.001), u), mul(point(max(0, t - 0.001), u), -1))
        tangent = add(point(t, u + 0.001), mul(point(t, u - 0.001), -1))
        normal = unit(cross(slope, tangent))
        damp = 0.5 + 0.5 * math.sin(p[0] * 1.8 + p[1] * 1.6) * math.cos(p[2] * 2.3 - p[1] * 0.64)
        moss = min(0.9, max(0, normal[1] * 0.72 + damp * 0.52 - 0.26))
        shade = 0.52 + 0.33 * (0.5 + 0.5 * math.sin(p[1] * 2.9 + p[2] * 0.16))
        color = (shade * (1 - 0.69 * moss), shade * (1 - 0.39 * moss), shade * (1 - 0.82 * moss))
        return p, normal, (u * 12, t * 8), color

    mesh.patch(135, 120, sample)
    # Irregular curtains follow the rock face and leave exposed limestone between them.
    for curtain in range(10):
        center = curtain / 10 + rng.uniform(-0.027, 0.027)
        for vine in range(rng.randint(8, 15)):
            azimuth = center + rng.uniform(-0.045, 0.045)
            highest = rng.uniform(0.56, 0.89)
            length = rng.uniform(0.16, 0.38)
            leaf_count = rng.randint(12, 21)
            for leaf in range(leaf_count):
                t = highest - length * leaf / leaf_count
                u = azimuth + 0.005 * math.sin(24 * t + vine)
                a = math.tau * u
                outward = (math.cos(a), 0.0, math.sin(a))
                origin = add(point(t, u), mul(outward, rng.uniform(0.05, 0.17)))
                flare = a + rng.uniform(-0.95, 0.95)
                tint = rng.uniform(0.58, 0.99)
                creepers.blade(origin, (math.cos(flare), rng.uniform(-0.78, 0.33), math.sin(flare)),
                               rng.uniform(0.11, 0.37), rng.uniform(0.04, 0.115), 0.035,
                               (tint * 0.82, tint, tint * 0.83), rows=5, ribs=3)
    return mesh, creepers


def periodic_noise(rng, nx, ny):
    values = [[rng.random() for _ in range(nx)] for _ in range(ny)]

    def sample(u, v):
        x, y = u * nx, v * ny
        ix, iy = math.floor(x), math.floor(y)
        tx, ty = x - ix, y - iy
        tx, ty = tx * tx * (3 - 2 * tx), ty * ty * (3 - 2 * ty)
        a, b = values[iy % ny], values[(iy + 1) % ny]
        left, right = ix % nx, (ix + 1) % nx
        return (a[left] * (1 - tx) + a[right] * tx) * (1 - ty) + (b[left] * (1 - tx) + b[right] * tx) * ty

    return sample


def texture(kind, variant, normal_map=False, cutout=False):
    width = 128
    pixels = bytearray()
    rng = random.Random(901 + variant * 7)
    macro = periodic_noise(rng, 6, 6)
    grain = periodic_noise(rng, 32, 24)
    grooves = periodic_noise(rng, 24, 5)

    def relief(u, v):
        if kind == 'bark':
            cracks = grooves(u + 0.045 * macro(u, v), v)
            return 0.53 * cracks ** 0.58 + 0.25 * macro(u, v) + 0.20 * grain(u, v)
        return 0.49 * macro(u, v) + 0.33 * grain(u, v) + 0.18 * grooves(u, v)

    def channel(value):
        return round(min(1, max(0, value)) * 255)

    for y in range(width):
        v = (y + 0.5) / width
        for x in range(width):
            u = (x + 0.5) / width
            fine = rng.uniform(-0.027, 0.027)
            if normal_map:
                step = 1 / width
                slope = (relief(u - step, v) - relief(u + step, v), relief(u, v - step) - relief(u, v + step), 0.65)
                pixels.extend(channel(n * 0.5 + 0.5) for n in unit(slope))
                pixels.append(255)
            elif kind == 'leaf':
                distance = abs(u - 0.5 - 0.015 * math.sin(v * 7))
                rib = math.exp(-distance * (75 + 40 * v))
                vein_phase = (v - 0.37 * distance - 0.20 * distance * distance) * 8.5
                veins = math.exp(-min(vein_phase % 1, -vein_phase % 1) * 74) * (1 - distance)
                mottling = 0.58 * macro(u, v) + 0.42 * grain(u, v)
                value = 0.76 + 0.21 * mottling + 0.085 * rib + fine
                thickness = min(1, 0.66 * rib + 0.48 * veins)
                transmission = (0.81 + 0.17 * mottling) * (1 - 0.74 * thickness)
                opacity = transmission
                if cutout:
                    # The leaf card is wider than its serrated alpha silhouette.
                    edge = 0.39 + 0.035 * math.sin(v * 18 * math.tau) - 0.055 * abs(2 * v - 1)
                    opacity = min(1, max(0, 0.5 + (edge - distance) * width))
                pixels.extend((channel(value * (0.89 + 0.12 * mottling)), channel(value),
                               channel(0.84 * value), channel(opacity)))
            else:
                value = 0.50 + 0.49 * relief(u, v) + fine
                warmth = macro(u, v) - 0.5
                pixels.extend((channel(value + 0.029 * warmth), channel(value), channel(value - 0.052 * warmth), 255))
    return ktx2(width, pixels, srgb=not normal_map)


def ktx2(width, pixels, srgb=True):
    """Store the full RGBA8 chain with independently addressable mip ranges."""
    levels = [pixels]
    side = width
    while side > 1:
        smaller = bytearray()
        for row in range(0, side, 2):
            for column in range(0, side, 2):
                first = (row * side + column) * 4
                taps = (first, first + 4, first + side * 4, first + side * 4 + 4)
                for channel in range(4):
                    if srgb and channel < 3:
                        # Average color in approximately linear light; mask alpha is already linear.
                        value = math.sqrt(sum(pixels[j + channel] ** 2 for j in taps) / 4)
                    else:
                        value = sum(pixels[j + channel] for j in taps) / 4
                    smaller.append(round(value))
        levels.append(smaller)
        pixels = smaller
        side //= 2

    descriptor_size = 24 + 4 * 16
    descriptor = struct.pack('<7I', 4 + descriptor_size, 0, descriptor_size << 16 | 2, (0x00020101 if srgb else 0x00010101), 0, 4, 0)
    for index, channel in enumerate((0, 1, 2, 0x1F if srgb else 0x0F)):
        descriptor += struct.pack('<4I', index * 8 | 7 << 16 | channel << 24, 0, 0, 255)
    index_end = 80 + 24 * len(levels)
    magic = b'\xabKTX 20\xbb\r\n\x1a\n'
    header = struct.pack('<12s13I2Q', magic, 43 if srgb else 37, 1, width, width, 0, 0, 1, len(levels), 0,
                         index_end, len(descriptor), 0, 0, 0, 0)
    cursor = index_end + len(descriptor)
    index = []
    for level in reversed(levels):
        index.append(struct.pack('<3Q', cursor, len(level), len(level)))
        cursor += len(level)
    return b''.join([header, *reversed(index), descriptor, *reversed(levels)])


class Catalog:
    def __init__(self):
        self.data = bytearray()
        self.doc = {'asset': {'version': '2.0', 'generator': 'Prism Jungle Fixture'}, 'scene': 0,
                    'scenes': [{'nodes': []}], 'nodes': [], 'meshes': [], 'materials': [],
                    'extensionsUsed': [],
                    'images': [], 'textures': [], 'bufferViews': [], 'accessors': []}

    def view(self, data):
        self.data.extend(b'\0' * (-len(self.data) % 4))
        views = self.doc['bufferViews']
        views.append({'buffer': 0, 'byteOffset': len(self.data), 'byteLength': len(data)})
        self.data.extend(data)
        return len(views) - 1

    def accessor(self, values, shape, component=5126, bounds=False, normalized=False):
        fmt = {5121: 'B', 5125: 'I', 5126: 'f'}[component]
        if component == 5121:
            data, count = values, len(values) // 4
        elif shape == 'SCALAR':
            data, count = struct.pack(f'<{len(values)}{fmt}', *values), len(values)
        else:
            width = len(values[0])
            data = b''.join(struct.pack(f'<{width}{fmt}', *v) for v in values)
            count = len(values)
        info = {'bufferView': self.view(data), 'componentType': component, 'count': count, 'type': shape}
        if bounds:
            axes = tuple(zip(*values))
            info.update(min=[min(axis) for axis in axes], max=[max(axis) for axis in axes])
        if normalized:
            info['normalized'] = True
        accessors = self.doc['accessors']
        accessors.append(info)
        return len(accessors) - 1

    def image_texture(self, pixels):
        images = self.doc['images']
        textures = self.doc['textures']
        images.append({'mimeType': 'image/ktx2', 'bufferView': self.view(pixels)})
        textures.append({'source': len(images) - 1})
        return {'index': len(textures) - 1}

    def material(self, name, kind, color, variant, *, transmission=0, roughness=0.86, cutout=False):
        base = self.image_texture(texture(kind, variant, cutout=cutout))
        leaf = kind == 'leaf'
        pbr = {'baseColorFactor': [*color, 1], 'baseColorTexture': base,
               'metallicFactor': 0, 'roughnessFactor': roughness}
        material = {'name': name, 'pbrMetallicRoughness': pbr, 'doubleSided': leaf}
        if cutout:
            material.update(alphaMode='MASK', alphaCutoff=0.5)
        if not leaf:
            normal = self.image_texture(texture(kind, variant, normal_map=True))
            material['normalTexture'] = {**normal, 'scale': 0.75 if kind == 'bark' else 0.52}
        if transmission:
            extension = 'KHR_materials_diffuse_transmission'
            directional_extension = 'PRISM_diffuse_transmission'
            for key in (extension, directional_extension):
                if key not in self.doc['extensionsUsed']:
                    self.doc['extensionsUsed'].append(key)
            # The RGB describes leaf pigment; alpha attenuates transmission at the veins.
            transmitted = [min(1.0, value * scale) for value, scale in zip(color, (1.38, 1.24, 0.67))]
            transmitted_texture = self.image_texture(texture(kind, variant)) if cutout else base
            material['extensions'] = {extension: {'diffuseTransmissionFactor': transmission,
                                                 'diffuseTransmissionTexture': transmitted_texture,
                                                 'diffuseTransmissionColorFactor': transmitted,
                                                 'diffuseTransmissionColorTexture': base},
                                      directional_extension: {'directionality': 0.78}}
        self.doc['materials'].append(material)
        return len(self.doc['materials']) - 1

    def mesh(self, name, surfaces, wind=None):
        primitives = []
        for surface, material in surfaces:
            attributes = {'POSITION': self.accessor(surface.positions, 'VEC3', bounds=True),
                          'NORMAL': self.accessor(surface.normals, 'VEC3'),
                          'TEXCOORD_0': self.accessor(surface.uv, 'VEC2'),
                          'COLOR_0': self.accessor(surface.colors, 'VEC4', 5121, normalized=True)}
            primitives.append({'attributes': attributes, 'indices': self.accessor(surface.indices, 'SCALAR', 5125),
                               'material': material})
        mesh = {'name': name, 'primitives': primitives}
        if wind:
            extension = 'PRISM_mesh_wind'
            if extension not in self.doc['extensionsUsed']:
                self.doc['extensionsUsed'].append(extension)
            mesh['extensions'] = {extension: {'branchBend': wind[0], 'leafFlutter': wind[1]}}
        self.doc['meshes'].append(mesh)
        self.doc['nodes'].append({'name': name, 'mesh': len(self.doc['meshes']) - 1})

    def save(self, output):
        self.data.extend(b'\0' * (-len(self.data) % 4))
        self.doc['buffers'] = [{'byteLength': len(self.data)}]
        # The catalog has no authored instances. The world pack supplies all cell-local placements.
        encoded = json.dumps(self.doc, separators=(',', ':')).encode('utf-8')
        encoded += b' ' * (-len(encoded) % 4)
        with output.open('wb') as stream:
            stream.write(struct.pack('<4sII', b'glTF', 2, 28 + len(encoded) + len(self.data)))
            stream.write(struct.pack('<I4s', len(encoded), b'JSON'))
            stream.write(encoded)
            stream.write(struct.pack('<I4s', len(self.data), b'BIN\0'))
            stream.write(self.data)


def generate(output, *, forest=False, forest_lods=False, masked_crown=False):
    catalog = Catalog()
    ground_materials = []
    distant = []
    for variant, name in enumerate(('Emerald', 'Lime', 'Wetland')):
        rng = random.Random(73691 + variant * 1291)
        bark = catalog.material(f'{name} bark', 'bark', (0.24, 0.20, 0.143), variant)
        palm_bark = catalog.material(f'{name} palm stem', 'bark', (0.26, 0.225, 0.171), variant + 3)
        canopy_tint = [(0.16, 0.29, 0.074), (0.22, 0.34, 0.094), (0.112, 0.265, 0.103)][variant]
        canopy = catalog.material(f'{name} canopy', 'leaf', canopy_tint, variant, transmission=0.40,
                                  roughness=0.49, cutout=masked_crown and variant == 0)
        palm_leaf = catalog.material(f'{name} palm leaves', 'leaf', (0.16, 0.30, 0.081), variant + 3, transmission=0.51, roughness=0.47)
        fern_leaf = catalog.material(f'{name} fern leaves', 'leaf', (0.19, 0.32, 0.082), variant + 6, transmission=0.50, roughness=0.58)
        stone = catalog.material(f'{name} stone', 'rock', (0.29, 0.287, 0.24), variant)
        ground_materials.append(catalog.material(f'{name} litter', 'soil', (0.32, 0.275, 0.211), variant))
        def remember(species, factory, materials, wind, **options):
            if forest_lods:
                distant_rng = random.Random()
                distant_rng.setstate(rng.getstate())
                geometry = factory(distant_rng, variant, distant=True, **options)
                distant.append((f'{name} {species}', list(zip(geometry, materials)), wind))

        remember('broadleaf', broadleaf, (bark, canopy), (0.52, 0.035))
        wood, leaves = broadleaf(rng, variant)
        catalog.mesh(f'{name} broadleaf', [(wood, bark), (leaves, canopy)], wind=(0.52, 0.035))
        remember('pinnate palm', pinnate, (palm_bark, palm_leaf), (0.37, 0.042), palm=True)
        stem, leaves = pinnate(rng, variant, palm=True)
        catalog.mesh(f'{name} palm', [(stem, palm_bark), (leaves, palm_leaf)], wind=(0.37, 0.042))
        remember('pinnate', pinnate, (fern_leaf, fern_leaf), (0.16, 0.026), palm=False)
        stem, leaves = pinnate(rng, variant, palm=False)
        catalog.mesh(f'{name} fern', [(stem, fern_leaf), (leaves, fern_leaf)], wind=(0.16, 0.026))
        catalog.mesh(f'{name} mossy rock', [(rock(variant), stone)])
        if forest_lods:
            distant.append((f'{name} mossy rock', [(rock(variant, distant=True), stone)], None))
    limestone = catalog.material('Layered limestone', 'rock', (0.49, 0.465, 0.405), 21, roughness=0.91)
    ivy = catalog.material('Limestone creepers', 'leaf', (0.115, 0.245, 0.067), 22,
                           transmission=0.46, roughness=0.54)
    cliff, creepers = escarpment()
    catalog.mesh('Karst buttress', [(cliff, limestone)])
    catalog.mesh('Karst creepers', [(creepers, ivy)])
    waxy = catalog.material('Waxy understory', 'leaf', (0.112, 0.234, 0.092), 25,
                            transmission=0.36, roughness=0.35)
    bark = catalog.material('Weathered deadfall', 'bark', (0.35, 0.28, 0.194), 28, roughness=0.95)
    catalog.mesh('Broad understory rosette', [(understory(), waxy)], wind=(0.18, 0.034))
    catalog.mesh('Deadfall', [(deadfall(), bark)])
    if forest:
        for column in range(4):
            for row in range(4):
                catalog.mesh(f'Forest floor {column},{row}', [(forest_ground(column, row), ground_materials[0])])
        if forest_lods:
            distant.append(('Broad understory rosette', [(understory(distant=True), waxy)], (0.18, 0.034)))
            for name, surfaces, wind in distant:
                catalog.mesh(f'{name} distant geometry', surfaces, wind)
    else:
        for column in range(COLUMNS):
            for row in ROWS:
                catalog.mesh(f'Ground {column},{row}', [(ground(column, row), ground_materials[column // ZONES])])
    catalog.save(output)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('output', type=Path, help='Catalog GLB to generate')
    parser.add_argument('--masked-crown', action='store_true', help='Give the Emerald crown alpha-tested foliage')
    args = parser.parse_args()
    generate(args.output, masked_crown=args.masked_crown)
