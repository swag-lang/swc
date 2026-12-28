#!/usr/bin/env python3
"""Bake the scattered canopy into a streamable hierarchy and compare its full and adaptive cuts."""

import argparse
import json
import math
import os
from pathlib import Path
import struct
import sys

import fixture
from run import digest, distribution, execute, profile, records


FINEST_LEVEL = 2
COARSEST_LEVEL = 5
GRID = 16
STEP = (fixture.CELL << FINEST_LEVEL) / GRID
ATLAS_SIZE = 256
ATLAS_BORDER = 4
VIEWS = ('approach', 'panorama', 'horizon')
IMPOSTOR_STOPS = ('canopy', 'impostors', 'geometry', 'impostors-return', 'canopy-return')
CROWN = struct.Struct('<4fI')
SPECIES = ((11.9, 5.3), (6.6, 3.8), (14.2, 6.3), (7.4, 4.0), (10.9, 5.8), (8.2, 4.25))
PALETTE = ((0.22, 0.41, 0.13), (0.32, 0.43, 0.16), (0.18, 0.38, 0.12),
           (0.27, 0.42, 0.14), (0.16, 0.36, 0.15), (0.25, 0.39, 0.15))


def raster_canopy(path, side):
    """Project each actual crown onto the common world grid as an ellipsoidal height stamp."""
    edge = int(side * fixture.CELL / STEP)
    width = edge + 1
    half = side * fixture.CELL * 0.5
    elevations = [fixture.forest_height(x * STEP - half, z * STEP - half)
                  for x in range(width) for z in range(width)]
    colors = [(0.23, 0.24, 0.11)] * (width * width)
    count = 0
    for x, y, z, scale, mesh in CROWN.iter_unpack(path.read_bytes()):
        species = mesh // 4 * 2 + mesh % 4
        crown_top, crown_radius = SPECIES[species]
        radius = crown_radius * scale
        crest = y + crown_top * scale
        color = PALETTE[species]
        for ix in range(max(0, math.ceil((x - radius) / STEP)), min(edge, math.floor((x + radius) / STEP)) + 1):
            dx2 = ((ix * STEP - x) / radius) ** 2
            for iz in range(max(0, math.ceil((z - radius) / STEP)), min(edge, math.floor((z + radius) / STEP)) + 1):
                radial = dx2 + ((iz * STEP - z) / radius) ** 2
                at = ix * width + iz
                if radial <= 1:
                    top = crest - (0.22 + 0.32 * radial) * radial * crown_top * scale
                    if top > elevations[at]:
                        elevations[at] = top
                        colors[at] = color
        count += 1
    return width, elevations, colors, count


def filter_level(width, heights, stride):
    if stride == 1:
        return width, heights
    edge = width - 1
    points = range(0, width, stride)
    out_heights = []
    half = stride // 2
    for x in points:
        for z in points:
            taps = [max(0, min(edge, x + dx)) * width + max(0, min(edge, z + dz))
                    for dx in (-half, half) for dz in (-half, half)]
            taps += [x * width + z] * 2
            out_heights.append(sum(heights[i] for i in taps) / len(taps))
    return len(points), out_heights


def tile_surface(x, z, stride, width, heights, atlas_x, atlas_z, atlas_width):
    surface = fixture.Surface()
    step = STEP * stride
    root_x, root_z = x * GRID, z * GRID

    def vertex(i, j):
        ix, iz = root_x + i, root_z + j
        at = ix * width + iz
        height = heights[at]
        gradient_x = heights[min(width - 1, ix + 1) * width + iz] - heights[max(0, ix - 1) * width + iz]
        gradient_z = heights[ix * width + min(width - 1, iz + 1)] - heights[ix * width + max(0, iz - 1)]
        normal = fixture.unit((-gradient_x, 2 * step, -gradient_z))
        wx, wz = ix * step, iz * step
        useful = ATLAS_SIZE - ATLAS_BORDER * 2
        u = (ATLAS_BORDER + (wx - atlas_x) * useful / atlas_width) / ATLAS_SIZE
        v = (ATLAS_BORDER + (wz - atlas_z) * useful / atlas_width) / ATLAS_SIZE
        return (i * step, height, j * step), normal, (u, v), (1, 1, 1)

    surface.patch(GRID, GRID, lambda t, u: vertex(round(u * GRID), round(t * GRID)))
    # Skirts cover the mismatch of filtered heights on boundaries between different levels.
    edges = (((0, j) for j in range(GRID + 1)), ((i, GRID) for i in range(GRID + 1)),
             ((GRID, j) for j in range(GRID, -1, -1)), ((i, 0) for i in range(GRID, -1, -1)))
    for edge in edges:
        base = len(surface.positions)
        for i, j in edge:
            point, normal, uv, color = vertex(i, j)
            surface.vertex(point, normal, uv, color)
            surface.vertex((point[0], -4, point[2]), normal, uv, tuple(c * 0.64 for c in color))
        for strip in range(GRID):
            a = base + strip * 2
            surface.indices.extend((a, a + 1, a + 2, a + 2, a + 1, a + 3))
    return surface


def bake_atlas(catalog, x, z, atlas_width, width, heights, colors):
    """Store the fine crown colors and local cavity shading in a mipmapped regional texture."""
    pixels = bytearray()
    step = atlas_width / (ATLAS_SIZE - ATLAS_BORDER * 2)
    edge = width - 1
    for row in range(ATLAS_SIZE):
        wz = z + (row - ATLAS_BORDER + 0.5) * step
        v = min(edge, max(0, wz / STEP))
        iz = min(edge - 1, int(v))
        fv = v - iz
        for column in range(ATLAS_SIZE):
            wx = x + (column - ATLAS_BORDER + 0.5) * step
            u = min(edge, max(0, wx / STEP))
            ix = min(edge - 1, int(u))
            fu = u - ix
            i = ix * width + iz
            taps = i, i + 1, i + width, i + width + 1
            weights = ((1 - fu) * (1 - fv), (1 - fu) * fv, fu * (1 - fv), fu * fv)
            top = sum(heights[j] * w for j, w in zip(taps, weights))
            depression = min(0.35, (max(heights[j] for j in taps) - top) * 0.045)
            grain = ((int(wx * 2) * 73856093 ^ int(wz * 2) * 19349663) & 255) / 255
            shade = (0.86 + 0.15 * grain) * (1 - depression)
            for channel in range(3):
                linear = sum(colors[j][channel] * w for j, w in zip(taps, weights)) * shade
                pixels.append(round(255 * math.sqrt(linear)))
            pixels.append(255)
    texture = catalog.image_texture(fixture.ktx2(ATLAS_SIZE, pixels))
    catalog.doc['textures'][texture['index']]['sampler'] = 0
    catalog.doc['materials'].append({'name': f'Canopy patch {x},{z}', 'doubleSided': True,
                                    'pbrMetallicRoughness': {'baseColorTexture': texture, 'metallicFactor': 0,
                                                            'roughnessFactor': 0.92}})
    return len(catalog.doc['materials']) - 1


def tile_error(x, z, stride, reference_width, reference, width, coarse):
    """Measure the maximum vertical deviation from the finest triangles."""
    if stride == 1:
        return 0
    error = 0
    for ix in range(GRID * stride + 1):
        col = min(ix // stride, GRID - 1)
        u = (ix - col * stride) / stride
        source = (x * GRID * stride + ix) * reference_width + z * GRID * stride
        coarse_row = (x * GRID + col) * width + z * GRID
        for iz in range(GRID * stride + 1):
            row = min(iz // stride, GRID - 1)
            v = (iz - row * stride) / stride
            a = coarse_row + row
            b, c = coarse[a + width], coarse[a + 1]
            if u + v <= 1:
                h = coarse[a] * (1 - u - v) + b * u + c * v
            else:
                h = coarse[a + width + 1] * (u + v - 1) + b * (1 - v) + c * (1 - u)
            error = max(error, abs(reference[source + iz] - h))
    return error


def bake(path, errors_path, crowns, side):
    width, elevations, colors, count = raster_canopy(crowns, side)
    catalog = fixture.Catalog()
    catalog.doc['samplers'] = [{'wrapS': 33071, 'wrapT': 33071}]
    top = min(COARSEST_LEVEL, side.bit_length() - 1)
    atlas_width = fixture.CELL << top
    atlases = {(x, z): bake_atlas(catalog, x * atlas_width, z * atlas_width, atlas_width, width, elevations, colors)
               for x in range(side >> top) for z in range(side >> top)}
    errors = []
    counts = []
    for level in range(FINEST_LEVEL, COARSEST_LEVEL + 1):
        tiles = side >> level
        if not tiles:
            break
        stride = 1 << (level - FINEST_LEVEL)
        mip_width, heights = filter_level(width, elevations, stride)
        for x in range(tiles):
            for z in range(tiles):
                region = (x >> (top - level), z >> (top - level))
                surface = tile_surface(x, z, stride, mip_width, heights,
                                       region[0] * atlas_width, region[1] * atlas_width, atlas_width)
                catalog.mesh(f'Canopy level {level} at {x},{z}', [(surface, atlases[region])], wind=(0.10, 0.05))
                errors.append(tile_error(x, z, stride, width, elevations, mip_width, heights))
        counts.append({'level': level, 'nodes': tiles * tiles, 'width_m': fixture.CELL << level,
                       'max_vertical_error_m': max(errors[-tiles * tiles:])})

    # A regional ground plane sits at the foot of the skirts and continues outside the forest.
    # Its mesh is streamed once and is excluded from all cut counts.
    ground_material = catalog.material('Ground beyond the forest', 'soil', (0.25, 0.30, 0.15), 42)
    ground = fixture.Surface()
    span = side * fixture.CELL

    def ground_sample(t, u):
        x, z = (u - 0.45) * span * 10, (t - 0.45) * span * 10
        tint = 0.8 + 0.12 * math.sin(x * 0.003) * math.cos(z * 0.003)
        return (x, -4.01, z), (0, 1, 0), (x / 300, z / 300), (tint, tint, tint)

    ground.patch(4, 4, ground_sample)
    catalog.mesh('Ground plane', [(ground, ground_material)])
    catalog.save(path)
    errors_path.write_bytes(struct.pack(f'<{len(errors)}f', *errors))
    return {'crowns': count, 'levels': counts, 'triangles_per_tile': GRID * GRID * 2 + GRID * 8}


def read_views(log, prefix, frames, side, shadows, allow_software, forest=False, capture=True):
    measured = profile(log, allow_software, frames * len(VIEWS), require_pages=False, require_turnover=False)
    if shadows and 'shadow' not in measured['render']['gpu_pass_ms']:
        raise ValueError(f'{prefix.name} did not record its shadow pass')
    warm, = records(log, 'warm')
    offset = int(warm['frames'])
    samples = list(records(log, 'sample'))
    stamps = [float(row['total_ms']) for row in records(log, 'gpu')]
    declarations = list(records(log, 'view'))
    endings = list(records(log, 'view_end'))
    coverage = list(records(log, 'forest_cut')) if forest else []
    if forest:
        streaming = measured['streaming']
        streaming['frames_with_pending_canopy_cut'] = streaming.pop('frames_with_missing_visible_cell')
        if len(coverage) != len(samples):
            raise ValueError(f'{prefix.name} did not record every forest cut')
        for sample, cut in zip(samples, coverage):
            if (cut['frame'] != sample['frame'] or cut['instances'] != sample['instances']
                    or int(cut['covered']) != side * side):
                raise ValueError(f'{prefix.name} lost forest coverage')
        final = coverage[-1]
        if (int(final['visited']) < 2 or not int(final['geometry_entries'])
                or not any(int(cut['impostor_tiles']) for cut in coverage)
                or any(int(final[field]) for field in ('impostor_tiles', 'geometry_tiles', 'fading', 'pending'))
                or int(final['promotions']) != int(final['retirements'])):
            raise ValueError(f'{prefix.name} did not promote and retire foreground tiles along the route')
        traveling_frames = max(2, frames // 2)
        moving = [i for i in range(len(coverage)) if 0 < i % frames < traveling_frames]
        moving_fades = sum(int(coverage[i]['fading']) > 0 for i in moving)
        if not moving_fades:
            raise ValueError(f'{prefix.name} did not fade any tiles while the camera moved')
        measured['forest_cut'] = {key: int(value) for key, value in final.items()}
        measured['forest_cut']['fade_frames_while_moving'] = moving_fades
        measured['forest_cut']['planning_ms'] = distribution([int(row['plan_us']) / 1000 for row in coverage])
        for metric in ('rank_visits', 'ranked', 'view_selections', 'view_cache_bytes'):
            measured['forest_cut'][metric] = distribution([int(row[metric]) for row in coverage])
        if 'activation_placements' in final:
            prepared = [int(row['activation_placements']) for row in coverage]
            if not any(prepared) or min(prepared) < 0 or max(prepared) > 4096:
                raise ValueError(f'{prefix.name} did not prepare placements within its activation budget')
            measured['forest_cut']['activation_placements'] = distribution(prepared)
        measured['movement'] = {
            'render_ms': distribution([stamps[i] for i in moving]),
            'world_update_ms': distribution([int(samples[i]['update_us']) / 1000 for i in moving]),
        }
    report = {}
    for index, name in enumerate(VIEWS):
        start = index * frames
        if declarations[index] != {'name': name, 'first': str(start), 'count': str(frames)}:
            raise ValueError(f'{prefix.name} did not replay {name}')
        ended = endings[index]
        rows = samples[start:start + frames]
        if ended['name'] != name or int(ended['cells']) != side * side:
            raise ValueError(f'{prefix.name} lost coverage in {name}')
        if not forest and (int(rows[-1]['missing']) or int(rows[-1]['proxy_cells']) != int(rows[-1]['wanted'])
                           or any(int(row['instances']) != int(row['proxy_cells']) + 1 for row in rows)):
            raise ValueError(f'{prefix.name} did not settle on the complete {name} cut')
        if any(not math.isfinite(value) or value <= 0 for value in stamps[start:start + frames]):
            raise ValueError(f'{prefix.name} reported an invalid frame timestamp after warm-up {offset}')
        image = prefix.with_name(f'{prefix.name}-{name}.png')
        if capture and not image.is_file():
            raise ValueError(f'{prefix.name} did not save its {name} view')
        settled = range(frames) if forest else [i for i in range(frames // 2, frames) if not int(rows[i]['missing'])]
        report[name] = {
            'eye_height_m': float(ended['eye_y']), 'target_distance_m': float(ended['distance']),
            'nodes_final': int(rows[-1]['proxy_cells']), 'pending_cut_frames': sum(int(row['missing']) > 0 for row in rows),
            'camera_triangles': distribution([int(rows[i]['triangles']) for i in settled]),
            'shadow_triangles': distribution([int(rows[i]['shadow_triangles']) for i in settled]),
            'camera_triangles_final': int(rows[-1]['triangles']),
            'shadow_triangles_final': int(rows[-1]['shadow_triangles']),
            'render_ms': distribution([stamps[start + i] for i in settled]),
            'mesh_peak_bytes': max(int(row['mesh_bytes']) for row in rows),
            'mesh_final_bytes': int(rows[-1]['mesh_bytes']),
            'device_allocated_peak_bytes': max(int(row['device_allocated_bytes']) for row in rows),
            'world_update_ms': distribution([int(row['update_us']) / 1000 for row in rows]),
            'image': image.name if capture else None,
        }
        if forest:
            cuts = coverage[start:start + frames]
            before = coverage[start - 1] if start else {}
            report[name].update({
                'impostor_tiles_peak': max(int(cut['impostor_tiles']) for cut in cuts),
                'geometry_tiles_peak': max(int(cut['geometry_tiles']) for cut in cuts),
                'fade_frames': sum(int(cut['fading']) > 0 for cut in cuts),
                'foreground_pending_frames': sum(int(cut['pending']) > 0 for cut in cuts),
                'image_peak_bytes': max(int(row['image_bytes']) for row in rows),
                'placement_bytes': int(cuts[-1]['placement_bytes']) - int(before.get('placement_bytes', 0)),
                'geometry_read_bytes': int(rows[-1]['mesh_reads']) - int(samples[start - 1]['mesh_reads'] if start else 0),
                'image_read_bytes': int(rows[-1]['image_reads']) - int(samples[start - 1]['image_reads'] if start else 0),
            })
    measured['views'] = report
    return measured


def read_impostor_junction(log, prefix, capture=True):
    rows = list(records(log, 'impostor_junction'))
    if tuple(row['name'] for row in rows) != IMPOSTOR_STOPS:
        raise ValueError(f'{prefix.name} did not complete the impostor round trip')
    counts = [int(row['placements']) for row in rows]
    if counts[0] != 1 or counts[-1] != 1 or counts[1:4] != [counts[1]] * 3 or counts[1] <= 1:
        raise ValueError(f'{prefix.name} did not retain the same scattered placements')
    result = {}
    for row in rows:
        image = prefix.with_name(f'{prefix.name}-impostor-junction-{row["name"]}.png')
        if capture and not image.is_file():
            raise ValueError(f'{prefix.name} did not save its {row["name"]} junction view')
        result[row['name']] = {
            'distance_m': float(row['distance_m']),
            **{key: int(value) for key, value in row.items() if key not in ('name', 'distance_m')},
            'image': image.name if capture else None,
        }
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--driver', required=True, type=Path)
    parser.add_argument('--output', required=True, type=Path)
    parser.add_argument('--side', type=int, default=128, choices=(16, 32, 64, 128))
    parser.add_argument('--density', type=float, default=1.0, help='Scale the forest scatter density')
    parser.add_argument('--width', type=int, default=1280)
    parser.add_argument('--height', type=int, default=720)
    parser.add_argument('--frames', type=int, help='Frames per leg, defaults to 64 for the full forest and 24 otherwise')
    parser.add_argument('--error', type=float, default=2.0, help='Maximum projected canopy error in pixels')
    parser.add_argument('--allow-software', action='store_true')
    parser.add_argument('--no-shadows', action='store_true')
    parser.add_argument('--no-captures', action='store_true', help='Skip image readback after each view')
    parser.add_argument('--forward', action='store_true', help='Use forward rasterization for the replay')
    parser.add_argument('--adaptive-only', action='store_true')
    parser.add_argument('--validation', action='store_true')
    junctions = parser.add_mutually_exclusive_group()
    junctions.add_argument('--junction', action='store_true', help='Capture the transition to detailed trees after the adaptive replay')
    junctions.add_argument('--impostor-junction', action='store_true',
                           help='Replay the canopy, impostor and geometry transitions in both directions')
    junctions.add_argument('--forest-cut', nargs='?', const=4, type=int, metavar='TILES',
                           help='Travel across the entire forest with up to TILES foreground regions')
    args = parser.parse_args()
    forest = args.forest_cut is not None
    if args.frames is None:
        args.frames = 64 if forest else 24
    if min(args.width, args.height) < 1 or not 4 <= args.frames <= 360 or not 0 < args.error < math.inf:
        parser.error('give positive dimensions, 4 to 360 frames and a positive finite error')

    if not 0 < args.density <= 4:
        parser.error('give a forest density scale in (0, 4]')

    if forest and not 1 <= args.forest_cut <= 24:
        parser.error('give a foreground budget from 1 to 24 tiles')

    driver = args.driver.resolve(strict=True)
    output = args.output.resolve()
    output.mkdir(parents=True, exist_ok=True)
    detail = output / 'forest.glb'
    crowns = output / 'forest.crowns'
    pack = output / 'canopy.swagpack'
    print('Cooking forest placements and baking canopy levels', flush=True)
    fixture.generate(detail, forest=True, forest_lods=args.junction or args.impostor_junction or forest)
    cook = execute(driver, (detail, output / 'forest.swagpack', '-cook', 'true', '-forest-side', args.side,
                            '-forest-density', args.density, '-crown-path', crowns), output / 'forest-cook.log')
    source, = records(cook, 'forest')
    glb = output / 'canopy.glb'
    info = bake(glb, pack.with_suffix('.swagpack.lod'), crowns, args.side)
    if info['crowns'] != int(source['trees']):
        raise ValueError('the canopy bake did not receive all the scattered crowns')
    execute(driver, (glb, pack, '-cook', 'true', '-horizon', 'true'), output / 'canopy-cook.log')
    impostors = output / 'impostors'
    if args.impostor_junction or forest:
        print('Baking the directional forest impostors', flush=True)
        impostors.mkdir(exist_ok=True)
        execute(driver, (detail, impostors, '-cook', 'true', '-cook-impostors', 'true',
                         '-horizon-forest', args.forest_cut or 0,
                         '-shader-cache', output / 'cache' / 'impostor-bake'),
                output / 'impostor-cook.log')
    result = {'source': source, 'bake': info, 'pack_bytes': pack.stat().st_size, 'pack_sha256': digest(pack),
              'error_px': args.error, 'width': args.width, 'height': args.height, 'wind': True,
              'shadows': not args.no_shadows, 'validation': args.validation,
              'rasterization': 'forward' if args.forward else 'visibility-buffer',
              'gallivm_perf': os.environ.get('GALLIVM_PERF'), 'runs': []}
    if args.impostor_junction or forest:
        result['impostor_packs'] = {path.name: digest(path) for path in sorted(impostors.glob('*.swagpack'))}
    common = ('-horizon', 'true', '-horizon-forward', str(args.forward).lower(),
              '-forest-side', args.side, '-forest-frames', args.frames,
              '-width', args.width, '-height', args.height, '-horizon-error', args.error, '-mesh-error', 0,
              '-wind', 'true', '-shadows', str(not args.no_shadows).lower(),
              '-forest-capture', str(not args.no_captures).lower(),
              '-validation', str(args.validation).lower(),
              '-allow-software', str(args.allow_software).lower())
    report = output / 'report.json'
    modes = ('adaptive',) if args.adaptive_only or forest else ('fine', 'adaptive')
    for mode in modes:
        print(f'Rendering {mode} canopy', flush=True)
        prefix = output / mode
        cache = output / 'cache'
        junction = ()
        if mode == 'adaptive' and (args.junction or args.impostor_junction or forest):
            junction = ('-horizon-detail', output / 'forest.swagpack')
            if args.impostor_junction or forest:
                junction += ('-horizon-impostors', impostors)
            if forest:
                junction += ('-horizon-forest', args.forest_cut)
        log = execute(driver, (pack, prefix, '-horizon-fine', str(mode == 'fine').lower(),
                               '-mesh-cache', cache / 'geometry', '-shader-cache', cache / 'shaders', *common, *junction),
                      prefix.with_suffix('.log'))
        measured = read_views(log, prefix, args.frames, args.side, not args.no_shadows, args.allow_software, forest,
                              capture=not args.no_captures)
        if junction and args.impostor_junction:
            measured['impostor_junction'] = read_impostor_junction(log, prefix, capture=not args.no_captures)
        elif junction and not forest:
            stats, = records(log, 'junction')
            image = prefix.with_name(f'{prefix.name}-junction.png')
            if not args.no_captures and not image.is_file():
                raise ValueError(f'{prefix.name} did not save its detailed junction')
            measured['junction'] = {key: int(value) for key, value in stats.items()}
            measured['junction']['image'] = image.name if not args.no_captures else None
        if result['runs'] and measured['device'] != result['runs'][0]['device']:
            raise ValueError(f'{prefix.name} selected a different Vulkan device')
        result['runs'].append({'cut': 'forest' if forest else mode, **measured})
        report.write_text(json.dumps(result, indent=2) + '\n', encoding='utf-8')
    print(report)


if __name__ == '__main__':
    try:
        main()
    except (OSError, ValueError) as error:
        sys.exit(str(error))
