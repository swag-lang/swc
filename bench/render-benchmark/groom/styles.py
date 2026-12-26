"""Generate layered hair grooms and baked wind clips on the CC0 MakeHuman head."""

import argparse
import json
from pathlib import Path
import sys

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from humanhead import FaceMesh, face_meshes, face_stage, load_head
from gireference import vertex_normals
from organic import tuple_text, usd_material


STYLES = {
    "straight": ((0.060, 0.024, 0.012), 0.35),
    "wavy": ((0.31, 0.12, 0.049), 0.40),
    "curly": ((0.165, 0.047, 0.020), 0.45),
    "coily": ((0.034, 0.014, 0.009), 0.52),
    "braided": ((0.39, 0.219, 0.093), 0.38),
}
ORIGIN = np.array([0.0, 0.023, -0.013])
ELLIPSOID = np.array([0.074, 0.089, 0.087])
FRAMES = 120
FPS = 30
REST_FRAME = 25
LAMPS = (
    ((-0.29, 0.32, 0.36), 0.160, (38, 34, 30)),
    ((0.30, 0.055, 0.24), 0.135, (12, 16, 22)),
    ((0.23, 0.24, -0.35), 0.132, (48, 36, 27)),
)


def unit(x):
    return x / np.maximum(np.linalg.norm(x, axis=-1, keepdims=True), 1e-8)


def directions(phi, theta):
    return np.stack((np.sin(theta) * np.sin(phi), np.cos(theta), np.sin(theta) * np.cos(phi)), axis=-1)


def hairline(phi):
    rear = 0.5 * (1 - np.cos(phi))
    return 1.25 + 0.92 * rear + 0.075 * np.sin(2 * phi) ** 2


def scalp(positions, faces, rays):
    """Project roots from inside the head onto the pinned scalp mesh."""
    a, b, c = positions[faces].transpose(1, 0, 2)
    e1, e2 = b - a, c - a
    origin = ORIGIN - a
    q = np.cross(origin, e1)
    numerator = np.einsum("ij,ij->i", e2, q)
    out = []
    for chunk in np.array_split(rays, max(1, (len(rays) + 63) // 64)):
        p = np.cross(chunk[:, None], e2[None, :])
        det = np.einsum("bij,ij->bi", p, e1)
        inverse = np.divide(1.0, det, out=np.zeros_like(det), where=np.abs(det) > 1e-12)
        u = np.einsum("bij,ij->bi", p, origin) * inverse
        v = (chunk @ q.T) * inverse
        depth = numerator * inverse
        hit = (u >= -1e-8) & (v >= -1e-8) & (u + v <= 1 + 1e-8) & (depth > 0)
        nearest = np.where(hit, depth, np.inf).min(axis=1)
        if not np.all(np.isfinite(nearest)):
            raise ValueError("A scalp ray missed the head")
        out.append(ORIGIN + nearest[:, None] * chunk)
    return np.concatenate(out)


def roots_on_head(head, faces, count, rng):
    even = (np.arange(count) + rng.uniform(0.1, 0.9, count)) / count
    phi = (np.arange(count) * 2.39996323 + rng.uniform(-0.045, 0.045, count)) % (2 * np.pi)
    theta = np.arccos(1 - even * (1 - np.cos(hairline(phi))))
    directions_on_scalp = directions(phi, theta)
    return scalp(head, faces, directions_on_scalp), phi, theta


def scalp_cap(head, faces, color, style):
    columns, rows = 88, 24
    phi = np.arange(columns) * 2 * np.pi / columns
    theta = np.linspace(0.014, 1, rows)[:, None] * hairline(phi)
    radial = directions(np.broadcast_to(phi, theta.shape), theta).reshape(-1, 3)
    roots = scalp(head, faces, radial)
    u = np.linspace(0, 1, rows)[:, None]
    # Keep the entire edge outside the scalp and darken it into the fiber roots.
    lift = 0.0025 + (0.004 if style in ("curly", "coily") else 0.0007) * (1 - u**6)
    lift = np.broadcast_to(lift, theta.shape).ravel()
    points = roots + unit((roots - ORIGIN) / (ELLIPSOID**2)) * lift[:, None]
    index = np.arange(rows * columns).reshape(rows, columns)
    near, far = index[:-1], index[1:]
    right, following = np.roll(near, -1, axis=1), np.roll(far, -1, axis=1)
    triangles = np.concatenate(
        (
            np.stack((near, right, far), axis=-1).reshape(-1, 3),
            np.stack((right, following, far), axis=-1).reshape(-1, 3),
        )
    )
    top = len(points)
    points = np.vstack((points, points[:columns].mean(axis=0)))
    triangles = np.vstack(
        (triangles, np.column_stack((np.full(columns, top), np.roll(index[0], -1), index[0])))
    )
    normals = vertex_normals(points, triangles)
    if np.mean(np.sum(normals[:-1] * radial, axis=-1)) < 0:
        triangles = triangles[:, ::-1]
        normals = -normals
    rake = phi[None] + 0.10 * u + 0.14 * u * u * np.sin(2 * phi)[None]
    tone = 0.29 + 0.09 * np.sin(25 * rake) ** 2 + 0.055 * np.sin(39 * rake + 0.8)
    colors = np.vstack((tone.reshape(-1, 1) * color, 0.36 * color))
    return FaceMesh("ScalpUnderlayer", "RootCoverage", points, triangles, normals, colors)


def cubic(a, b, c, d, t):
    t = t[None, :, None]
    return (
        (1 - t) ** 3 * a[:, None]
        + 3 * (1 - t) ** 2 * t * b[:, None]
        + 3 * (1 - t) * t * t * c[:, None]
        + t**3 * d[:, None]
    )


def styled_guides(style, roots, phi, theta, rng, samples):
    t = np.linspace(0, 1, samples)
    normal = unit((roots - ORIGIN) / (ELLIPSOID**2))
    horiz = unit((roots - ORIGIN) * [1.0, 0.0, 1.0])
    side = np.where(roots[:, 0] < 0.012, -1.0, 1.0)
    along = unit(np.cross(normal, np.array([0.0, 1.0, 0.0])))
    phases = rng.uniform(0, 2 * np.pi, len(phi))
    if style in ("curly", "coily"):
        compact = style == "coily"
        reach = rng.uniform(0.028, 0.052, len(roots)) if compact else rng.uniform(0.048, 0.099, len(roots))
        curl = rng.uniform(0.0028, 0.0068, len(roots)) if compact else rng.uniform(0.006, 0.013, len(roots))
        amount = np.minimum(1, t * 5) * (1 - 0.18 * t)
        spin = (3.3 if compact else 2.8) * t[None] * 2 * np.pi + phases[:, None]
        axis = unit(0.77 * normal + 0.28 * horiz - np.array([0.0, 0.20, 0.0]))
        across = unit(np.cross(axis, along))
        lock = (
            roots[:, None]
            + axis[:, None] * t[None, :, None] * reach[:, None, None]
            + np.array([0, -1.0, 0]) * t[None, :, None] ** 2 * (0.014 if compact else 0.049)
            + curl[:, None, None]
            * amount[None, :, None]
            * (np.cos(spin)[..., None] * along[:, None] + np.sin(spin)[..., None] * across[:, None])
        )
    else:
        flow = unit(np.column_stack((0.83 * side, np.full(len(side), -0.25), -0.61 + 0.28 * np.sin(2 * phi))))
        flow = unit(flow - normal * np.sum(flow * normal, axis=1)[:, None])
        bridge = np.column_stack(
            (
                side * (0.089 + 0.016 * np.maximum(np.sin(theta), 0)),
                np.minimum(roots[:, 1] - 0.018, 0.060),
                -0.027 + 0.064 * np.cos(phi) - 0.005 * side,
            )
        )
        # The nape joins the rear mass rather than combing across the front of the neck.
        bridge += np.column_stack(
            (
                -0.035 * side * np.maximum(-np.cos(phi), 0) ** 3,
                np.zeros(len(side)),
                -0.045 * np.maximum(-np.cos(phi), 0) ** 2,
            )
        )
        length = (0.105 if style == "straight" else 0.133) * rng.uniform(0.82, 1.18, len(phi))
        end = bridge + np.column_stack(
            (0.035 * side * np.abs(np.sin(phi)), -length, -0.004 + 0.018 * np.sin(phi))
        )
        control = roots + 0.031 * normal + 0.038 * flow
        if style == "braided":
            tie = np.column_stack(
                (side * 0.077, np.full(len(side), -0.033), -0.034 - 0.022 * np.maximum(-np.cos(phi), 0))
            )
            lock = cubic(roots, roots + 0.012 * normal + 0.024 * flow, bridge + 0.007 * horiz, tie, t)
        else:
            lock = cubic(roots, control, bridge + 0.020 * horiz, end, t)
        if style == "wavy":
            waves = np.sin((2.3 * t[None] + 0.23 * np.sin(3 * phi[:, None])) * 2 * np.pi)
            lock += (
                waves[..., None]
                * t[None, :, None] ** 1.25
                * horiz[:, None]
                * rng.uniform(0.012, 0.024, len(phi))[:, None, None]
            )
    return lock


def simulate(rest, times, style):
    """Verlet guides with pinned roots, length/bend constraints and head/neck collisions."""
    dt = 1 / 120
    current = rest.copy()
    t = np.linspace(0, 1, rest.shape[1])[None, :, None]
    current += t * t * np.array([-0.006, 0.018, -0.007]) * (0.6 if style in ("coily", "braided") else 1.0)
    previous = current.copy()
    rest_edges = np.linalg.norm(np.diff(rest, axis=1), axis=-1, keepdims=True)
    rest_bends = np.linalg.norm(rest[:, 2:] - rest[:, :-2], axis=-1, keepdims=True)
    weights = np.broadcast_to(
        np.linspace(0.1, 1, rest.shape[1])[None, :, None], current.shape[:-1] + (1,)
    ).copy()
    weights[:, 0] = 0
    tip_stiffness = {"straight": 280, "wavy": 315, "curly": 495, "coily": 685, "braided": 260}[style]
    spring = tip_stiffness + 560 * (1 - t) ** 3
    history = []
    frame_index = 0
    for step in range(round(times[-1] / dt) + 1):
        seconds = step * dt
        if frame_index < len(times) and seconds + dt * 0.49 >= times[frame_index]:
            history.append(current.copy())
            frame_index += 1
        gust = np.clip((seconds - 1.10) / 0.32, 0, 1) * np.clip((2.98 - seconds) / 0.42, 0, 1)
        air = gust * (1 + 0.29 * np.sin(seconds * 17 + rest[:, :, :1] * 34))
        velocity = 0.961 * (current - previous)
        previous = current.copy()
        force = np.array([0.0, -9.81, 0.0]) + air * np.array([11.0, 4.0, -6.0])
        current += velocity + dt**2 * (force + spring * (rest - current)) * weights

        for _ in range(5):
            for hop, segment_lengths, strength in ((1, rest_edges, 0.97), (2, rest_bends, 0.26)):
                # Alternate independent pairs so every segment contributes without overwriting a neighbor.
                for phase in range(2 * hop):
                    a = np.arange(phase, current.shape[1] - hop, hop * 2)
                    b = a + hop
                    delta = current[:, b] - current[:, a]
                    d = np.maximum(np.linalg.norm(delta, axis=-1, keepdims=True), 1e-7)
                    wa, wb = weights[:, a], weights[:, b]
                    push = delta * (1 - segment_lengths[:, a] / d) * strength / np.maximum(wa + wb, 1e-5)
                    current[:, a] += push * wa
                    current[:, b] -= push * wb

            # Smooth analytic proxies prevent penetrations without catching fine strands on mesh triangles.
            for center, radii in (
                (ORIGIN, ELLIPSOID * 0.99),
                (np.array([0.0, -0.077, -0.002]), np.array([0.062, 0.105, 0.061])),
            ):
                delta = current - center
                d = np.linalg.norm(delta / radii, axis=-1, keepdims=True)
                collided = np.maximum(d, 1e-7) < 1
                current = np.where(collided, center + delta / np.maximum(d, 1e-7), current)
            current[:, 0] = rest[:, 0]
    return np.asarray(history)


def strand_frames(rest):
    tangents = unit(np.gradient(rest, axis=1))
    across = np.cross(tangents, np.array([0.0, 0.0, 1.0]))
    across = np.where(
        np.linalg.norm(across, axis=-1, keepdims=True) < 0.1,
        np.cross(tangents, np.array([1.0, 0.0, 0.0])),
        across,
    )
    across = unit(across)
    return across, unit(np.cross(tangents, across))


def followers(guides, frames, rng, count, compact=False):
    across, up = strand_frames(guides)
    fibers = guides.shape[0]
    t = np.linspace(0, 1, guides.shape[1])[None, None, :, None]
    width = 0.0038 if compact else 0.0058
    offsets = rng.normal(0, width, (fibers, count, 1, 2))
    spread = 0.67 + 0.55 * t
    displacement = (across[:, None] * offsets[..., :1] + up[:, None] * offsets[..., 1:]) * spread
    loose = rng.normal(0, width * 0.5, (fibers, count, 1, 3)) * t * t
    strands = frames[:, :, None] + displacement[None] + loose[None]
    return strands.reshape(len(frames), fibers * count, guides.shape[1], 3)


def braided_strands(times, samples, rng):
    t = np.linspace(0, 1, samples)
    paths = []
    for side in (-1, 1):
        paths.append(
            np.column_stack(
                (side * (0.073 + 0.064 * t - 0.014 * t * t), -0.024 - 0.218 * t, -0.030 + 0.105 * t * t)
            )
        )
    rest = np.asarray(paths)
    moving = simulate(rest, times, "braided")
    across, up = strand_frames(rest)
    locks = []
    for k in range(3):
        phase = t * 2 * np.pi * 4.25 + k * 2 * np.pi / 3
        taper = 1 - 0.57 * t**2
        for _ in range(30):
            sx, sy = rng.normal(0, 0.0029, 2)
            offset = across * ((0.0096 * np.cos(phase) + sx) * taper)[None, :, None]
            offset += up * ((0.0067 * np.sin(2 * phase) + sy) * taper)[None, :, None]
            locks.append(moving + offset[None])
    return np.stack(locks, axis=2).reshape(len(times), -1, samples, 3)


def values(array):
    columns = array.reshape(-1, array.shape[-1])
    return ", ".join(tuple_text(row) for row in columns)


def write_curves(stream, paths, colors, rng, keys, style):
    _, count, samples, _ = paths.shape
    # Each benchmark fiber stands in for a lock of finer strands at this density.
    diameter = (0.00027, 0.00053) if style in ("curly", "coily") else (0.00029, 0.00062)
    widths = rng.uniform(*diameter, count)[:, None] * (0.22 + 0.78 * np.linspace(1, 0, samples)[None] ** 0.58)
    stream.write(
        f"""def BasisCurves "HairGroom" (prepend apiSchemas = ["MaterialBindingAPI"]) {{
    uniform token type = "linear"
    int[] curveVertexCounts = [{", ".join([str(samples)]*count)}]
    float[] widths = [{", ".join(f"{r:.7f}" for r in widths.ravel())}] (interpolation = "varying")
    color3f[] primvars:displayColor = [{values(colors)}] (interpolation = "uniform")
    rel material:binding = </Fiber>
"""
    )
    if keys is None:
        stream.write(f"    point3f[] points = [{values(paths[0])}]\n")
    else:
        stream.write("    point3f[] points.timeSamples = {\n")
        for key, points in zip(keys, paths):
            stream.write(f"        {key}: [{values(points)}],\n")
        stream.write("    }\n")
    stream.write("}\n")


def material(name, roughness):
    cuticle = (
        "    custom float prism:fiberCuticleTilt = 2.2\n"
        "    custom bool prism:fiberUsesReflectance = true\n"
        if name == "Fiber"
        else ""
    )
    return f"""def Material "{name}" {{
{cuticle}    token outputs:surface.connect = </{name}/P.outputs:surface>
    def Shader "P" {{
        uniform token info:id = "UsdPreviewSurface"
        float inputs:roughness = {roughness}
        color3f inputs:diffuseColor.connect = </{name}/Color.outputs:result>
    }}
    def Shader "Color" {{
        uniform token info:id = "UsdPrimvarReader_float3"
        token inputs:varname = "displayColor"
    }}
}}"""


def make_style(args, style, head, faces, face):
    index = list(STYLES).index(style)
    rng = np.random.default_rng(413 + index)
    color, roughness = STYLES[style]
    count = args.guides
    samples = 18 if style in ("curly", "coily", "braided") else 13
    roots, phi, theta = roots_on_head(head, faces, count, rng)
    guides = styled_guides(style, roots, phi, theta, rng, samples)
    keys = np.unique(np.r_[np.arange(0, FRAMES, args.key_step), REST_FRAME, FRAMES - 1]).tolist()
    times = np.asarray(keys) / FPS
    baked = simulate(guides, times, style)
    animated = followers(guides, baked, rng, args.followers, style in ("curly", "coily"))
    # Lift the fine cover above the opaque root layer, tapering into the free lengths.
    root_normal = unit((roots - ORIGIN) / (ELLIPSOID**2))
    t = np.linspace(0, 1, samples)
    animated += (
        np.repeat(root_normal, args.followers, axis=0)[None, :, None]
        * (0.0028 * (1 - t) ** 5)[None, None, :, None]
    )
    if style == "braided":
        animated = np.concatenate((animated, braided_strands(times, samples, rng)), axis=1)
    colors = np.asarray(color) * rng.lognormal(mean=-0.03, sigma=0.27, size=(animated.shape[1], 1))
    colors = np.clip(colors, 0.001, 1)
    shell = scalp_cap(head, faces, np.asarray(color), style)
    stage = face_stage([*face, shell], lamps=LAMPS)
    stage = stage.replace(
        '    upAxis = "Y"',
        '    upAxis = "Y"\n    startTimeCode = 0\n    endTimeCode = 119\n    timeCodesPerSecond = 30',
    )
    stage += "\n" + material("RootCoverage", 0.73) + "\n" + material("Fiber", roughness) + "\n"
    stage += """def Sphere "BustBase" (prepend apiSchemas = ["MaterialBindingAPI"]) {
    double radius = 1
    double3 xformOp:translate = (0, -0.163, -0.031)
    double3 xformOp:scale = (0.112, 0.035, 0.077)
    uniform token[] xformOpOrder = ["xformOp:translate", "xformOp:scale"]
    rel material:binding = </Bust>
}
"""
    stage += usd_material("Bust", (0.074, 0.079, 0.086), 0.66)
    folder = args.output / style
    folder.mkdir(exist_ok=True, parents=True)
    rest = animated[keys.index(REST_FRAME)][None]
    for name, key in (("wind", keys), ("rest", None)):
        with (folder / f"{name}.usda").open("w", encoding="ascii") as stream:
            stream.write(stage + "\n")
            write_curves(
                stream,
                animated if key else rest,
                colors,
                np.random.default_rng(818 + index),
                key,
                style,
            )
    displacement = animated[:, :, -1] - animated[0, :, -1]
    result = {
        "style": style,
        "strands": int(animated.shape[1]),
        "controls_per_strand": samples,
        "frames": FRAMES,
        "fps": FPS,
        "rest_frame": REST_FRAME,
        "keys": keys,
        "retained_roots": int(
            np.count_nonzero(np.max(np.abs(animated[:, :, 0] - animated[0, :, 0]), axis=(0, 2)) < 1e-7)
        ),
        "maximum_tip_travel_mm": float(np.linalg.norm(displacement, axis=-1).max() * 1000),
    }
    (folder / "fixture.json").write_text(json.dumps(result, indent=2) + "\n")
    print(style, json.dumps(result), flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source", required=True, type=Path, help="pinned MakeHuman base.obj")
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument("--styles", nargs="+", choices=STYLES, default=list(STYLES))
    parser.add_argument("--guides", type=int, default=240)
    parser.add_argument("--followers", type=int, default=8)
    parser.add_argument("--key-step", type=int, default=5, help="video frames between baked physics keys")
    args = parser.parse_args()
    if args.guides < 16 or args.followers < 1 or args.key_step < 1 or args.key_step > 24:
        parser.error("use at least 16 guides, one follower, and a key step from 1 to 24")
    head, faces, eyes = load_head(args.source, neck=True)
    face, _ = face_meshes(head, faces, eyes)
    for style in args.styles:
        make_style(args, style, head, faces, face)


if __name__ == "__main__":
    main()
