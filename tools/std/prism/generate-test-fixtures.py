"""Generate small Prism decoder fixtures from repository-owned geometry.

Requires DracoPy 2.2.0, meshoptimizer 0.2.30a0, and NumPy. These packages are
used only to regenerate the checked-in fixtures; the Prism tests do not import
or invoke them.
"""

import base64
import json
import struct
from pathlib import Path

import DracoPy
import meshoptimizer
import numpy as np


ROOT = Path(__file__).resolve().parents[3]
FIXTURES = ROOT / "bin/std/modules/prism/tests/fixtures"


def write(path: Path, data: bytes) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(data)


def make_draco() -> None:
    positions = np.asarray(
        [
            [0, 0, 0],
            [1, 0, 0],
            [1, 1, 0],
            [0, 1, 0],
            [0.5, 0.5, 1],
        ],
        dtype=np.float64,
    )
    normals = np.asarray(
        [[0, 0, 1], [0, 0, 1], [0, 0, 1], [0, 0, 1], [0, 1, 0]],
        dtype=np.float64,
    )
    tex_coords = np.asarray(
        [[0, 0], [1, 0], [1, 1], [0, 1], [0.5, 0.5]], dtype=np.float64
    )
    indices = np.asarray(
        [[0, 1, 4], [1, 2, 4], [2, 3, 4], [3, 0, 4], [0, 3, 2], [0, 2, 1]],
        dtype=np.uint32,
    )
    encoded = DracoPy.encode(
        positions,
        indices,
        quantization_bits=14,
        compression_level=0,
        preserve_order=True,
        normals=normals,
        tex_coord=tex_coords,
    )

    reference = struct.pack("<III", len(positions), indices.size, 3)
    reference += positions.astype("<f4").tobytes()
    reference += normals.astype("<f4").tobytes()
    reference += tex_coords.astype("<f4").tobytes()
    reference += indices.astype("<u4").tobytes()
    write(FIXTURES / "drc/draco-cube.drc", encoded)
    write(FIXTURES / "bin/draco-cube.bin", reference)


def make_meshopt() -> None:
    positions = np.asarray([[0, 0, 0], [1, 0, 0], [0, 1, 0]], dtype="<f4")
    raw_positions = positions.tobytes()
    indices16 = np.asarray([0, 1, 2], dtype="<u2")
    indices32 = np.asarray([0, 1, 2], dtype="<u4")

    compressed = bytearray()
    fallback = bytearray()
    views = []

    def add_view(mode: str, values: bytes, stream: bytes, count: int, stride: int) -> None:
        fallback_offset = len(fallback)
        compressed_offset = len(compressed)
        fallback.extend(values)
        compressed.extend(stream)
        views.append(
            {
                "buffer": 0,
                "byteOffset": fallback_offset,
                "byteLength": len(values),
                "extensions": {
                    "KHR_meshopt_compression": {
                        "buffer": 1,
                        "byteOffset": compressed_offset,
                        "byteLength": len(stream),
                        "byteStride": stride,
                        "count": count,
                        "mode": mode,
                    }
                },
            }
        )

    meshoptimizer.encode_vertex_version(0)
    attr_v0 = meshoptimizer.encode_vertex_buffer(
        np.frombuffer(raw_positions, dtype=np.uint8), 3, 12
    )
    meshoptimizer.encode_vertex_version(1)
    attr_v1 = meshoptimizer.encode_vertex_buffer(
        np.frombuffer(raw_positions, dtype=np.uint8), 3, 12
    )
    add_view("ATTRIBUTES", raw_positions, attr_v0, 3, 12)
    add_view("ATTRIBUTES", raw_positions, attr_v1, 3, 12)

    for dtype, indices in (("<u2", indices16), ("<u4", indices32)):
        raw_indices = indices.tobytes()
        stride = np.dtype(dtype).itemsize
        add_view(
            "TRIANGLES",
            raw_indices,
            meshoptimizer.encode_index_buffer(indices, 3, 3),
            3,
            stride,
        )
        add_view(
            "INDICES",
            raw_indices,
            meshoptimizer.encode_index_sequence(indices, 3, 3),
            3,
            stride,
        )

    fallback_uri = "../bin/meshopt-cube-fallback.bin"
    compressed_uri = "../bin/meshopt-cube-compressed.bin"
    indices_view = 2
    document = {
        "asset": {"version": "2.0"},
        "extensionsUsed": ["KHR_meshopt_compression"],
        "buffers": [
            {"uri": fallback_uri, "byteLength": len(fallback)},
            {"uri": compressed_uri, "byteLength": len(compressed)},
        ],
        "bufferViews": views,
        "accessors": [
            {
                "bufferView": 0,
                "componentType": 5126,
                "count": 3,
                "type": "VEC3",
                "min": [0, 0, 0],
                "max": [1, 1, 0],
            },
            {
                "bufferView": indices_view,
                "componentType": 5123,
                "count": 3,
                "type": "SCALAR",
            },
        ],
        "meshes": [{"primitives": [{"attributes": {"POSITION": 0}, "indices": 1}]}],
        "nodes": [{"mesh": 0}],
        "scenes": [{"nodes": [0]}],
        "scene": 0,
    }
    write(FIXTURES / "bin/meshopt-cube-fallback.bin", bytes(fallback))
    write(FIXTURES / "bin/meshopt-cube-compressed.bin", bytes(compressed))
    write(FIXTURES / "gltf/meshopt-cube.gltf", json.dumps(document, indent=2).encode("ascii") + b"\n")


def make_animation() -> None:
    source = FIXTURES / "gltf/skin-eight-influences.gltf"
    document = json.loads(source.read_text(encoding="utf-8"))
    buffer = document["buffers"][0]
    data = bytearray(base64.b64decode(buffer["uri"].split(",", 1)[1]))
    time_offset = len(data)
    data.extend(struct.pack("<2f", 0, 1))
    value_offset = len(data)
    data.extend(struct.pack("<6f", 0, 0, 0, 0, 1, 0))

    document["bufferViews"].extend(
        [
            {"buffer": 0, "byteOffset": time_offset, "byteLength": 8},
            {"buffer": 0, "byteOffset": value_offset, "byteLength": 24},
        ]
    )
    document["accessors"].extend(
        [
            {
                "bufferView": 6,
                "componentType": 5126,
                "count": 2,
                "type": "SCALAR",
                "min": [0],
                "max": [1],
            },
            {"bufferView": 7, "componentType": 5126, "count": 2, "type": "VEC3"},
        ]
    )
    document["animations"] = [
        {
            "name": "JointMove",
            "samplers": [{"input": 6, "output": 7}],
            "channels": [
                {"sampler": 0, "target": {"node": 1, "path": "translation"}}
            ],
        }
    ]
    buffer["byteLength"] = len(data)
    buffer["uri"] = "data:application/octet-stream;base64," + base64.b64encode(data).decode("ascii")
    output = FIXTURES / "gltf/skin-eight-influences-animated.gltf"
    write(output, json.dumps(document, indent=2).encode("ascii") + b"\n")


if __name__ == "__main__":
    make_draco()
    make_meshopt()
    make_animation()
