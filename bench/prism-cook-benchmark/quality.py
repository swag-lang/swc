#!/usr/bin/env python3
"""Measure geometrical differences from an exported Prism cut and camera sweep."""

import argparse
import json
from pathlib import Path

import numpy as np
import open3d as o3d
from scipy.ndimage import binary_erosion

CAMERA_TARGET = (0, 4.65, 0)
CAMERA_DIRECTION = np.array((11, 6.5, 23), dtype=np.float64)
CAMERA_DIRECTION /= np.linalg.norm(CAMERA_DIRECTION)
CAMERA_FOV = 36.0


def require(condition, message):
    if not condition:
        raise ValueError(message)


def load_source(path):
    doc = json.loads(path.read_text(encoding='utf-8'))
    mesh, = doc['meshes']
    primitive, = mesh['primitives']
    buffer, = doc['buffers']
    require(primitive['mode'] == 4, 'expected a triangle primitive')
    binary = path.parent / buffer['uri']
    require(binary.stat().st_size == buffer['byteLength'], 'source buffer length mismatch')

    def map_accessor(index, dtype, width, component_type, accessor_type):
        accessor = doc['accessors'][index]
        view = doc['bufferViews'][accessor['bufferView']]
        require(view['buffer'] == 0 and 'byteStride' not in view and 'sparse' not in accessor and
                accessor['componentType'] == component_type and accessor['type'] == accessor_type,
                'unexpected source accessor layout')
        offset = view.get('byteOffset', 0) + accessor.get('byteOffset', 0)
        return np.memmap(binary, mode='r', dtype=dtype, offset=offset, shape=(accessor['count'], width))

    positions = map_accessor(primitive['attributes']['POSITION'], '<f4', 3, 5126, 'VEC3')
    triangles = map_accessor(primitive['indices'], '<u4', 1, 5125, 'SCALAR').reshape((-1, 3))
    return positions, triangles


def load_cut(path):
    with np.load(path, allow_pickle=False) as cut:
        positions = cut['positions']
        triangles = cut['triangles']
        clusters = cut['clusters']
    require(positions.dtype == np.float32 and positions.ndim == 2 and positions.shape[1] == 3 and
            len(positions) and np.isfinite(positions).all(), f'invalid cut positions in {path}')
    require(triangles.dtype == np.uint32 and triangles.ndim == 2 and triangles.shape[1] == 3 and
            len(triangles) and triangles.max() < len(positions), f'invalid cut indices in {path}')
    require(clusters.shape == (len(triangles),) and clusters.dtype == np.uint32,
            f'expected one cluster ID per triangle in {path}')
    return positions, triangles, clusters


def ray_scene(positions, triangles, threads):
    scene = o3d.t.geometry.RaycastingScene(nthreads=threads)
    t = o3d.core.Tensor
    # The source can be read-only memory-mapped. Tensor owns its own copy.
    scene.add_triangles(t(positions, dtype=o3d.core.Dtype.Float32), t(triangles, dtype=o3d.core.Dtype.UInt32))
    return scene


def triangle_crosses(positions, triangles):
    corners = positions[triangles].astype(np.float64)
    return np.cross(corners[:, 1] - corners[:, 0], corners[:, 2] - corners[:, 0])


def sample_surface(positions, triangles, count, rng):
    """Draw independent area-weighted points with a bounded scratch size."""
    areas = np.empty(len(triangles), dtype=np.float64)
    for start in range(0, len(triangles), 200_000):
        crosses = triangle_crosses(positions, triangles[start:start + 200_000])
        areas[start:start + len(crosses)] = np.linalg.norm(crosses, axis=1)
    np.cumsum(areas, out=areas)
    require(areas[-1] > 0, 'surface area is zero')
    ids = np.searchsorted(areas, rng.random(count) * areas[-1], side='right')
    corners = positions[triangles[ids]]
    s, t = rng.random((2, count))
    s = np.sqrt(s)
    return ((1 - s[:, None]) * corners[:, 0] + (s * (1 - t))[:, None] * corners[:, 1] +
            (s * t)[:, None] * corners[:, 2]).astype(np.float32)


def distribution(values):
    if len(values) == 0:
        return None
    p50, p95, p99 = np.quantile(values, (0.50, 0.95, 0.99))
    return dict(p50=float(p50), p95=float(p95), p99=float(p99), maximum=float(max(values)),
                rms=float(np.sqrt(np.mean(np.square(values, dtype=np.float64)))))


def distances(points, scene, threads):
    return distribution(scene.compute_distance(o3d.core.Tensor(points), nthreads=threads).numpy())


def cluster_edges(positions, triangles, clusters):
    # Exact position welding ignores UV and the per-cluster vertex storage layout.
    welded, indices = np.unique(positions, axis=0, return_inverse=True)
    triangles = indices[triangles].astype(np.uint64)
    zero_area = 0
    for start in range(0, len(triangles), 200_000):
        crosses = triangle_crosses(welded, triangles[start:start + 200_000])
        zero_area += int(np.count_nonzero(np.all(crosses == 0, axis=1)))
    i = triangles.ravel()
    j = np.roll(triangles, -1, axis=1).ravel()
    forward = i < j
    keys = np.minimum(i, j) * len(welded) + np.maximum(i, j)
    order = np.argsort(keys, kind='stable')
    keys = keys[order]
    starts = np.flatnonzero(np.r_[True, keys[1:] != keys[:-1]])
    groups = np.diff(np.r_[starts, len(keys)])
    pairs = starts[groups == 2]
    shared = pairs[clusters[order[pairs] // 3] != clusters[order[pairs + 1] // 3]]
    non_manifold = np.flatnonzero(groups > 2)
    cross_cluster = 0
    for group in non_manifold:
        start = starts[group]
        owners = clusters[order[start:start + groups[group]] // 3]
        cross_cluster += bool(np.any(owners != owners[0]))
    collapsed = np.count_nonzero(np.any(triangles == np.roll(triangles, -1, axis=1), axis=1))
    unpaired = keys[starts[groups == 1]]
    delta = welded[unpaired % len(welded)] - welded[unpaired // len(welded)]
    return dict(cluster_count=int(len(np.unique(clusters))), shared_cluster_edges=int(len(shared)),
                misoriented_shared_edges=int(np.count_nonzero(forward[order[shared]] == forward[order[shared + 1]])),
                non_manifold_edges=int(len(non_manifold)), non_manifold_cluster_edges=cross_cluster,
                collapsed_triangles=int(collapsed), zero_area_triangles=zero_area,
                unmatched_edges=int(len(unpaired)), unmatched_edge_length_m=float(np.linalg.norm(delta, axis=1).sum()))


def camera(distance, pixels):
    target = np.array(CAMERA_TARGET)
    eye = target + CAMERA_DIRECTION * distance
    ray = o3d.t.geometry.RaycastingScene.create_rays_pinhole
    return ray(fov_deg=CAMERA_FOV, center=target, eye=eye, up=(0, 1, 0), width_px=pixels, height_px=pixels)


def frame(scene, rays, threads):
    hit = scene.cast_rays(rays, nthreads=threads)
    # RaycastingScene returns a parameter, so scale by the direction norm for metres.
    depth = hit['t_hit'].numpy() * np.linalg.norm(rays.numpy()[..., 3:], axis=-1)
    return depth, hit['primitive_normals'].numpy()


def frame_metrics(reference, candidate):
    depth_ref, normals_ref = reference
    depth_cut, normals_cut = candidate
    ref, cut = np.isfinite(depth_ref), np.isfinite(depth_cut)
    common = ref & cut
    union = np.count_nonzero(ref | cut)
    interior = binary_erosion(ref, iterations=2)
    dots = np.einsum('ij,ij->i', normals_ref[common], normals_cut[common])
    area = np.count_nonzero(ref)
    return dict(reference_pixels=int(area), silhouette_iou=np.count_nonzero(common) / union if union else 1.0,
                silhouette_xor_pixels=int(np.count_nonzero(ref ^ cut)), missing_pixels=int(np.count_nonzero(ref & ~cut)),
                interior_missing_pixels=int(np.count_nonzero(interior & ~cut)),
                interior_missing_fraction=np.count_nonzero(interior & ~cut) / max(1, area),
                depth_delta_m=distribution(np.abs(depth_cut[common] - depth_ref[common])),
                normal_delta_deg=distribution(np.degrees(np.arccos(np.clip(dots, -1, 1)))))


def measure(source_path, manifest_path, count, pixels, threads):
    manifest = json.loads(manifest_path.read_text(encoding='utf-8'))
    cuts = {name: manifest_path.parent / path for name, path in manifest['cuts'].items()}
    approach = manifest['approach']
    motion_cuts = dict(cuts, **{name: manifest_path.parent / path
                               for name, path in manifest.get('approach_cuts', {}).items()})
    require(len(cuts) >= 2, 'export at least two hierarchy cuts')
    require(len(approach) >= 2, 'export at least two camera samples')
    distances_m = [row['distance_m'] for row in approach]
    require(all(np.isfinite(distances_m)) and all(a > b > 0 for a, b in zip(distances_m, distances_m[1:])),
            'camera distances must decrease and be positive')
    require(all(row['cut'] in motion_cuts for row in approach), 'approach references an unknown cut')
    src_p, src_f = load_source(source_path)
    source = ray_scene(src_p, src_f, threads)
    src_samples = sample_surface(src_p, src_f, count, np.random.default_rng(8143))
    fixed_ray = camera(25, pixels)
    source_fixed = frame(source, fixed_ray, threads)
    results = {}
    for name, path in cuts.items():
        p, f, clusters = load_cut(path)
        cut = ray_scene(p, f, threads)
        cut_samples = sample_surface(p, f, count, np.random.default_rng(8143))
        results[name] = dict(triangles=len(f), source_to_cut_m=distances(src_samples, cut, threads),
                             cut_to_source_m=distances(cut_samples, source, threads),
                             fixed_view=frame_metrics(source_fixed, frame(cut, fixed_ray, threads)),
                             edges=cluster_edges(p, f, clusters))
        del cut, p, f, clusters
    sweep = []
    previous_name = None
    previous_cut = None
    for row in approach:
        rays = camera(row['distance_m'], pixels)
        name = motion_cuts[row['cut']]
        if name != previous_name:
            p, f, _ = load_cut(name)
            cut = ray_scene(p, f, threads)
            del p, f, _
        else:
            cut = previous_cut
        current_frame = frame(cut, rays, threads)
        delta = frame_metrics(frame(source, rays, threads), current_frame)
        pop = None
        if previous_cut is not None and name != previous_name:
            # Render both selections at the new pose, isolating the cut transition.
            pop = frame_metrics(frame(previous_cut, rays, threads), current_frame)
        sweep.append(dict(**row, against_source=delta, transition_at_same_pose=pop))
        previous_name, previous_cut = name, cut
    return dict(source_triangles=len(src_f), samples_per_direction=count, seeds=[8143],
                camera=dict(target_m=CAMERA_TARGET, direction=CAMERA_DIRECTION.tolist(), horizontal_fov_deg=CAMERA_FOV,
                            square_pixels=pixels, fixed_distance_m=25), cuts=results, approach=sweep)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('source', type=Path)
    parser.add_argument('cuts', type=Path, help='JSON manifest of actual exported hierarchy cuts')
    parser.add_argument('output', type=Path)
    parser.add_argument('--samples', type=int, default=65_536)
    parser.add_argument('--pixels', type=int, default=768)
    parser.add_argument('--threads', type=int, default=1)
    args = parser.parse_args()
    require(args.samples > 0 and args.pixels >= 64 and args.threads > 0, 'invalid measurement settings')
    measured = measure(args.source, args.cuts, args.samples, args.pixels, args.threads)
    with args.output.open('x', encoding='utf-8') as stream:
        json.dump(measured, stream, indent=2, allow_nan=False)
        stream.write('\n')


if __name__ == '__main__':
    main()
