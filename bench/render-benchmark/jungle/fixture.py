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
    def __init__(self):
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

        self.patch(rows, sides, sample, back=True)

    def blade(self, origin, direction, length, width, lift, tint, rows=7, ribs=4):
        forward = unit(direction)
        side, normal = basis(forward)
        if normal[1] < 0:
            side, normal = mul(side, -1), mul(normal, -1)

        def sample(t, u):
            signed = 2 * u - 1
            width_at = width * max(0.018, math.sin(t * math.pi)) ** 0.84 * (1.07 - 0.28 * t)
            wave = 0.085 * width_at * math.sin(t * math.tau * 3 + u * 4)
            crown = width_at * (0.25 * (1 - abs(signed)) + wave)
            arch = lift * math.sin(t * math.pi) - 0.48 * lift * t * t
            point = add(add(origin, mul(forward, length * t)),
                        add(mul(side, width_at * signed), mul(normal, arch + crown)))
            slope = (lift * math.pi * math.cos(t * math.pi) - 0.96 * lift * t) / length
            bent = unit(add(add(normal, mul(forward, -slope)), mul(side, signed * 0.27)))
            return point, bent, (u, t), tint

        self.patch(rows, ribs, sample)


def broadleaf(rng, variant):
    wood, leaves = Surface(), Surface()
    height = (10.4, 12.6, 9.5)[variant]
    crown = (4.3, 5.2, 4.7)[variant]
    top = (0.6, height, -0.3)
    wood.tube((0, -0.35, 0), top, 0.85, 0.07, 25, 30, variant, (0.47, 0, 0.22))
    for i in range(7):
        a = i * 2.4
        wood.tube((0, 1.4, 0), (2.1 * math.cos(a), -0.18, 2.1 * math.sin(a)),
                  0.34, 0.025, 12, 12, a, (0, 0.32, 0))
    for branch in range(16):
        a = branch * 2.39996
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
                             rng.uniform(0.46, 1.07), rng.uniform(0.11, 0.24), rng.uniform(0.06, 0.24),
                             (light * rng.uniform(0.75, 1), light, light * 0.87))
    return wood, leaves


def pinnate(rng, variant, palm):
    stem, leaves = Surface(), Surface()
    height = (5.5 + variant * 0.65) if palm else 0.06
    spread = (3.3 + variant * 0.15) if palm else (1.18 + variant * 0.12)
    heart = (0.52, height, -0.17) if palm else (0, height, 0)
    if palm:
        stem.tube((0, -0.12, 0), heart, 0.34, 0.16, 42, 24, 2, (-0.33, 0, 0.22))
    for frond in range(15 if palm else 11):
        a = frond * 2.39996
        side = (math.cos(a), 0, math.sin(a))
        outward = spread * rng.uniform(0.73, 1.14)
        lift = spread * rng.uniform(0.34, 0.72)
        count = 23 if palm else 17

        def spine(t):
            return add(add(heart, mul(side, outward * t)), (0, lift * (2.65 * t - 2.53 * t * t), 0))

        last = heart
        for pair in range(count):
            t = (pair + 1) / count
            p = spine(t)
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


def rock(variant):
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

    stone.patch(64, 90, sample, back=True)
    return stone


def ground(column, row):
    mesh = Surface()

    def sample(t, u):
        x, z = (column + u) * CELL, (row + t) * CELL
        h = terrain_height(x, z)
        normal = unit((h - terrain_height(x + 0.015, z), 0.015, h - terrain_height(x, z + 0.015)))
        grain = 0.06 * math.sin(x * 4 + z) * math.sin(z * 4 - x)
        trail_edge = abs(z - trail(x)) + 0.28 * math.sin(x * 1.2 + z)
        litter = min(1, max(0, (trail_edge - 1.1) / 1.25))
        color = (0.66 - litter * 0.30 + grain, 0.49 - litter * 0.05 + grain, 0.30 - litter * 0.13)
        return (u * CELL, h, t * CELL), normal, (x * 0.42, z * 0.42), color

    mesh.patch(24, 24, sample)
    return mesh


def texture(kind, variant):
    width = 128
    pixels = bytearray()
    rng = random.Random(901 + variant * 7)
    for y in range(width):
        v = y / width
        for x in range(width):
            u = x / width
            fine = rng.uniform(-0.045, 0.045)
            if kind == "leaf":
                vein = math.exp(-abs(u - 0.5) * 90)
                side = max(0, math.cos(math.tau * (v * 8 + abs(u - 0.5) * 1.9))) ** 14
                intensity = 0.70 + 0.25 * v + 0.19 * vein + 0.1 * side + fine
            elif kind == "bark":
                flute = math.sin(math.tau * (u * 12 + math.sin(v * math.tau) * 0.28))
                intensity = 0.72 + 0.16 * flute + 0.1 * math.sin(math.tau * v * 16) + fine
            else:
                coarse = math.sin(math.tau * (u * 7 + v * 3)) * math.cos(math.tau * (v * 9 - u))
                intensity = 0.81 + 0.13 * coarse + fine * 1.9
            value = round(min(1, max(0, intensity)) * 255)
            pixels.extend((value, value, value, 255))
    return ktx2(width, pixels)


def ktx2(width, pixels):
    """Store the full RGBA8 sRGB chain, with independently addressable mip ranges."""
    levels = [pixels]
    side = width
    while side > 1:
        smaller = bytearray()
        for row in range(0, side, 2):
            for column in range(0, side, 2):
                i = (row * side + column) * 4
                value = sum(pixels[j] for j in (i, i + 4, i + side * 4, i + side * 4 + 4)) // 4
                smaller.extend((value, value, value, 255))
        levels.append(smaller)
        pixels = smaller
        side //= 2

    descriptor_size = 24 + 4 * 16
    descriptor = struct.pack('<7I', 4 + descriptor_size, 0, descriptor_size << 16 | 2, 0x00020101, 0, 4, 0)
    for index, channel in enumerate((0, 1, 2, 0x1F)):
        descriptor += struct.pack('<4I', index * 8 | 7 << 16 | channel << 24, 0, 0, 255)
    index_end = 80 + 24 * len(levels)
    magic = b'\xabKTX 20\xbb\r\n\x1a\n'
    header = struct.pack('<12s13I2Q', magic, 43, 1, width, width, 0, 0, 1, len(levels), 0,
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

    def material(self, name, kind, color, variant, double=False):
        images = self.doc['images']
        textures = self.doc['textures']
        images.append({'mimeType': 'image/ktx2', 'bufferView': self.view(texture(kind, variant))})
        textures.append({'source': len(images) - 1})
        pbr = {'baseColorFactor': [*color, 1], 'baseColorTexture': {'index': len(textures) - 1},
               'metallicFactor': 0, 'roughnessFactor': 0.82 if double else 0.93}
        self.doc['materials'].append({'name': name, 'pbrMetallicRoughness': pbr, 'doubleSided': double})
        return len(self.doc['materials']) - 1

    def mesh(self, name, surfaces):
        primitives = []
        for surface, material in surfaces:
            attributes = {'POSITION': self.accessor(surface.positions, 'VEC3', bounds=True),
                          'NORMAL': self.accessor(surface.normals, 'VEC3'),
                          'TEXCOORD_0': self.accessor(surface.uv, 'VEC2'),
                          'COLOR_0': self.accessor(surface.colors, 'VEC4', 5121, normalized=True)}
            primitives.append({'attributes': attributes, 'indices': self.accessor(surface.indices, 'SCALAR', 5125),
                               'material': material})
        self.doc['meshes'].append({'name': name, 'primitives': primitives})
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


def generate(output):
    catalog = Catalog()
    ground_materials = []
    for variant, name in enumerate(('Emerald', 'Lime', 'Wetland')):
        rng = random.Random(73691 + variant * 1291)
        bark = catalog.material(f'{name} bark', 'bark', (0.33, 0.21, 0.126), variant)
        palm_bark = catalog.material(f'{name} palm stem', 'bark', (0.42, 0.31, 0.19), variant + 3)
        canopy_tint = [(0.23, 0.49, 0.09), (0.33, 0.48, 0.09), (0.14, 0.40, 0.115)][variant]
        canopy = catalog.material(f'{name} canopy', 'leaf', canopy_tint, variant, True)
        palm_leaf = catalog.material(f'{name} palm leaves', 'leaf', (0.31, 0.61, 0.13), variant + 3, True)
        fern_leaf = catalog.material(f'{name} fern leaves', 'leaf', (0.34, 0.64, 0.16), variant + 6, True)
        stone = catalog.material(f'{name} stone', 'rock', (0.37, 0.39, 0.28), variant)
        ground_materials.append(catalog.material(f'{name} litter', 'soil', (0.40, 0.30, 0.20), variant))
        wood, leaves = broadleaf(rng, variant)
        catalog.mesh(f'{name} broadleaf', [(wood, bark), (leaves, canopy)])
        stem, leaves = pinnate(rng, variant, palm=True)
        catalog.mesh(f'{name} palm', [(stem, palm_bark), (leaves, palm_leaf)])
        stem, leaves = pinnate(rng, variant, palm=False)
        catalog.mesh(f'{name} fern', [(stem, fern_leaf), (leaves, fern_leaf)])
        catalog.mesh(f'{name} mossy rock', [(rock(variant), stone)])
    for column in range(COLUMNS):
        for row in ROWS:
            catalog.mesh(f'Ground {column},{row}', [(ground(column, row), ground_materials[column // ZONES])])
    catalog.save(output)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('output', type=Path, help='Catalog GLB to generate')
    generate(parser.parse_args().output)
