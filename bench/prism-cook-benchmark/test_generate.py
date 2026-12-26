import json
from pathlib import Path
import tempfile
import unittest

import numpy as np

from generate import SEED, generate, sha256, validate_block, write_gltf


def read_asset(path):
    doc = json.loads(path.read_text(encoding='utf-8'))
    primitive, = doc['meshes'][0]['primitives']
    keys = dict(primitive['attributes'], indices=primitive['indices'])
    binary = path.parent / doc['buffers'][0]['uri']
    data = binary.read_bytes()
    if len(data) != doc['buffers'][0]['byteLength']:
        raise ValueError('glTF buffer length mismatch')
    arrays = {}
    for key, index in keys.items():
        accessor = doc['accessors'][index]
        view = doc['bufferViews'][accessor['bufferView']]
        width = 1 if accessor['type'] == 'SCALAR' else int(accessor['type'][-1])
        dtype = {5126: '<f4', 5125: '<u4'}[accessor['componentType']]
        array = np.frombuffer(data, dtype, accessor['count'] * width, view['byteOffset'])
        arrays[key] = array if width == 1 else array.reshape((-1, width))
    return doc, primitive, arrays


class RuinedArch(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.base, cls.stats, _ = generate(100_000, False)
        cls.extended, _, _ = generate(100_000, True)

    def test_seed_and_topology(self):
        self.assertEqual(SEED, 132947)
        self.assertEqual(self.stats['welded_vertices'], 50_070)
        self.assertGreater(self.stats['seam_vertices'], 5000)
        self.assertGreater(self.stats['minimum_triangle_area_m2'], 0)

    def test_roundtrip_and_variant(self):
        with tempfile.TemporaryDirectory() as temp:
            base_path = Path(temp) / 'base.gltf'
            extended_path = Path(temp) / 'extended.gltf'
            write_gltf(base_path, self.base)
            write_gltf(extended_path, self.extended)
            doc, primitive, base = read_asset(base_path)
            _, _, extended = read_asset(extended_path)
            self.assertEqual(doc['nodes'], [{'mesh': 0, 'name': 'Ruined stone arch'}])
            self.assertEqual(primitive['mode'], 4)
            self.assertEqual(doc['materials'][primitive['material']]['alphaMode'], 'OPAQUE')
            self.assertEqual(len(base['indices']), 300_000)
            self.assertLess(base['indices'].max(), len(base['POSITION']))
            np.testing.assert_allclose(np.linalg.norm(base['NORMAL'], axis=1), 1, atol=2e-7)
            for key, array in base.items():
                np.testing.assert_array_equal(array, extended[key])
            self.assertTrue(np.all((extended['COLOR_0'] >= 0) & (extended['COLOR_0'] <= 1)))
            self.assertTrue(np.all((extended['TEXCOORD_1'] >= 0) & (extended['TEXCOORD_1'] <= 1)))
            self.assertFalse(np.array_equal(extended['TEXCOORD_1'], base['TEXCOORD_0']))
            files = [base_path, base_path.with_suffix('.bin')]
            hashes = [sha256(path) for path in files]
            replay, _, _ = generate(100_000, False)
            repeat = Path(temp) / 'repeat'
            repeat.mkdir()
            write_gltf(repeat / base_path.name, replay)
            self.assertEqual(hashes, [sha256(repeat / path.name) for path in files])

    def test_rejects_bad_topology(self):
        position = np.array(((0, 0, 0), (1, 0, 0), (0, 1, 0), (0, 0, 1)), dtype=np.float32)
        faces = np.array(((0, 2, 1), (0, 1, 3), (0, 3, 2), (1, 2, 3)))
        uv = np.zeros((4, 2))
        validate_block(position, faces, np.arange(4), uv)
        cases = (
            ([[0, 2, 4], *faces[1:]], 'index outside'),
            ([[0, 0, 1], *faces[1:]], 'repeated index'),
            ([faces[1], *faces[1:]], 'duplicate triangle'),
            (faces[:, ::-1], 'inward'),
            (faces[[1, 2, 3]], 'non-manifold'),
            ([faces[0][::-1], *faces[1:]], 'inconsistently oriented'),
        )
        for bad, reason in cases:
            with self.subTest(reason=reason), self.assertRaisesRegex(ValueError, reason):
                validate_block(position, np.array(bad), np.arange(4), uv)


if __name__ == '__main__':
    unittest.main()
