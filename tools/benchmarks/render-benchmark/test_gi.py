"""Tests the global-illumination fixtures: the camera and rig math shared by both renderers, the glTF conversion
of the path tracer and the radiance scores; and the manifest's reference defects, as the report and `compare` treat
them. Mitsuba is not needed.

Run: python3 tools/benchmarks/render-benchmark/test_gi.py
"""

import base64
import json
import math
from pathlib import Path
import sys
import tempfile
import unittest
import unittest.mock

import numpy as np

sys.path.insert(0, str(Path(__file__).parent))
import benchimage  # noqa: E402
import gireference  # noqa: E402
import run  # noqa: E402


def embedded_gltf(nodes, positions, indices, normals=None, texcoords=None, materials=None):
    """Returns a glTF document with one triangle mesh whose buffer is embedded as a data URI."""
    blobs, views, accessors = [], [], []

    def add(values, dtype, kind, component):
        data = np.asarray(values, dtype).tobytes()
        offset = sum(len(blob) for blob in blobs)
        blobs.append(data + b"\0" * (-len(data) % 4))
        views.append({"buffer": 0, "byteOffset": offset, "byteLength": len(data)})
        accessor = {"bufferView": len(views) - 1, "componentType": component, "count": len(values), "type": kind}
        accessors.append(accessor)
        return len(accessors) - 1

    attributes = {"POSITION": add(positions, "<f4", "VEC3", 5126)}
    if normals is not None:
        attributes["NORMAL"] = add(normals, "<f4", "VEC3", 5126)
    if texcoords is not None:
        attributes["TEXCOORD_0"] = add(texcoords, "<f4", "VEC2", 5126)
    primitive = {"attributes": attributes, "indices": add(indices, "<u2", "SCALAR", 5123)}
    if materials:
        primitive["material"] = 0
    data = b"".join(blobs)
    return {"asset": {"version": "2.0"}, "scene": 0, "scenes": [{"nodes": list(range(len(nodes)))}], "nodes": nodes,
            "meshes": [{"primitives": [primitive]}], "materials": materials or [], "accessors": accessors,
            "bufferViews": views,
            "buffers": [{"byteLength": len(data),
                         "uri": "data:application/octet-stream;base64," + base64.b64encode(data).decode()}]}


class GltfFolder:
    """Writes a glTF document and its buffer as files of a temporary folder."""

    def __init__(self, document):
        self.directory = tempfile.TemporaryDirectory()
        self.folder = Path(self.directory.name)
        buffer = document["buffers"][0]
        data = base64.b64decode(buffer["uri"].split(",", 1)[1])
        (self.folder / "scene bin.bin").write_bytes(data)
        buffer["uri"] = "scene%20bin.bin"
        self.path = self.folder / "scene.gltf"
        self.path.write_text(json.dumps(document), encoding="utf-8")

    def __enter__(self):
        return self.path

    def __exit__(self, *_):
        self.directory.cleanup()


TRIANGLE = [[0, 0, 0], [1, 0, 0], [0, 1, 0]]


class CameraTest(unittest.TestCase):
    def test_spherical_direction_axes(self):
        np.testing.assert_allclose(run.spherical_direction(0, 0), [0, 0, 1], atol=1e-12)
        np.testing.assert_allclose(run.spherical_direction(90, 0), [1, 0, 0], atol=1e-12)
        np.testing.assert_allclose(run.spherical_direction(0, 90), [0, 1, 0], atol=1e-12)
        np.testing.assert_allclose(run.spherical_direction(-30, 15),
                                   [math.cos(math.radians(15)) * math.sin(math.radians(-30)), math.sin(math.radians(15)),
                                    math.cos(math.radians(15)) * math.cos(math.radians(-30))])

    def test_orbit_from_eye_inverts_the_orbit(self):
        target = np.array([1.5, -2.0, 0.25])
        for yaw, pitch, distance in ((-30, 15, 4), (170, -40, 0.5), (90, 80, 12)):
            eye = target + run.spherical_direction(yaw, pitch) * distance
            found = run.orbit_from_eye(eye, target)
            self.assertAlmostEqual(found[0], distance, places=9)
            self.assertAlmostEqual(found[1], yaw, places=9)
            self.assertAlmostEqual(found[2], pitch, places=9)

    def test_orbit_from_eye_rejects_a_point(self):
        with self.assertRaises(ValueError):
            run.orbit_from_eye([1, 2, 3], [1, 2, 3])

    def test_camera_from_eye_keeps_the_eye(self):
        manifest = {"camera": {"fit": "bounds", "yaw": -30, "pitch": 15, "verticalFov": 45, "margin": 1.1}}
        scene = {"name": "s", "variant": "v", "camera": {"eye": [-9.5, 1.5, -3.8], "target": [8, 1.8, -3.8],
                                                        "verticalFov": 60, "radius": 25}}
        camera = run.resolve_camera(manifest, scene, Path("unused"))
        np.testing.assert_allclose(camera["eye"], [-9.5, 1.5, -3.8], atol=1e-5)
        self.assertEqual(camera["verticalFov"], 60)
        distance = math.dist([-9.5, 1.5, -3.8], [8, 1.8, -3.8])
        self.assertAlmostEqual(camera["far"], distance + 50, places=5)
        self.assertAlmostEqual(camera["near"], camera["far"] * 0.001, places=6)

    def test_default_camera_is_unchanged(self):
        manifest = {"camera": {"fit": "bounds", "yaw": -30, "pitch": 15, "verticalFov": 45, "margin": 1.1}}
        scene = {"name": "s", "variant": "v", "camera": {"target": [0, 0, 0], "radius": 1}}
        camera = run.resolve_camera(manifest, scene, Path("unused"))
        self.assertEqual((camera["yaw"], camera["pitch"]), (-30, 15))
        self.assertIsInstance(camera["yaw"], int)


class RigTest(unittest.TestCase):
    def test_exposure_matches_prism(self):
        # Prism.Exposure.fromEv100: 1 / (1.2 * 2^ev100).
        self.assertAlmostEqual(run.exposure_scale(0), 1 / 1.2)
        self.assertAlmostEqual(run.exposure_scale(14), 1 / (1.2 * 16384))
        self.assertAlmostEqual(run.exposure_scale(14, 2), 4 / (1.2 * 16384))

    def test_resolve_rig(self):
        rig = run.resolve_rig({"name": "noon", "sun": {"azimuth": 90, "elevation": 30, "illuminance": 1000,
                                                       "color": [1, 0.5, 0.25], "angularDiameter": 0},
                               "sky": {"radiance": [1, 2, 3]}, "exposure": {"ev100": 10}})
        np.testing.assert_allclose(rig["sun"]["direction"], [math.cos(math.radians(30)), 0.5, 0], atol=1e-6)
        self.assertEqual(rig["points"], [])
        self.assertEqual(rig["sky"]["radiance"], [1.0, 2.0, 3.0])

    def test_sun_disk_is_refused(self):
        with self.assertRaises(ValueError):
            run.resolve_rig({"name": "x", "sun": {"azimuth": 0, "elevation": 45, "illuminance": 1, "color": [1, 1, 1],
                                                  "angularDiameter": 0.53}, "sky": {"radiance": [0, 0, 0]}})

    def test_rig_arguments(self):
        job = {"rig": {"name": "r", "sky": {"radiance": [1.0, 2.0, 3.0]},
                       "sun": {"direction": [0.0, 1.0, 0.0], "illuminance": 100.0, "color": [1.0, 0.5, 0.25]},
                       "points": [{"position": [1.0, 2.0, 3.0], "intensity": 10.0, "color": [1.0, 1.0, 0.5]}]},
               "exposure": 0.5}
        arguments = run.rig_arguments(job, [-3, 0, 3])
        self.assertEqual(arguments, ["-sky", "1.0", "2.0", "3.0", "-exposure", "0.5", "-stops", "-3.0", "0.0", "3.0",
                                     "-sun", "0.0", "1.0", "0.0", "100.0", "50.0", "25.0",
                                     "-points", "1.0", "2.0", "3.0", "10.0", "10.0", "5.0"])

    def test_manifest_fixtures_resolve(self):
        manifest = run.load_manifest()
        for fixture in manifest["gi"]["fixtures"]:
            scene = run.fixture_scene(manifest, fixture)
            self.assertIn(scene["entry"], scene["files"])
            for rig in fixture["rigs"]:
                run.resolve_rig(rig)
            names = {rig["name"] for rig in fixture["rigs"]}
            for first, second in fixture.get("responses", []):
                self.assertIn(first, names)
                self.assertIn(second, names)


    def test_generated_fixture_matches_the_cache_digest(self):
        manifest = run.load_manifest()
        with tempfile.TemporaryDirectory() as directory:
            corpus = Path(directory)
            for fixture in manifest["gi"]["fixtures"]:
                if "generated" not in fixture:
                    continue
                scene = run.fixture_scene(manifest, fixture)
                run.prepare_generated_scene(corpus, scene)
                entry = corpus / run.scene_key(scene) / scene["entry"]
                self.assertEqual(run.file_sha256(entry), scene["files"][scene["entry"]])
                meshes = list(gireference.world_primitives(gireference.gltf_document(entry), entry.parent))
                self.assertGreaterEqual(len(meshes), 5)
                self.assertTrue(all(len(mesh["indices"]) == 2 for mesh in meshes))

    def test_skylight_rooms_face_inward(self):
        manifest = run.load_manifest()
        center = np.array([0, 1, 0])
        with tempfile.TemporaryDirectory() as directory:
            corpus = Path(directory)
            for name in ("sky-aperture", "sky-sealed"):
                fixture = next(f for f in manifest["gi"]["fixtures"] if f["name"] == name)
                scene = run.fixture_scene(manifest, fixture)
                run.prepare_generated_scene(corpus, scene)
                entry = corpus / run.scene_key(scene) / scene["entry"]
                for mesh in gireference.world_primitives(gireference.gltf_document(entry), entry.parent):
                    a, b, c = mesh["positions"][mesh["indices"]].transpose(1, 0, 2)
                    inward = center - a
                    self.assertTrue(np.all(np.sum(np.cross(b - a, c - a) * inward, axis=1) > 0), name)
                    self.assertTrue(np.all(mesh["normals"] @ inward[0] > 0), name)


class ReferenceDefectTest(unittest.TestCase):
    SKINNED = {("RiggedFigure", "glTF-Binary"), ("BrainStem", "glTF-Binary"), ("BrainStem", "glTF-Meshopt"),
               ("CesiumMan", "glTF-Binary")}

    def test_manifest_flags_the_skinned_scenes(self):
        manifest = run.load_manifest()
        flagged = {(scene["name"], scene["variant"]) for scene in manifest["scenes"]
                   if run.reference_defect(manifest, scene)}
        self.assertEqual(flagged, self.SKINNED)
        for scene in manifest["scenes"]:
            if "referenceDefect" in scene:
                self.assertIn(scene["referenceDefect"], manifest["referenceDefects"])

    def test_defect_lapses_with_another_reference_version(self):
        manifest = run.load_manifest()
        scene = next(s for s in manifest["scenes"] if s["name"] == "CesiumMan")
        self.assertEqual(run.reference_defect(manifest, scene)["name"], "skinned-normals")
        for package in manifest["reference"]["packages"]:
            if package["name"] == "@khronosgroup/gltf-viewer":
                package["version"] = "9.9.9"
        self.assertIsNone(run.reference_defect(manifest, scene))

    @staticmethod
    def result(name, flip, defect=False):
        result = {"scene": name, "variant": "glTF-Binary", "tier": "animation", "status": "ok",
                  "metrics": {"flip": flip, "flip_covered": flip, "ssim": 0.99, "psnr": 40, "iou": 0.99},
                  "frame_median_us": 1000}
        if defect:
            result["reference_defect"] = {"name": "skinned-normals", "description": "wrong normals"}
        return result

    def test_tier_means_leave_flagged_scenes_out(self):
        summary = run.tier_summary([self.result("Fox", 0.01), self.result("CesiumMan", 0.05, True)])
        self.assertEqual((summary["scenes"], summary["ok"], summary["scored"], summary["flagged"]), (2, 2, 1, 1))
        self.assertEqual(summary["flip"], 0.01)

    def test_compare_flags_instead_of_regressing(self):
        with tempfile.TemporaryDirectory() as folder:
            old, new = Path(folder) / "old.json", Path(folder) / "new.json"
            old.write_text(json.dumps({"results": [self.result("Fox", 0.01), self.result("CesiumMan", 0.01)]}))
            new.write_text(json.dumps({"results": [self.result("Fox", 0.01), self.result("CesiumMan", 0.05, True)]}))
            arguments = ["compare", str(old), str(new)]
            for extra, expected in (([], 0), (["--include-reference-defects"], 1)):
                with unittest.mock.patch.object(sys, "argv", ["run.py", *arguments, *extra]), \
                        unittest.mock.patch("builtins.print"):
                    self.assertEqual(run.main(), expected)


class ProfileReportTest(unittest.TestCase):
    def test_compare_matches_passes_and_reports_p95(self):
        old = {"scene": "Fox", "variant": "glTF-Binary", "status": "ok"}
        old["profile"] = {"gpu_timed": True, "gpu": {"median": 20, "p95": 24},
                          "passes": {"forward": {"median": 10, "p95": 12}}}
        new = {**old, "profile": {**old["profile"],
                                 "passes": {"forward": {"median": 10, "p95": 16},
                                            "output": {"median": 0.1, "p95": 0.2}}}}
        with tempfile.TemporaryDirectory() as folder:
            old_path, new_path = Path(folder) / "old.json", Path(folder) / "new.json"
            old_path.write_text(json.dumps({"results": [old]}))
            new_path.write_text(json.dumps({"results": [new]}))
            arguments = ["run.py", "compare", str(old_path), str(new_path)]
            with unittest.mock.patch.object(sys, "argv", arguments), unittest.mock.patch("builtins.print"):
                self.assertEqual(run.main(), 0)
            with unittest.mock.patch.object(sys, "argv", [*arguments, "--passes"]), \
                    unittest.mock.patch("builtins.print") as output:
                self.assertEqual(run.main(), 1)
                output.assert_any_call("regressed Fox/glTF-Binary: forward p95 12.00 ms -> 16.00 ms")

    def test_report_lists_all_passes_and_escapes_names(self):
        timing = {"median": 1, "p95": 2.5}
        profile = {"gpu_timed": True, "gpu": timing, "cpu": timing,
                   "passes": dict.fromkeys(("forward", "depth", "output", "a<b"), timing), "jobs": {}}
        cost = run.format_cost(profile)
        self.assertIn("GPU 1.00 / 2.50", cost)
        self.assertIn("a&lt;b 1.00 / 2.50", cost)

    def test_report_shows_opt_in_pipeline_counters(self):
        timing = {"median": 1, "p95": 2.5}
        counters = {"inputPrimitives": 12, "vertexInvocations": 24, "clippingInvocations": 12,
                    "clippingPrimitives": 12, "fragmentInvocations": 2132, "computeInvocations": 0}
        profile = {"gpu_timed": True, "gpu": timing, "cpu": timing, "passes": {}, "jobs": {},
                   "pipeline_statistics": [{"name": "a<b", "queue": 0, "counters": counters}]}
        cost = run.format_cost(profile)
        self.assertIn("a&lt;b (Graphics)", cost)
        self.assertIn("2,132 fragment invocations", cost)


class ConversionTest(unittest.TestCase):
    def test_node_transform_and_normals(self):
        # Scale X by 2, then translate: positions move, normals follow the inverse transpose.
        normals = [[1, 1, 0], [1, 1, 0], [1, 1, 0]]
        document = embedded_gltf([{"mesh": 0, "scale": [2, 1, 1], "translation": [0, 0, 5]}], TRIANGLE, [0, 1, 2],
                                  normals=normals)
        with GltfFolder(document) as path:
            primitives = gireference.world_primitives(gireference.gltf_document(path), path.parent)
        self.assertEqual(len(primitives), 1)
        primitive = primitives[0]
        np.testing.assert_allclose(primitive["positions"], [[0, 0, 5], [2, 0, 5], [0, 1, 5]])
        np.testing.assert_allclose(primitive["normals"], np.tile([1, 2, 0], (3, 1)) / math.sqrt(5))
        np.testing.assert_array_equal(primitive["indices"], [[0, 1, 2]])
        np.testing.assert_array_equal(primitive["texcoords"], np.zeros((3, 2)))
        self.assertIsNone(primitive["material"])

    def test_mirrored_node_reverses_the_winding(self):
        document = embedded_gltf([{"mesh": 0, "scale": [-1, 1, 1]}], TRIANGLE, [0, 1, 2])
        with GltfFolder(document) as path:
            primitive = gireference.world_primitives(gireference.gltf_document(path), path.parent)[0]
        np.testing.assert_array_equal(primitive["indices"], [[2, 1, 0]])
        # Computed normals face the side the reversed winding makes front: +Z mirrored stays +Z.
        np.testing.assert_allclose(primitive["normals"], np.tile([0, 0, 1], (3, 1)))

    def test_child_nodes_compose(self):
        document = embedded_gltf([{"children": [1], "translation": [1, 0, 0]},
                                  {"mesh": 0, "rotation": [0, math.sin(math.pi / 4), 0, math.cos(math.pi / 4)]}],
                                 TRIANGLE, [0, 1, 2], texcoords=[[0, 0], [1, 0], [0, 1]])
        document["scenes"][0]["nodes"] = [0]
        with GltfFolder(document) as path:
            primitive = gireference.world_primitives(gireference.gltf_document(path), path.parent)[0]
        # A quarter turn about +Y sends +X to -Z.
        np.testing.assert_allclose(primitive["positions"], [[1, 0, 0], [1, 0, -1], [1, 1, 0]], atol=1e-6)
        np.testing.assert_allclose(primitive["texcoords"], [[0, 0], [1, 0], [0, 1]])

    def test_interleaved_and_normalized_accessors(self):
        data = np.array([[0, 255, 7, 0], [128, 0, 9, 0]], np.uint8).tobytes()
        document = {"buffers": [{"byteLength": len(data)}], "binary": data,
                    "bufferViews": [{"buffer": 0, "byteLength": len(data), "byteStride": 4}],
                    "accessors": [{"bufferView": 0, "componentType": 5121, "normalized": True, "count": 2, "type": "VEC2"},
                                  {"bufferView": 0, "byteOffset": 2, "componentType": 5121, "count": 2, "type": "SCALAR"}]}
        np.testing.assert_allclose(gireference.accessor_array(document, Path("."), 0), [[0, 1], [128 / 255, 0]])
        np.testing.assert_array_equal(gireference.accessor_array(document, Path("."), 1), [[7], [9]])

    def test_material_defaults_and_textures(self):
        document = {"textures": [{"source": 3}, {"source": 1}],
                    "materials": [{"pbrMetallicRoughness": {"baseColorTexture": {"index": 0}, "metallicFactor": 0},
                                   "normalTexture": {"index": 1, "scale": 0.5}, "alphaMode": "MASK",
                                   "doubleSided": True}]}
        spec = gireference.material_spec(document, 0)
        self.assertEqual(spec["baseColorTexture"], 3)
        self.assertEqual(spec["normalTexture"], 1)
        self.assertEqual(spec["normalScale"], 0.5)
        self.assertEqual(spec["metallicFactor"], 0.0)
        self.assertEqual(spec["roughnessFactor"], 1.0)
        self.assertEqual(spec["baseColorFactor"], [1, 1, 1, 1])
        self.assertEqual((spec["alphaMode"], spec["alphaCutoff"], spec["doubleSided"]), ("MASK", 0.5, True))
        default = gireference.material_spec(document, None)
        self.assertEqual((default["alphaMode"], default["metallicFactor"], default["baseColorTexture"]),
                         ("OPAQUE", 1.0, None))

    def test_mask_opacity(self):
        opacity = gireference.mask_opacity([[0.2, 0.6], [1.0, 0.5]], 0.9, 0.5)
        np.testing.assert_array_equal(opacity, [[0, 1], [1, 0]])
        self.assertEqual(opacity.dtype, np.float32)


class RadianceTest(unittest.TestCase):
    def test_dark_reference_reports_absolute_leakage(self):
        black = np.zeros((16, 16, 3))
        observed = black + 0.01
        expected = {"full": black + 1e-8, "direct": black, "display": black}
        prism = {"full": observed, "direct": black, "display": benchimage.tone_map(observed)}
        metrics, _ = run.gi_score(prism, expected, [-9, 0, 9])
        self.assertAlmostEqual(metrics["indirect_rel"], 0.01)
        self.assertIsNone(metrics["indirect_ratio"])
        json.dumps(metrics, allow_nan=False)

    def test_dark_reference_noise_uses_absolute_radiance(self):
        black = np.zeros((16, 16, 3))
        with tempfile.TemporaryDirectory() as directory:
            folder = Path(directory)
            benchimage.write_pfm(folder / "full.even.pfm", black + 1e-8)
            benchimage.write_pfm(folder / "full.odd.pfm", black + 2e-8)
            benchimage.write_pfm(folder / "direct.even.pfm", black)
            benchimage.write_pfm(folder / "direct.odd.pfm", black)
            self.assertEqual(run.gi_noise(folder, run.gi_radiance_floor([-9, 0, 9])),
                             {"noise": 0.0, "noiseDirect": 0.0, "noiseIndirect": 0.0})

    def test_pfm_round_trip(self):
        image = np.random.default_rng(5).random((7, 5, 3)) * 1000
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "image.pfm"
            benchimage.write_pfm(path, image)
            self.assertTrue(path.read_bytes().startswith(b"PF\n5 7\n-1.0\n"))
            np.testing.assert_allclose(benchimage.read_pfm(path), image.astype(np.float32))

    def test_pbr_neutral(self):
        # Below the compression the curve only removes the small toe offset.
        np.testing.assert_allclose(benchimage.pbr_neutral(np.array([0.5, 0.4, 0.3])), [0.46, 0.36, 0.26])
        dark = np.array([0.01, 0.02, 0.03])
        np.testing.assert_allclose(benchimage.pbr_neutral(dark), dark - (0.01 - 6.25 * 0.01 ** 2))
        # Highlights roll off below one and keep their order.
        values = benchimage.pbr_neutral(np.array([[x, x, x] for x in (0.8, 1.0, 4.0, 100.0)]))[:, 0]
        self.assertTrue(np.all(np.diff(values) > 0) and values[-1] < 1)

    def test_tone_map_encodes_srgb(self):
        np.testing.assert_allclose(benchimage.tone_map(np.zeros((1, 1, 3))), 0)
        self.assertAlmostEqual(float(benchimage.linear_to_srgb(np.array(0.18))), 0.4614, places=4)

    def test_merge_brackets_recovers_radiance(self):
        radiance = np.exp(np.random.default_rng(9).uniform(np.log(1e-4), np.log(50), (16, 16, 3)))
        stops = np.array([-6.0, -3.0, 0.0, 3.0, 6.0, 9.0])
        images = [np.rint(benchimage.linear_to_srgb(radiance * 2 ** stop) * 255) / 255 for stop in stops]
        merged = benchimage.merge_brackets(images, stops)
        self.assertLess(float(np.max(np.abs(merged / radiance - 1))), 0.03)
        # A bracket whose scene color overflowed reads black, not clipped: the darker brackets win, with the
        # precision of the next bracket.
        images[-1][:4] = 0
        merged = benchimage.merge_brackets(images, stops)
        self.assertLess(float(np.max(np.abs(merged / radiance - 1))), 0.1)

    def test_relative_scores(self):
        reference = np.full((4, 4, 3), 2.0)
        self.assertEqual(benchimage.relative_error(reference, reference), 0)
        self.assertAlmostEqual(benchimage.relative_error(reference, reference * 1.5), 0.5)
        self.assertAlmostEqual(benchimage.energy_ratio(reference, reference * 0.25), 0.25)
        self.assertAlmostEqual(benchimage.log_rmse(reference, reference * 2), 1.0)
        # A dark component is measured against the light of the whole view.
        self.assertAlmostEqual(benchimage.relative_error(reference * 0, reference * 0.1, scale=reference), 0.1)

    def test_gi_score_of_identical_views(self):
        generator = np.random.default_rng(2)
        full = generator.random((16, 24, 3))
        view = {"full": full, "direct": full * 0.5, "display": benchimage.tone_map(full)}
        metrics, errors = run.gi_score(view, view, [-9, 0, 9])
        self.assertEqual(errors.shape, (16, 24))
        for key in ("flip", "rel", "direct_flip", "direct_rel", "indirect_rel"):
            self.assertEqual(metrics[key], 0)
        for key in ("ssim", "ratio", "direct_ratio", "indirect_ratio"):
            self.assertEqual(metrics[key], 1)

    def test_gi_response(self):
        generator = np.random.default_rng(4)
        noon, evening = generator.random((8, 8, 3)), generator.random((8, 8, 3))
        zero = np.zeros((8, 8, 3))
        same = {"reference": (noon, zero, 1.0), "prism": (noon, zero, 1.0)}
        later = {"reference": (evening * 2, zero, 2.0), "prism": (evening, zero, 1.0)}
        self.assertEqual(run.gi_response(same, later), 0)
        # A renderer whose indirect light ignores the change scores one.
        frozen = {"reference": (evening, zero, 1.0), "prism": (noon, zero, 1.0)}
        self.assertEqual(run.gi_response(same, frozen), 1)


if __name__ == "__main__":
    unittest.main()
