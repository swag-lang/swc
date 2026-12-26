#!/usr/bin/env python3
"""Generate and validate the same procedural masonry in several resolutions."""

import argparse
import hashlib
import json
import math
import os
from pathlib import Path
import sys
import time

import numpy as np

SIZES = (100_000, 1_000_000, 5_000_000, 10_000_000)
SEED = 132947
SPRING = 4.85
RADIUS = 2.95
OUTER = 4.65


def blocks():
    rng = np.random.default_rng(SEED)
    for side in (-1, 1):
        for row in range(5):
            joint = 3.80 + rng.uniform(-0.2, 0.2)
            for lo, hi in ((2.91, joint - 0.019), (joint + 0.019, 4.72)):
                x = sorted((side * lo, side * hi))
                y = (row * 0.97 + 0.019, (row + 1) * 0.97 - 0.019)
                depth = rng.uniform(0.84, 1.18)
                shift = rng.uniform(-0.19, 0.19)
                bounds = np.array((x, y, (shift - depth, shift + depth)))
                yield False, bounds, np.ptp(bounds, axis=1), rng.uniform(0, 30, 8)
    joints = np.linspace(0, math.pi, 16)
    joints[1:-1] += rng.uniform(-0.038, 0.038, len(joints) - 2)
    for lo, hi in zip(joints[:-1], joints[1:]):
        depth = rng.uniform(0.86, 1.22)
        shift = rng.uniform(-0.19, 0.19)
        radial = (RADIUS + rng.uniform(-0.17, 0.15), OUTER + rng.uniform(-0.25, 0.25))
        bounds = np.array(((hi - 0.005, lo + 0.005), radial, (shift - depth, shift + depth)))
        length = abs(np.diff(bounds, axis=1)[:, 0])
        length[0] *= sum(radial) / 2
        yield True, bounds, length, rng.uniform(0, 30, 8)


def stone(q, block):
    arch, bounds, lengths, phase = block
    # Round and chip the solid inward, leaving physical mortar joints between stones.
    # The same 3D field is evaluated at the endpoints of every UV chart.
    x, y, z = (q * lengths).T
    sx = np.sin(2.9 * x + 1.6 * z + phase[0])
    sy = np.cos(3.0 * y - 2.3 * z + phase[1])
    chip = (0.5 + 0.5 * np.sin(3.2 * x - 2.8 * y + 1.4 * z + phase[5])) ** 5
    rounded = np.array((0.17, 0.19, 0.23)) * (0.62 + 0.40 * sx * sy + 0.85 * chip)[:, None]
    local = q * lengths
    core = np.clip(local, rounded, lengths - rounded)
    delta = (local - core) / rounded
    shell = core + (local - core) / np.maximum(1, np.linalg.norm(delta, axis=1))[:, None]
    weathered = shell.copy()
    for axis, (u, v) in enumerate(((y, z), (z, x), (x, y))):
        # Two wandering fractures, broad erosion, and finer pits and grain.
        crack = np.abs(np.sin(4.6 * u - 2.7 * v + 0.33 * np.sin(9 * v) + phase[axis]))
        branch = np.abs(np.sin(12.1 * v + 2.4 * u + 0.5 * np.sin(11 * u) + phase[axis + 3]))
        gate = (0.5 + 0.5 * np.sin(4.8 * v - 1.2 * u + phase[6])) ** 2
        wear = 0.034 + 0.025 * sx * sy + 0.018 * np.sin(10.2 * u + phase[axis]) * np.sin(13.9 * v)
        wear += 0.095 * np.exp(-22 * crack) * gate + 0.024 * np.exp(-16 * branch) * (1 - gate)
        wear += 0.009 * np.sin(37 * u + 16 * v) * np.sin(31 * v - 13 * u + phase[7])
        wear += 0.0035 * np.sin(115 * u - 79 * v) * np.cos(103 * v - 59 * u)
        wear += 0.0011 * np.sin(281 * u - 251 * v) * np.cos(316 * v - 179 * u)
        wear += 0.0004 * np.sin(621 * u + 431 * v) * np.sin(510 * v - 367 * u)
        side = 2 * q[:, axis] - 1
        weathered[:, axis] -= np.maximum(wear, 0.001) * side**7
    p = bounds[:, 0] + weathered / lengths * (bounds[:, 1] - bounds[:, 0])
    if arch:
        angle, radius = p[:, 0].copy(), p[:, 1].copy()
        p[:, 0] = radius * np.cos(angle)
        p[:, 1] = SPRING + radius * np.sin(angle)
    return p.astype('<f4')


def tessellation(size, masonry):
    lengths = np.array([block[2] for block in masonry])
    areas = np.sum(lengths * np.roll(lengths, -1, axis=1), axis=1)
    # Allocation in pairs preserves closed triangular meshes and makes the total exact.
    edges = np.rint(np.r_[0, np.cumsum(areas) / sum(areas)] * (size // 2)).astype(int)
    return 2 * np.diff(edges)


def charts(quota, block, block_id, block_count):
    lengths = block[2]
    area = np.dot(lengths, np.roll(lengths, -1))
    divisions = np.maximum(1, (lengths * math.sqrt(quota / (4 * area))).astype(int))
    base = 4 * int(np.dot(divisions, np.roll(divisions, -1)))
    extra = (quota - base) // 2
    tile_count = math.ceil(math.sqrt(block_count * 6))
    offset = 0
    for axis in range(3):
        u, v = (axis + 1) % 3, (axis + 2) % 3
        nu, nv = divisions[u], divisions[v]
        linear = np.arange((nu + 1) * (nv + 1), dtype=np.int64)
        grid = np.empty((len(linear), 3), dtype=np.int64)
        grid[:, u], grid[:, v] = linear % (nu + 1), linear // (nu + 1)
        cells = linear[(grid[:, u] < nu) & (grid[:, v] < nv)]
        a, b = cells, cells + 1
        c, d = cells + nu + 1, cells + nu + 2
        indices = np.empty((len(cells) * 2, 3), dtype=np.int64)
        flip = ((cells // (nu + 1) + cells % (nu + 1)) % 2).astype(bool)
        indices[::2] = np.stack((a, b, np.where(flip, c, d)), axis=1)
        indices[1::2] = np.stack((np.where(flip, b, a), d, c), axis=1)
        for side in (0, 1):
            grid[:, axis] = side * divisions[axis]
            q = grid / divisions
            # Continuous nonuniform sampling, shared by adjacent charts.
            q += 0.080 * np.sin(2 * np.pi * q) * np.sin(np.pi * q)
            weld = np.ravel_multi_index(grid.T, tuple(divisions + 1))
            faces = indices.copy() if side else indices[:, ::-1].copy()
            start = round(offset * extra / base)
            offset += len(faces)
            count = round(offset * extra / base) - start
            if count:
                selected = (np.arange(count, dtype=np.int64) * len(faces) // count)
                split = faces[selected].copy()
                center = np.arange(len(q), len(q) + count)
                q = np.concatenate((q, q[split].mean(axis=1)))
                weld = np.concatenate((weld, np.prod(divisions + 1) + np.arange(start, start + count)))
                faces[selected, 2] = center
                faces = np.concatenate((faces, np.stack((split[:, 1], split[:, 2], center), axis=1),
                                        np.stack((split[:, 2], split[:, 0], center), axis=1)))
            positions = stone(q, block)
            uv = q[:, (u, v)].copy()
            if not side:
                uv[:, 0] = 1 - uv[:, 0]
            tile = block_id * 6 + axis * 2 + side
            # UV0 is a padded atlas of stone faces. UV1 has a different layout for baking.
            uv0 = (0.035 + 0.93 * uv + (tile % tile_count, tile // tile_count)) / tile_count
            tile1 = block_count * 6 - 1 - tile
            uv1 = (0.06 + 0.88 * uv[:, ::-1] + (tile1 % tile_count, tile1 // tile_count)) / tile_count
            shade = 0.64 + 0.12 * np.sin(17 * q[:, 0] + 11 * q[:, 1] + 8 * q[:, 2] + block[3][0])
            color = shade[:, None] * (1, 0.89, 0.74)
            yield positions, faces, weld, uv0.astype('<f4'), uv1.astype('<f4'), color.astype('<f4')


def require(condition, message):
    if not condition:
        raise ValueError(message)


def validate_block(positions, faces, weld_ids, uv):
    require(faces.min() >= 0 and faces.max() < len(positions), 'index outside POSITION')
    require(np.isfinite(positions).all() and np.isfinite(uv).all(), 'non-finite vertex data')
    require(np.all((uv >= 0) & (uv <= 1)), 'UV outside atlas')
    _, first, weld, multiplicity = np.unique(weld_ids, return_index=True, return_inverse=True, return_counts=True)
    require(np.array_equal(positions[first][weld], positions), 'physical gap at UV seam')
    require(len(np.unique(positions[first], axis=0)) == len(first), 'unexpected coincident welded position')
    duplicated = multiplicity[weld] > 1
    uv_pos = np.column_stack((weld[duplicated], uv[duplicated]))
    require(len(np.unique(uv_pos, axis=0)) == len(uv_pos), 'duplicate UV on welded seam')
    welded_faces = weld[faces]
    canonical = np.sort(welded_faces, axis=1)
    require(np.all(canonical[:, :-1] != canonical[:, 1:]), 'triangle with repeated index')
    require(len(np.unique(canonical, axis=0)) == len(faces), 'duplicate triangle')
    corners = positions[faces].astype(np.float64)
    cross = np.cross(corners[:, 1] - corners[:, 0], corners[:, 2] - corners[:, 0])
    area2 = np.linalg.norm(cross, axis=1)
    require(np.all(area2 > 1e-12), 'zero-area triangle')
    origin = positions.mean(axis=0, dtype=np.float64)
    volume = float(np.einsum('ij,ij->', corners[:, 0] - origin, cross) / 6)
    require(volume > 0, 'inward or empty stone')
    a = welded_faces.ravel().astype(np.uint64)
    b = np.roll(welded_faces, -1, axis=1).ravel().astype(np.uint64)
    directed = ((np.minimum(a, b) * len(first) + np.maximum(a, b)) << 1) | (a < b)
    directed.sort()
    require(np.array_equal(directed[::2] | 1, directed[1::2]) and np.all(directed[::2] % 2 == 0),
            'open, non-manifold or inconsistently oriented edge')
    require(np.all(directed[1:-1:2] != directed[3::2]), 'non-manifold edge')
    return weld, dict(welded_vertices=len(first), seam_vertices=int(np.count_nonzero(multiplicity > 1)),
                extra_seam_vertices=len(positions) - len(first), surface_area_m2=float(area2.sum() / 2),
                volume_m3=volume, minimum_triangle_area_m2=float(area2.min() / 2))


def clock():
    return np.array((time.perf_counter(), time.process_time()))


def generate(size, extended):
    masonry = list(blocks())
    data = {key: [] for key in ('POSITION', 'NORMAL', 'TEXCOORD_0', 'indices')}
    if extended:
        data.update(TEXCOORD_1=[], COLOR_0=[])
    validation = []
    validation_time = np.zeros(2)
    vertex_offset = 0
    for block_id, (quota, block) in enumerate(zip(tessellation(size, masonry), masonry)):
        position_parts, faces_parts, weld_parts, uv_parts, uv1_parts, color_parts = [], [], [], [], [], []
        offset = 0
        for p, f, weld, uv, uv1, color in charts(int(quota), block, block_id, len(masonry)):
            position_parts.append(p)
            faces_parts.append(f + offset)
            weld_parts.append(weld)
            uv_parts.append(uv)
            if extended:
                uv1_parts.append(uv1)
                color_parts.append(color)
            offset += len(p)
        p, faces, weld, uv = map(np.concatenate, (position_parts, faces_parts, weld_parts, uv_parts))
        before_validation = clock()
        weld, topology = validate_block(p, faces, weld, uv)
        validation.append(topology)
        validation_time += clock() - before_validation
        fp = p[faces]
        cross = np.cross(fp[:, 1] - fp[:, 0], fp[:, 2] - fp[:, 0])
        normal = np.zeros((topology['welded_vertices'], 3), dtype='<f4')
        for corner in faces.T:
            np.add.at(normal, weld[corner], cross)
        norm = np.linalg.norm(normal, axis=1)
        require(np.isfinite(norm).all() and np.all(norm > 0), 'invalid generated normal')
        normal /= norm[:, None]
        data['POSITION'].append(p)
        data['NORMAL'].append(normal[weld])
        data['TEXCOORD_0'].append(uv)
        data['indices'].append((faces + vertex_offset).astype('<u4').ravel())
        if extended:
            data['TEXCOORD_1'].append(np.concatenate(uv1_parts))
            data['COLOR_0'].append(np.concatenate(color_parts))
        vertex_offset += len(p)
    require(sum(len(x) for x in data['indices']) == size * 3, 'incorrect triangle count')
    stats = {key: sum(v[key] for v in validation) for key in validation[0] if not key.startswith('minimum')}
    stats['minimum_triangle_area_m2'] = min(v['minimum_triangle_area_m2'] for v in validation)
    return data, stats, validation_time


def sha256(path):
    with path.open('rb') as stream:
        return hashlib.file_digest(stream, 'sha256').hexdigest()


def write_gltf(out, data):
    binary = out.with_suffix('.bin')
    views, accessors, attributes = [], [], {}
    with binary.open('xb') as stream:
        for key, parts in data.items():
            first = parts[0]
            accessor = len(views)
            is_index = key == 'indices'
            offset = stream.tell()
            for part in parts:
                stream.write(memoryview(part).cast('B'))
            views.append(dict(buffer=0, byteOffset=offset, byteLength=stream.tell() - offset,
                              target=34963 if is_index else 34962))
            accessors.append(dict(bufferView=accessor, componentType=5125 if is_index else 5126,
                                  count=sum(len(part) for part in parts),
                                  type='SCALAR' if is_index else f'VEC{first.shape[1]}'))
            if key == 'POSITION':
                accessors[-1]['min'] = np.min([p.min(axis=0) for p in parts], axis=0).tolist()
                accessors[-1]['max'] = np.max([p.max(axis=0) for p in parts], axis=0).tolist()
            if not is_index:
                attributes[key] = accessor
            else:
                indices = accessor
        stream.flush()
        os.fsync(stream.fileno())
    document = dict(asset=dict(version='2.0', generator='Prism benchmark procedural masonry'), scene=0,
                    scenes=[dict(nodes=[0])], nodes=[dict(mesh=0, name='Ruined stone arch')],
                    materials=[dict(name='Limestone', alphaMode='OPAQUE',
                                    pbrMetallicRoughness=dict(baseColorFactor=[0.58, 0.51, 0.43, 1],
                                                              roughnessFactor=0.93, metallicFactor=0))],
                    meshes=[dict(primitives=[dict(attributes=attributes, indices=indices, mode=4, material=0)])],
                    buffers=[dict(uri=binary.name, byteLength=binary.stat().st_size)],
                    bufferViews=views, accessors=accessors)
    with out.open('x', encoding='utf-8', newline='\n') as stream:
        stream.write(json.dumps(document, indent=2) + '\n')
        stream.flush()
        os.fsync(stream.fileno())
    return binary, accessors[attributes['POSITION']]


def peak_rss_kib():
    if sys.platform != 'win32':
        import resource

        peak = resource.getrusage(resource.RUSAGE_SELF).ru_maxrss
        return peak // 1024 if sys.platform == 'darwin' else peak

    from ctypes import Structure, WinDLL, byref, c_size_t, sizeof, wintypes

    class ProcessMemoryCounters(Structure):
        _fields_ = [('size', wintypes.DWORD), ('faults', wintypes.DWORD)] + [
            (name, c_size_t) for name in ('peak_working_set', 'working_set', 'peak_paged_pool', 'paged_pool',
                                         'peak_nonpaged_pool', 'nonpaged_pool', 'pagefile', 'peak_pagefile')]

    kernel = WinDLL('kernel32', use_last_error=True)
    kernel.GetCurrentProcess.restype = wintypes.HANDLE
    memory = ProcessMemoryCounters()
    memory.size = sizeof(memory)
    query = WinDLL('psapi', use_last_error=True).GetProcessMemoryInfo
    query.argtypes = (wintypes.HANDLE, wintypes.LPVOID, wintypes.DWORD)
    if not query(kernel.GetCurrentProcess(), byref(memory), memory.size):
        raise OSError('GetProcessMemoryInfo failed')
    return memory.peak_working_set // 1024


def geometry_sha256(data):
    digest = hashlib.sha256()
    for key in ('POSITION', 'indices'):
        for part in data[key]:
            digest.update(memoryview(part).cast('B'))
    return digest.hexdigest()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('output', type=Path, help='local artifact directory')
    parser.add_argument('--triangles', type=int, choices=SIZES, default=SIZES[0])
    parser.add_argument('--extended', action='store_true', help='include TEXCOORD_1 and COLOR_0')
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    out = args.output / f"arch-{args.triangles}{'-extended' if args.extended else ''}.gltf"
    require(not out.exists() and not out.with_suffix('.bin').exists(), f'output already exists: {out}')
    start = clock()
    data, stats, validation = generate(args.triangles, args.extended)
    ready = clock()
    binary, position = write_gltf(out, data)
    end = clock()
    files = {path.name: dict(bytes=path.stat().st_size, sha256=sha256(path)) for path in (out, binary)}
    stages = {'generation': ready - start - validation, 'validation': validation, 'writes': end - ready}
    info = dict(seed=SEED, triangles=args.triangles, extended=args.extended, geometry_sha256=geometry_sha256(data),
                vertices=position['count'], bounds_m=[position['min'], position['max']], files=files,
                stages={stage: dict(zip(('wall_s', 'cpu_s'), values)) for stage, values in stages.items()},
                peak_rss_kib=peak_rss_kib(), **stats)
    out.with_suffix('.json').write_text(json.dumps(info, indent=2) + '\n', encoding='utf-8')
    print(json.dumps(info))


if __name__ == '__main__':
    main()
