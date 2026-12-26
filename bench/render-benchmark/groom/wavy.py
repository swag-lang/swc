"""Bake a layered shoulder-length groom and two separate motion studies."""

import argparse
import json
from pathlib import Path

import numpy as np
from pxr import Sdf, Usd, UsdGeom, UsdShade, Vt

from styles import (
    ELLIPSOID,
    FPS,
    LAMPS,
    ORIGIN,
    cubic,
    directions,
    face_meshes,
    face_stage,
    hairline,
    load_head,
    material,
    scalp,
    strand_frames,
    unit,
    usd_material,
)
from organic import SKIN_ALBEDO

GUIDES = 256
FOLLOWERS = 8
POINTS = 17
FRAME_COUNT = 106
PIVOT = np.array([0, -0.115, -0.019])
COLOR = np.array([0.094, 0.040, 0.023])
COLLIDERS = (
    (ORIGIN, ELLIPSOID * 1.02),
    (np.array([0, -0.025, 0.030]), np.array([0.061, 0.080, 0.050])),
    (np.array([0, -0.100, -0.026]), np.array([0.052, 0.062, 0.046])),
)
STAND = (np.array([0, -0.163, -0.031]), np.array([0.114, 0.038, 0.079]))


def smooth(s):
    s = np.clip(s, 0, 1)
    return s**3 * (10 + s * (-15 + 6 * s))


def groom(head, faces):
    rng = np.random.default_rng(855)
    # Jittered scalp samples keep the part, temples and nape continuous.
    a = np.arange(GUIDES)
    phi = (a * 2.39996323 + rng.uniform(-0.082, 0.082, GUIDES)) % (2 * np.pi)
    theta = np.arccos(1 - (a + rng.uniform(0.12, 0.88, GUIDES)) / GUIDES * (1 - np.cos(hairline(phi))))
    radial = directions(phi, theta)
    roots = scalp(head, faces, radial)
    normal = unit((roots - ORIGIN) / ELLIPSOID**2)
    side = np.where(roots[:, 0] > 0.016 + 0.012 * np.sin(12 * roots[:, 2]), 1.0, -1.0)
    depth = np.clip((roots[:, 2] + 0.105) / 0.205, 0, 1)
    nape = np.clip((-roots[:, 2] - 0.035) / 0.065, 0, 1)
    shell = np.clip((roots[:, 1] + 0.04) / 0.15, 0, 1)
    layer = rng.uniform(0, 1, GUIDES)
    bridge = np.column_stack(
        (
            side * (0.091 + 0.039 * shell - 0.051 * nape),
            0.041 * shell - 0.049,
            -0.084 + 0.103 * depth - 0.025 * shell,
        )
    )
    tip = np.column_stack(
        (
            side * (0.109 + 0.034 * shell - 0.065 * nape),
            -0.146 - 0.053 * layer + 0.069 * depth**4,
            -0.111 + 0.127 * depth + 0.018 * np.sin(2 * phi),
        )
    )
    t = np.linspace(0, 1, POINTS)
    flow = unit(
        np.column_stack((side * (0.5 + 0.31 * depth), -0.42 * np.ones_like(depth), -0.47 + 0.24 * nape))
    )
    flow = unit(flow - normal * np.sum(flow * normal, axis=-1, keepdims=True))
    crown = roots + normal * (0.011 + 0.016 * shell[:, None]) + 0.048 * flow
    body = cubic(roots, crown, bridge, tip, t)
    # Two swells, combed in a common direction within neighboring locks.
    phase = 2 * np.pi * (1.48 * t[None] + 0.083 * np.cos(phi[:, None]) + 0.025 * layer[:, None])
    envelope = smooth((t - 0.19) / 0.48) * (1 - 0.16 * t)
    wave = np.sin(phase) * envelope * (0.023 + 0.030 * layer[:, None])
    body += wave[..., None] * np.column_stack((0.83 * side, 0 * side, 0.39 + 0.16 * np.cos(phi)))[:, None]
    body[:, 0] += 0.0005 * normal

    across, up = strand_frames(body)
    lengths = rng.normal(0, 0.0037, (GUIDES, FOLLOWERS, 1, 2))
    spread = 0.66 + 0.32 * np.sin(np.pi * t) + 0.21 * t**4
    offsets = (across[:, None] * lengths[..., :1] + up[:, None] * lengths[..., 1:]) * spread[
        None, None, :, None
    ]
    fiber_roots = body[:, None, 0] + offsets[:, :, 0]
    projected = scalp(head, faces, unit(fiber_roots.reshape(-1, 3) - ORIGIN)).reshape(fiber_roots.shape)
    projected += 0.0006 * unit((projected - ORIGIN) / ELLIPSOID**2)
    offsets += (projected - fiber_roots)[:, :, None] * (1 - t[None, None, :, None]) ** 6
    offsets += rng.normal(0, 0.006, (GUIDES, FOLLOWERS, 1, 3)) * t[None, None, :, None] ** 3

    strand_color = np.clip(COLOR * rng.lognormal(0, 0.24, (GUIDES, FOLLOWERS, 1)), 0.002, 1)
    diameter = rng.uniform(0.00022, 0.00042, (GUIDES * FOLLOWERS, 1))
    widths = diameter * (0.25 + 0.75 * (1 - t[None]) ** 0.62)
    return body, offsets, strand_color.reshape(-1, 3), widths.ravel()


def rotation(angle):
    c, s = np.cos(np.deg2rad(angle)), np.sin(np.deg2rad(angle))
    return np.array([[c, 0, -s], [0, 1, 0], [s, 0, c]])


def yaw(time):
    return (
        32 * smooth((time - 0.65) / 0.42)
        - 48 * smooth((time - 1.48) / 0.50)
        + 16 * smooth((time - 2.50) / 0.64)
    )


def outside(points, center, radii):
    delta = points - center
    radius = np.linalg.norm(delta / radii, axis=-1, keepdims=True)
    return center + delta / np.clip(radius, 1e-8, 1)


def solve(rest, keys, turn):
    dt = 1 / 120
    current = rest.copy()
    previous = current.copy()
    s = np.linspace(0, 1, POINTS)[None, :, None]
    weight = np.broadcast_to(np.maximum(s, 0.05) ** 0.8, rest.shape[:-1] + (1,)).copy()
    weight[:, :2] = 0
    strength = 91 + 350 * (1 - s) ** 4
    segments = np.linalg.norm(np.diff(rest, axis=1), axis=-1, keepdims=True)
    bends = np.linalg.norm(rest[:, 2:] - rest[:, :-2], axis=-1, keepdims=True)
    constraints = []
    for stride, length, stiffness in ((1, segments, 1.0), (2, bends, 0.22)):
        for phase in range(stride * 2):
            a = np.arange(phase, POINTS - stride, stride * 2)
            b = a + stride
            amount = stiffness / np.maximum(weight[:, a] + weight[:, b], 1e-8)
            constraints.append((a, b, length[:, a], amount * weight[:, a], amount * weight[:, b]))

    history = []
    # Negative time pre-roll gives the two clips the same settled first pose.
    for step in range(-144, keys[-1] * 4 + 1):
        seconds = step * dt
        r = rotation(yaw(seconds) if turn else 0)
        anchored = (rest - PIVOT) @ r + PIVOT
        velocity = (current - previous) / dt
        previous = current.copy()
        gust = 0 if turn else smooth((seconds - 0.60) / 0.40) * (1 - smooth((seconds - 1.94) / 0.46))
        ripple = 1 + 0.21 * np.sin(8 * seconds - 36 * current[..., :1] + 14 * current[..., 2:3])
        air = gust * ripple * np.array([1.54, 0.24, -0.47])
        flow = air - velocity
        tangent = unit(np.gradient(current, axis=1))
        cross_flow = flow - tangent * np.sum(flow * tangent, axis=-1, keepdims=True)
        drag = 1.65 * cross_flow * np.linalg.norm(cross_flow, axis=-1, keepdims=True)
        current += dt * velocity * np.exp(-2.8 * dt)
        current += dt**2 * (np.array([0.0, -9.81, 0.0]) + drag + strength * (anchored - current)) * weight
        for _ in range(8):
            current[:, :2] = anchored[:, :2]
            for a, b, length, wa, wb in constraints:
                delta = current[:, b] - current[:, a]
                correction = delta * (
                    1 - length / np.maximum(np.linalg.norm(delta, axis=-1, keepdims=True), 1e-8)
                )
                current[:, a] += wa * correction
                current[:, b] -= wb * correction
            local = (current[:, 2:] - PIVOT) @ r.T + PIVOT
            for center, radii in COLLIDERS:
                local = outside(local, center, radii)
            current[:, 2:] = outside((local - PIVOT) @ r + PIVOT, *STAND)

        if len(history) < len(keys) and step == keys[len(history)] * 4:
            history.append((current - PIVOT) @ r.T + PIVOT)
    return np.stack(history)


def transported(guides, frames, offsets, keys, turn):
    initial = unit(np.gradient(guides, axis=1))
    tangent = unit(np.gradient(frames, axis=2))
    axis = np.cross(initial[None], tangent)[:, :, None]
    cosine = np.sum(initial[None] * tangent, axis=-1)[:, :, None, :, None]
    swing = np.cross(axis, offsets[None])
    moves = offsets[None] + swing + np.cross(axis, swing) / np.maximum(1 + cosine, 0.01)
    points = frames[:, :, None] + moves
    points[:, :, :, 0] = guides[:, None, 0] + offsets[:, :, 0]
    for center, radii in COLLIDERS:
        points[:, :, :, 2:] = outside(points[:, :, :, 2:], center, radii)
    for key, frame in zip(keys, points):
        r = rotation(yaw(key / FPS) if turn else 0)
        world = (frame[:, :, 2:] - PIVOT) @ r + PIVOT
        frame[:, :, 2:] = (outside(world, *STAND) - PIVOT) @ r.T + PIVOT
    return points.reshape(len(frames), -1, POINTS, 3)


def write_scene(path, text, strands, colors, widths, keys, turn):
    layer = Sdf.Layer.CreateAnonymous(".usda")
    if not layer.ImportFromString(text):
        raise ValueError("Invalid hairstyle stage")
    stage = Usd.Stage.Open(layer)
    skin = UsdShade.Shader.Get(stage, "/Skin/P")
    reader = UsdShade.Shader.Define(stage, "/Skin/ScalpTint")
    reader.CreateIdAttr("UsdPrimvarReader_float3")
    reader.CreateInput("varname", Sdf.ValueTypeNames.Token).Set("displayColor")
    tint = reader.CreateOutput("result", Sdf.ValueTypeNames.Float3)
    skin.GetInput("base_color").ConnectToSource(tint)
    UsdShade.Material.Get(stage, "/Skin").GetPrim().CreateAttribute(
        "prism:subsurfaceUsesBase", Sdf.ValueTypeNames.Bool, custom=True
    ).Set(True)
    portrait = UsdGeom.Xform.Define(stage, "/Portrait")
    edit = Sdf.BatchNamespaceEdit()
    for prim in stage.GetPseudoRoot().GetChildren():
        if prim.IsA(UsdGeom.Mesh):
            edit.Add(prim.GetPath(), portrait.GetPath().AppendChild(prim.GetName()))
    if not layer.Apply(edit):
        raise ValueError("Could not assemble the portrait")
    groom = UsdGeom.BasisCurves.Define(stage, "/Portrait/HairGroom")
    groom.CreateTypeAttr("linear")
    groom.CreateCurveVertexCountsAttr([POINTS] * len(colors))
    groom.CreateWidthsAttr(Vt.FloatArray.FromNumpy(widths.astype(np.float32)))
    groom.SetWidthsInterpolation("varying")
    groom.CreateDisplayColorPrimvar("uniform").Set(Vt.Vec3fArray.FromNumpy(colors.astype(np.float32)))
    UsdShade.MaterialBindingAPI.Apply(groom.GetPrim()).Bind(UsdShade.Material.Get(stage, "/Fiber"))
    samples = groom.CreatePointsAttr()
    if turn:
        portrait.AddTranslateOp(opSuffix="pivot").Set(tuple(PIVOT))
        angle = portrait.AddRotateYOp()
        portrait.AddTranslateOp(opSuffix="pivot", isInverseOp=True)
    for key, frame in zip(keys, strands):
        samples.Set(Vt.Vec3fArray.FromNumpy(frame.reshape(-1, 3).astype(np.float32)), key)
        if turn:
            angle.Set(float(yaw(key / FPS)), key)
    if not layer.Export(str(path)):
        raise ValueError(f"Could not export {path}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source", required=True, type=Path)
    parser.add_argument("--output", required=True, type=Path)
    args = parser.parse_args()
    head, faces, eyes = load_head(args.source, neck=True)
    face, _ = face_meshes(head, faces, eyes)
    guides, offsets, colors, widths = groom(head, faces)

    # Tint the actual scalp to cover subpixel roots. The feathered hairline and
    # narrow side part stay on the skin, including when a lock lifts.
    radial = unit(head - ORIGIN)
    phi = np.arctan2(radial[:, 0], radial[:, 2])
    theta = np.arccos(np.clip(radial[:, 1], -1, 1))
    coverage = smooth((hairline(phi) - theta + 0.013 * np.sin(28 * phi)) / 0.145)
    part = 0.016 + 0.012 * np.sin(12 * head[:, 2])
    visible_part = 1 - smooth((np.abs(head[:, 0] - part) - 0.0015) / 0.006)
    coverage *= 1 - 0.85 * visible_part * smooth((head[:, 1] - 0.065) / 0.033)
    face[0].colors = np.asarray(SKIN_ALBEDO) * (1 - coverage[:, None]) + 0.36 * COLOR * coverage[:, None]
    stage = face_stage(face, lamps=LAMPS) + "\n" + material("Fiber", 0.37)
    stage += """
def Sphere "BustBase" (prepend apiSchemas = ["MaterialBindingAPI"]) {
    double radius = 1
    double3 xformOp:translate = (0, -0.163, -0.031)
    double3 xformOp:scale = (0.112, 0.035, 0.077)
    uniform token[] xformOpOrder = ["xformOp:translate", "xformOp:scale"]
    rel material:binding = </Bust>
}
"""
    stage += usd_material("Bust", (0.074, 0.079, 0.086), 0.66)
    stage = stage.replace(
        'upAxis = "Y"',
        f'upAxis = "Y"\n    startTimeCode = 0\n    endTimeCode = {FRAME_COUNT - 1}\n    timeCodesPerSecond = {FPS}',
    )
    folder = args.output.resolve() / "wavy"
    folder.mkdir(parents=True, exist_ok=True)
    keys = sorted(set(range(0, FRAME_COUNT, 2)) | {FRAME_COUNT - 1})
    metadata = {
        "style": "wavy",
        "fps": FPS,
        "frames": FRAME_COUNT,
        "keys": keys,
        "strands": len(colors),
        "controls_per_strand": POINTS,
        "rest_frame": 0,
    }
    for clip in ("wind", "turn"):
        frames = solve(guides, keys, clip == "turn")
        strands = transported(guides, frames, offsets, keys, clip == "turn")
        write_scene(folder / f"{clip}.usdc", stage, strands, colors, widths, keys, clip == "turn")
        if clip == "wind":
            write_scene(
                folder / "rest.usdc", stage, strands[:1], colors, widths, [Usd.TimeCode.Default()], False
            )
        segment = np.linalg.norm(np.diff(frames, axis=2), axis=-1)
        nominal = np.linalg.norm(np.diff(guides, axis=1), axis=-1)
        tips = np.linalg.norm(frames[:, :, -1] - frames[:1, :, -1], axis=-1)
        metadata[clip] = {
            "tip_travel_p95_mm": float(1000 * np.percentile(tips.max(axis=0), 95)),
            "edge_relative_error_p95": float(np.percentile(np.abs(segment / nominal - 1), 95)),
            "root_drift_mm": float(1000 * np.max(np.linalg.norm(strands[:, :, 0] - strands[0, :, 0], axis=-1))),
        }
    (folder / "fixture.json").write_text(json.dumps(metadata, indent=2) + "\n")
    print(json.dumps(metadata))


if __name__ == "__main__":
    main()
