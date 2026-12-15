"""Restore the six cutout materials of the FBX2glTF Bistro exterior in a new GLB."""

import argparse
import json
from pathlib import Path
import shutil
import struct


FOLIAGE = {
    "Foliage_Flowers.DoubleSided",
    "Foliage_Linde_Tree_Large_Orange_Leaves.DoubleSided",
    "Foliage_Linde_Tree_Large_Green_Leaves.DoubleSided",
    "Foliage_Ivy_leaf_a.DoubleSided",
    "Foliage_Bux_Hedges46.DoubleSided",
    "Foliage_Leaves.DoubleSided",
}


def restore_foliage(source: Path, destination: Path) -> None:
    with source.open("rb") as stream:
        header = struct.Struct("<4sIII4s")
        magic, version, length, size, kind = header.unpack(stream.read(header.size))
        if (magic, version, kind) != (b"glTF", 2, b"JSON") or length != source.stat().st_size:
            raise ValueError("Expected a complete GLB 2.0 file")
        document = json.loads(stream.read(size))
        materials = [m for m in document["materials"] if m.get("name") in FOLIAGE]
        if len(materials) != len(FOLIAGE) or {m["name"] for m in materials} != FOLIAGE:
            raise ValueError("Expected the six FBX2glTF Bistro exterior foliage materials")
        for material in materials:
            if material.get("alphaMode", "OPAQUE") != "OPAQUE" or "baseColorTexture" not in material.get("pbrMetallicRoughness", {}):
                raise ValueError(f"Unexpected base color or alpha mode for {material['name']}")
            material.update(alphaMode="MASK", alphaCutoff=0.5, doubleSided=True)

        # Only the JSON chunk changes. Stream the original geometry and DDS payload verbatim.
        encoded = json.dumps(document, separators=(",", ":"), ensure_ascii=False).encode()
        encoded += b" " * (-len(encoded) % 4)
        with destination.open("xb") as output:
            output.write(header.pack(magic, version, length - size + len(encoded), len(encoded), kind))
            output.write(encoded)
            shutil.copyfileobj(stream, output)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    parser.add_argument("destination", type=Path)
    args = parser.parse_args()
    restore_foliage(args.source, args.destination)
