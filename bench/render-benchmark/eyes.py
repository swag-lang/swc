"""The layered eye used by the face fixture and its optical comparison."""

import math

import numpy as np

from organic import tuple_text, usd_material


GLOBE_RADIUS = 0.012
CORNEA_RADIUS = 0.0078
LIMBUS_RADIUS = 0.0059
CORNEA_MAX_PATH = 0.008
PUPIL_RADIUS = 0.0020
CORNEA_IOR = 1.376
CORNEA_ROUGHNESS = 0.045
SCLERA_COLOR = (0.66, 0.60, 0.55)
PUPIL_COLOR = (0.007, 0.005, 0.004)
LIMBUS_Z = math.sqrt(GLOBE_RADIUS**2 - LIMBUS_RADIUS**2)
IRIS_Z = LIMBUS_Z - 0.0015
CORNEA_CENTER = LIMBUS_Z - math.sqrt(CORNEA_RADIUS**2 - LIMBUS_RADIUS**2)


def revolved(profile, colors=None, sides=48):
    """Mesh a profile of (radius, depth, radial normal, axial normal), front first."""
    angles = np.arange(sides) * (2 * math.pi / sides)
    points, normals, triangles, painted = [], [], [], []
    previous = []
    for number, (radius, depth, radial, axial) in enumerate(profile):
        azimuth = angles if radius > 0 else angles[:1]
        ring = list(range(len(points), len(points) + len(azimuth)))
        radial_point = np.column_stack((np.cos(azimuth), np.sin(azimuth)))
        points.extend(np.column_stack((radius * radial_point, np.full(len(azimuth), depth))))
        normals.extend(np.column_stack((radial * radial_point, np.full(len(azimuth), axial))))
        if colors is not None:
            painted.extend(colors(number, azimuth))
        if previous:
            for i in range(sides):
                j = (i + 1) % sides
                if len(ring) > 1:
                    triangles.append((previous[i % len(previous)], ring[i], ring[j]))
                if len(previous) > 1:
                    triangles.append((previous[i], ring[j % len(ring)], previous[j]))
        previous = ring
    return np.array(points), np.array(normals), np.array(triangles), np.array(painted)


def spherical_profile(radius, center, angles):
    for angle in angles:
        radial, axial = math.sin(angle), math.cos(angle)
        yield 0 if angle == math.pi else radius * radial, center + radius * axial, radial, axial


def iris_colors(ring, azimuth):
    fibers = 0.74 + 0.13 * np.sin(23 * azimuth + ring * 0.46) + 0.10 * np.cos(13 * azimuth - ring * 0.37)
    hazel = np.array((0.23, 0.128, 0.064))
    limbus = (1, 1, 1, 1, 1, 0.60, 0.28)[ring]
    return fibers[:, None] * hazel * limbus


def iris_detail(ring, azimuth):
    """Color the collarette, irregular radial stroma and dark limbal rim."""
    r = ring / 26
    warp = azimuth + 0.032 * np.sin(7 * azimuth + 4 * r) + 0.012 * np.sin(19 * azimuth - 11 * r)
    fibers = 0.66 + 0.22 * np.cos(29 * warp + 12 * r) + 0.12 * np.cos(43 * warp - 7 * r)
    sectors = 0.62 + 0.20 * np.sin(9 * azimuth + 0.7) + 0.18 * np.sin(17 * azimuth - 4 * r)
    ridge = 0.23 + 0.047 * np.sin(13 * azimuth) + 0.024 * np.cos(20 * azimuth)
    collarette = np.exp(-((r - ridge) / 0.07)**2)
    inner = np.exp(-((r - 0.20) / 0.31)**2)
    outer = np.array((0.095, 0.24, 0.185))
    inner_color = np.array((0.43, 0.245, 0.070))
    stroma = (outer + inner * (inner_color - outer)) * (0.50 + 0.49 * fibers * sectors)[:, None]
    stroma += (collarette * fibers)[:, None] * (0.107, 0.058, 0.024)
    rim_start = 0.79 + 0.022 * np.sin(8 * azimuth + 0.5) + 0.015 * np.cos(15 * azimuth)
    rim = np.clip((r - rim_start) / 0.17, 0, 1)
    rim *= rim * (3 - 2 * rim)
    return stroma * (1 - 0.93 * rim[:, None])


def detailed_iris():
    radii = np.linspace(PUPIL_RADIUS, LIMBUS_RADIUS + 0.00025, 27)
    r = (radii - radii[0]) / (radii[-1] - radii[0])
    # Keep both seams on the receiving plane with the stroma in shallow relief.
    depth = 0.00015 * np.sin(np.pi * r) + 0.00011 * np.exp(-((r - 0.24) / 0.13)**2) * np.sin(np.pi * r)
    slope = np.gradient(depth, radii)
    axis = 1 / np.hypot(slope, 1)
    return revolved(zip(radii, IRIS_Z + depth, -slope * axis, axis), iris_detail, sides=96)


def eye_meshes(detailed=False):
    """The visible surface and the opaque iris, pupil and sclera it encloses."""
    globe_angle = math.asin(LIMBUS_RADIUS / GLOBE_RADIUS)
    cornea_angle = math.asin(LIMBUS_RADIUS / CORNEA_RADIUS)
    globe = list(spherical_profile(GLOBE_RADIUS, 0, np.linspace(globe_angle, math.pi, 16)))
    globe.insert(0, (LIMBUS_RADIUS + 0.00025, IRIS_Z, -0.98, 0.20))
    iris_radii = np.linspace(PUPIL_RADIUS, LIMBUS_RADIUS + 0.00025, 7)
    sides = 96 if detailed else 48
    yield "Sclera", revolved(globe, sides=sides)
    yield "Iris", detailed_iris() if detailed else revolved([(radius, IRIS_Z, 0, 1) for radius in iris_radii], iris_colors)
    yield "Pupil", revolved([(0, IRIS_Z, 0, 1), (PUPIL_RADIUS, IRIS_Z, 0, 1)], sides=sides)
    yield "Cornea", revolved(spherical_profile(CORNEA_RADIUS, CORNEA_CENTER, np.linspace(0, cornea_angle, 10)), sides=sides)


def eye_materials(planar=True, detailed=False, caustic=None):
    guide = "\n    custom bool prism:refractionPlane = true" if planar else ""
    pupil = "float inputs:specular_weight = 0"
    optics = ""
    if caustic is not None:
        optics = f'''custom float prism:irisCorneaRadius = {CORNEA_RADIUS}
    custom float prism:irisCorneaCenterZ = {CORNEA_CENTER - IRIS_Z}
    custom float prism:irisApertureRadius = {LIMBUS_RADIUS}
    custom float prism:irisCaustic = {caustic}'''
    iris = f'''def Material "Iris" {{
    {optics}
    token outputs:surface.connect = </Iris/P.outputs:out>
    def Shader "P" {{
        uniform token info:id = "ND_open_pbr_surface_surfaceshader"
        float inputs:specular_weight = 0
        float inputs:specular_ior = {CORNEA_IOR}
        color3f inputs:base_color.connect = </Iris/Color.outputs:result>
    }}
    def Shader "Color" {{
        uniform token info:id = "UsdPrimvarReader_float3"
        token inputs:varname = "displayColor"
        float3 outputs:result
    }}
}}''' if detailed else None
    return [usd_material("Sclera", SCLERA_COLOR, 0.38, body="float inputs:specular_weight = 0.3"),
            usd_material("Pupil", PUPIL_COLOR, 0.7, CORNEA_IOR if detailed else 1.5, body=pupil, custom=optics),
            usd_material("Cornea", (1, 1, 1), CORNEA_ROUGHNESS, CORNEA_IOR,
                         body="float inputs:transmission_weight = 1",
                         custom=f"custom float prism:thickness = {CORNEA_MAX_PATH}" + guide),
            iris or """def Material "Iris" {
    token outputs:surface.connect = </Iris/P.outputs:surface>
    def Shader "P" {
        uniform token info:id = "UsdPreviewSurface"
        float inputs:roughness = 0.65
        color3f inputs:diffuseColor.connect = </Iris/Color.outputs:result>
    }
    def Shader "Color" {
        uniform token info:id = "UsdPrimvarReader_float3"
        token inputs:varname = "displayColor"
        float3 outputs:result
    }
}"""]


def eye_prims(suffix, center, meshes):
    plane = np.asarray(center) + (0, 0, IRIS_Z)
    for material, (points, normals, triangles, colors) in meshes:
        painted = ('\n    color3f[] primvars:displayColor = [' + ", ".join(map(tuple_text, colors))
                   + '] (interpolation = "vertex")') if len(colors) else ""
        yield f'''def Mesh "{material}{suffix}" (prepend apiSchemas = ["MaterialBindingAPI"]) {{
    uniform token subdivisionScheme = "none"
    int[] faceVertexCounts = [{", ".join(["3"] * len(triangles))}]
    int[] faceVertexIndices = [{", ".join(map(str, triangles.ravel()))}]
    double3 xformOp:translate = {tuple_text(plane)}
    uniform token[] xformOpOrder = ["xformOp:translate"]
    point3f[] points = [{", ".join(map(tuple_text, points - (0, 0, IRIS_Z)))}]
    normal3f[] normals = [{", ".join(map(tuple_text, normals))}] (interpolation = "vertex"){painted}
    rel material:binding = </{material}>
}}'''
