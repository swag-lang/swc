import unittest

import numpy as np

from quality import camera, cluster_edges, distances, frame, frame_metrics, ray_scene, sample_surface


class CutMeasurements(unittest.TestCase):
    def setUp(self):
        self.positions = np.array(((-2, 2, 0), (2, 2, 0), (2, 7, 0), (-2, 7, 0)), dtype=np.float32)
        self.triangles = np.array(((0, 1, 2), (0, 2, 3)), dtype=np.uint32)
        self.scene = ray_scene(self.positions, self.triangles, 1)

    def test_exact_self_comparison(self):
        points = sample_surface(self.positions, self.triangles, 512, np.random.default_rng(8143))
        self.assertLess(distances(points, self.scene, 1)['maximum'], 1e-5)
        render = frame(self.scene, camera(16, 192), 1)
        stats = frame_metrics(render, render)
        self.assertGreater(stats['reference_pixels'], 100)
        self.assertEqual(stats['silhouette_iou'], 1)
        self.assertEqual(stats['depth_delta_m']['maximum'], 0)
        self.assertEqual(stats['interior_missing_pixels'], 0)

    def test_detects_missing_triangle(self):
        rays = camera(16, 192)
        missing = ray_scene(self.positions, self.triangles[:1], 1)
        result = frame_metrics(frame(self.scene, rays, 1), frame(missing, rays, 1))
        self.assertLess(result['silhouette_iou'], 0.6)
        self.assertGreater(result['interior_missing_pixels'], 100)

    def test_cluster_edge_metrics(self):
        clusters = np.array((11, 12), dtype=np.uint32)
        joined = cluster_edges(self.positions, self.triangles, clusters)
        self.assertEqual(joined['shared_cluster_edges'], 1)
        self.assertEqual(joined['unmatched_edges'], 4)
        split = self.positions[self.triangles].reshape((6, 3)).copy()
        split[3:, 2] += 0.1
        cracked = cluster_edges(split, np.arange(6, dtype=np.uint32).reshape((2, 3)), clusters)
        self.assertEqual(cracked['shared_cluster_edges'], 0)
        self.assertEqual(cracked['unmatched_edges'], 6)
        self.assertGreater(cracked['unmatched_edge_length_m'], joined['unmatched_edge_length_m'])

    def test_detects_non_manifold_cluster_boundary(self):
        points = np.vstack((self.positions, (0, 5, 1))).astype(np.float32)
        faces = np.vstack((self.triangles, (2, 0, 4))).astype(np.uint32)
        owners = np.array((11, 12, 12), dtype=np.uint32)
        result = cluster_edges(points, faces, owners)
        self.assertEqual(result['non_manifold_edges'], 1)
        self.assertEqual(result['non_manifold_cluster_edges'], 1)
        self.assertEqual(result['collapsed_triangles'], 0)

    def test_detects_collinear_triangle_with_three_distinct_vertices(self):
        points = np.array(((0, 0, 0), (1, 0, 0), (2, 0, 0)), dtype=np.float32)
        faces = np.array(((0, 1, 2),), dtype=np.uint32)
        result = cluster_edges(points, faces, np.array((0,), dtype=np.uint32))
        self.assertEqual(result['collapsed_triangles'], 0)
        self.assertEqual(result['zero_area_triangles'], 1)


if __name__ == '__main__':
    unittest.main()
