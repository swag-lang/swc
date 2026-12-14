"""Tests the image metrics of the render benchmark on image pairs whose scores are known.

Run: python3 tools/benchmarks/render-benchmark/test_benchimage.py
"""

from pathlib import Path
import sys
import tempfile
import unittest
import zlib

import numpy as np

sys.path.insert(0, str(Path(__file__).parent))
import benchimage  # noqa: E402


def uniform(color, height=48, width=64):
    return np.broadcast_to(np.asarray(color, dtype=np.float64), (height, width, len(color))).copy()


def textured(seed=1, height=72, width=96):
    generator = np.random.default_rng(seed)
    image = generator.random((height // 8, width // 8, 3)).repeat(8, axis=0).repeat(8, axis=1)
    return image * 0.8 + 0.1


class FilesTest(unittest.TestCase):
    def test_png_round_trip(self):
        image = np.random.default_rng(3).integers(0, 256, (5, 7, 4)) / 255
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "image.png"
            benchimage.write_png(path, image)
            data = path.read_bytes()
            self.assertTrue(np.array_equal(benchimage.read_png(path), image))
        self.assertEqual(data[:8], b"\x89PNG\r\n\x1a\n")
        start = data.index(b"IDAT") + 4
        rows = np.frombuffer(zlib.decompress(data[start:data.index(b"IEND") - 8]), np.uint8).reshape(5, 1 + 7 * 4)
        self.assertTrue(np.all(rows[:, 0] == 0))
        self.assertTrue(np.array_equal(rows[:, 1:].reshape(5, 7, 4), np.rint(image * 255).astype(np.uint8)))

    def test_netpbm(self):
        with tempfile.TemporaryDirectory() as directory:
            ppm, pam = Path(directory) / "a.ppm", Path(directory) / "a.pam"
            ppm.write_bytes(b"P6\n# comment\n2 1\n255\n" + bytes([255, 0, 0, 0, 0, 255]))
            pam.write_bytes(b"P7\nWIDTH 1\nHEIGHT 1\nDEPTH 4\nMAXVAL 255\nTUPLTYPE RGB_ALPHA\nENDHDR\n" + bytes([0, 51, 0, 255]))
            self.assertTrue(np.array_equal(benchimage.read_netpbm(ppm), [[[1, 0, 0], [0, 0, 1]]]))
            self.assertTrue(np.allclose(benchimage.read_netpbm(pam), [[[0, 0.2, 0, 1]]]))

    def test_coverage_from_mattes(self):
        color, alpha = np.array([0.3, 0.2, 0.1]), 0.25
        black = uniform(color * alpha)
        white = uniform(color * alpha + (1 - alpha))
        premultiplied, coverage = benchimage.coverage_from_mattes(black, white)
        self.assertTrue(np.allclose(coverage, alpha))
        self.assertTrue(np.allclose(benchimage.composite(premultiplied, coverage, [0.5, 0.5, 0.5]),
                                    color * alpha + 0.5 * (1 - alpha)))


class MetricsTest(unittest.TestCase):
    def test_identical_images(self):
        image = textured()
        self.assertEqual(benchimage.psnr(image, image), benchimage.PSNR_CAP)
        self.assertAlmostEqual(benchimage.ssim(image, image), 1.0, places=12)
        self.assertEqual(float(benchimage.flip(image, image).max()), 0.0)

    def test_psnr_of_a_uniform_offset(self):
        image = textured()
        self.assertAlmostEqual(benchimage.psnr(image, image + 0.1), 20.0, places=9)
        self.assertAlmostEqual(benchimage.psnr(image, image + 0.01), 40.0, places=9)

    def test_ssim_of_uniform_images_is_the_luminance_term(self):
        a, b, c1 = 0.2, 0.6, 0.01 ** 2
        expected = (2 * a * b + c1) / (a * a + b * b + c1)
        self.assertAlmostEqual(benchimage.ssim(uniform([a] * 3), uniform([b] * 3)), expected, places=9)

    def test_ssim_falls_with_noise_and_inversion(self):
        image = textured()
        noisy = np.clip(image + np.random.default_rng(5).normal(0, 0.1, image.shape), 0, 1)
        inverted = 1 - image
        self.assertLess(benchimage.ssim(image, noisy), 0.9)
        self.assertLess(benchimage.ssim(image, inverted), 0.0)

    def test_flip_of_green_against_blue_is_one(self):
        # The largest color difference FLIP normalizes by; uniform images carry no feature difference.
        errors = benchimage.flip(uniform([0, 1, 0]), uniform([0, 0, 1]))
        self.assertTrue(np.allclose(errors, 1.0, atol=1e-6))

    def test_flip_of_black_against_white(self):
        # HyAB distance 100 in L*: (100 ** 0.7 - pc * cmax) / (cmax - pc * cmax) * (1 - pt) + pt.
        green = benchimage._linear_to_hunt_lab(np.array([0.0, 1.0, 0.0]))
        blue = benchimage._linear_to_hunt_lab(np.array([0.0, 0.0, 1.0]))
        cmax = benchimage._hyab(green, blue) ** 0.7
        expected = 0.95 + (100 ** 0.7 - 0.4 * cmax) / (cmax - 0.4 * cmax) * 0.05
        errors = benchimage.flip(uniform([0, 0, 0]), uniform([1, 1, 1]))
        self.assertTrue(np.allclose(errors, expected, atol=1e-6))
        self.assertAlmostEqual(expected, 0.9672, places=3)

    def test_flip_matches_the_reference_implementation(self):
        # Mean errors computed by NVIDIA's flip-evaluator 1.6.0.1 (LDR, default viewing conditions) on these pairs.
        generator = np.random.default_rng(0)
        base = generator.random((45, 80, 3)).repeat(4, 0).repeat(4, 1)
        noisy = np.clip(base + generator.normal(0, 0.05, base.shape), 0, 1)
        blurred = (base + np.roll(base, 1, 1) + np.roll(base, 1, 0)) / 3
        self.assertAlmostEqual(benchimage.flip(base, noisy).mean(), 0.10861922, delta=2e-5)
        self.assertAlmostEqual(benchimage.flip(base, np.clip(base + 0.1, 0, 1)).mean(), 0.37150797, delta=2e-5)
        self.assertAlmostEqual(benchimage.flip(base, blurred).mean(), 0.24119236, delta=2e-5)

    def test_flip_kernels_are_normalized(self):
        csf, features = benchimage.flip_kernels()
        for kernel in csf:
            self.assertAlmostEqual(kernel.sum(), 1.0, places=12)
        for kernel in features:
            self.assertAlmostEqual(kernel[kernel > 0].sum(), 1.0, places=12)
            self.assertAlmostEqual(kernel[kernel < 0].sum(), -1.0, places=12)

    def test_flip_grows_with_the_difference(self):
        image = textured()
        small = benchimage.flip(image, np.clip(image + 0.02, 0, 1)).mean()
        large = benchimage.flip(image, np.clip(image + 0.2, 0, 1)).mean()
        self.assertGreater(small, 0.0)
        self.assertGreater(large, 2 * small)
        self.assertLessEqual(large, 1.0)

    def test_flip_sees_a_missing_edge(self):
        # A thin line costs little in PSNR but FLIP reports it at the line, through the feature term.
        image = uniform([0.5, 0.5, 0.5], 64, 64)
        lined = image.copy()
        lined[:, 32] = 0.6
        errors = benchimage.flip(image, lined)
        self.assertGreater(errors[:, 32].mean(), 10 * errors[:, :8].mean())

    def test_iou(self):
        a = np.zeros((10, 10))
        b = np.zeros((10, 10))
        a[:, :6] = 1
        b[:, 4:] = 1
        self.assertAlmostEqual(benchimage.iou(a, b), 20 / 100)
        self.assertEqual(benchimage.iou(a, a), 1.0)
        self.assertEqual(benchimage.iou(np.zeros((4, 4)), np.zeros((4, 4))), 1.0)

    def test_heat_map_ends(self):
        colors = benchimage.heat_map(np.array([0.0, 1.0]))
        self.assertTrue(np.allclose(colors[0], benchimage._MAGMA[0]))
        self.assertTrue(np.allclose(colors[1], benchimage._MAGMA[-1]))


if __name__ == "__main__":
    unittest.main()
