"""Extract a single USD groom pose for the path-traced references without remeshing its strands."""

import argparse
import json
from pathlib import Path

import numpy as np
from pxr import Usd, UsdGeom, UsdShade


def shader_inputs(prim):
    binding = UsdShade.MaterialBindingAPI(prim).ComputeBoundMaterial()[0]
    surface = binding.GetSurfaceOutput()
    source_path = surface.GetAttr().GetConnections()[0].GetPrimPath()
    shader = UsdShade.Shader(prim.GetStage().GetPrimAtPath(source_path))
    names = {"base_color": "diffuseColor", "specular_roughness": "roughness", "specular_ior": "ior"}
    values = {}
    for prop in shader.GetInputs():
        value = prop.Get()
        if value is not None:
            name = prop.GetBaseName()
            values[names.get(name, name)] = list(value) if hasattr(value, "__len__") else value
    return values, prim.IsA(UsdGeom.BasisCurves)


def extract(stage, time):
    arrays = {}
    objects = []
    xforms = UsdGeom.XformCache(time)
    for prim in stage.GetPseudoRoot().GetChildren():
        kind = prim.GetTypeName()
        if kind not in ("Mesh", "BasisCurves", "Sphere", "SphereLight"):
            continue
        name = prim.GetName()
        transform = xforms.GetLocalToWorldTransform(prim)
        matrix = np.asarray(transform)
        obj = {"name": name, "kind": kind, "matrix": matrix.tolist()}
        if kind == "SphereLight":
            for prop in ("intensity", "color", "radius"):
                v = prim.GetAttribute(f"inputs:{prop}").Get()
                obj[prop] = list(v) if prop == "color" else v
        else:
            obj["inputs"], obj["fiber"] = shader_inputs(prim)
        if kind in ("Mesh", "BasisCurves"):
            count_name = "faceVertexCounts" if kind == "Mesh" else "curveVertexCounts"
            for prop in ("points", count_name):
                arrays[f"{name}.{prop}"] = np.asarray(prim.GetAttribute(prop).Get(time))
            color = prim.GetAttribute("primvars:displayColor").Get(time)
            if color is not None:
                obj["color"] = True
                arrays[f"{name}.color"] = np.asarray(color)
        if kind == "Mesh":
            for prop in ("faceVertexIndices", "normals"):
                arrays[f"{name}.{prop}"] = np.asarray(prim.GetAttribute(prop).Get(time))
        elif kind == "BasisCurves":
            arrays[f"{name}.widths"] = np.asarray(prim.GetAttribute("widths").Get(time))
        objects.append(obj)
    arrays["objects"] = np.asarray(json.dumps(objects))
    return arrays


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--frame", type=int, default=25)
    args = parser.parse_args()
    stage = Usd.Stage.Open(str(args.source))
    if not stage:
        parser.error(f"could not open {args.source}")
    np.savez_compressed(args.output, **extract(stage, Usd.TimeCode(args.frame)))


if __name__ == "__main__":
    main()
