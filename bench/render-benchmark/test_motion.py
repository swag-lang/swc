"""Run with python bench/render-benchmark/test_motion.py. No renderer required."""
import csv
import io
import json
import subprocess
import tempfile
import unittest
from contextlib import redirect_stdout
from pathlib import Path
from unittest.mock import patch

import numpy as np
from PIL import Image

import motion


class MotionTest(unittest.TestCase):
    def test_capture_isolates_the_view_cache_for_each_driver(self):
        with tempfile.TemporaryDirectory() as folder, \
             patch.object(motion.subprocess, "run") as run, \
             patch.object(motion, "measure"):
            root = Path(folder)
            view = motion.View("scene", root / "scene.glb")
            for label in ("candidate", "reference"):
                cache = root / "cache" / label
                motion.capture(root / label, root / label / "capture", cache, view, "Turn", timeout=45)
                variable = "LOCALAPPDATA" if motion.os.name == "nt" else "TMPDIR"
                self.assertEqual(run.call_args.kwargs["env"][variable], str(cache.resolve()))
                self.assertEqual(run.call_args.kwargs["timeout"], 45)
                self.assertTrue(cache.is_dir())
                self.assertNotEqual(motion.os.environ.get(variable), str(cache.resolve()))

    def test_replay_keeps_pose_and_detects_opposite_errors(self):
        def image(path):
            frame = int(path.stem.split(".")[-1])
            value = frame if path.parent.name == "0" else frame + (3 if frame % 2 else -3)
            return Image.new("L", (3, 2), value)

        with patch.object(Image, "open", image):
            view = motion.View("scene", Path("scene.glb"))
            self.assertEqual(motion.replay_error(Path("0"), Path("0"), view), 0)
            self.assertEqual(motion.replay_error(Path("0"), Path("1"), view), 3)
        old = dict(scene="x", sha256="abc")
        new = dict(old, replay=0.4)
        self.assertEqual(list(motion.regressions(old, new)), [])
        self.assertEqual(list(motion.regressions(dict(old, replay=0), new)), ["replay 0 -> 0.4"])

    def test_inventory(self):
        def count(views):
            return sum(len(view.motions()) for view in views)

        self.assertEqual(count(motion.views()), 58)
        self.assertEqual(count(motion.views(motion.SAMPLES)), 76)
        views = list(motion.views(motion.SAMPLES, motion.SAMPLES))
        self.assertEqual(count(views), 82)
        self.assertEqual(len({v.file for v in views}), 39)
        with Path(motion.__file__).with_name("reports").joinpath("gi-motion.csv").open() as file:
            rows = list(csv.DictReader(file))
        self.assertEqual(len(rows), 82)
        self.assertEqual({(r["scene"], r["motion"]) for r in rows},
                         {(v.name, m) for v in views for m in v.motions()})
        for row in rows:
            self.assertTrue(row["mean"])
            self.assertEqual(len(row["sha256"]), 64)

    def test_preflight_reports_all_missing_and_mismatched_paths(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            views = [motion.View(name, root / (name + ".glb")) for name in ("match", "changed", "missing")]
            views[0].file.write_bytes(b"fixture")
            views[1].file.write_bytes(b"replacement")
            baseline = root / "baseline.csv"
            motion.write_csv(baseline, [dict(scene=view.name, motion=path, sha256=motion.digest(views[0].file))
                                        for view in views for path in view.motions()])
            output = io.StringIO()
            with patch.object(motion, "views", return_value=views), \
                 patch("sys.argv", ["motion.py", "--preflight", "--baseline", str(baseline)]), \
                 redirect_stdout(output):
                self.assertEqual(motion.main(), 1)
            report = output.getvalue()
            self.assertIn("READY match Turn", report)
            self.assertIn("UNAVAILABLE changed Turn: Different GLB", report)
            self.assertIn("UNAVAILABLE missing Travel: Missing file", report)
            self.assertIn("2/6 paths ready; 2/3 GLBs present", report)

    def test_turn_stripes(self):
        # A smooth gradient and a periodic ripple can have the same mean.
        x = np.arange(120, dtype=np.float32)
        for scene in ("relay-silver", "uplink-gold"):
            for amplitude in (0, 3):
                def read(part, frame, rgb):
                    self.assertEqual(part, "move")
                    self.assertTrue(rgb)
                    self.assertIn(frame, (22, 23))
                    ripple = np.where((x // 16) % 2, amplitude, -amplitude)
                    line = x + 32 + (ripple if frame == 22 else 0)
                    return np.broadcast_to(line[None, :, None], (320, len(x), 3))

                result = motion.local_checks(scene, "Turn", read)
                self.assertAlmostEqual(result["stripe"], amplitude, places=4)

    def test_comparison(self):
        base = dict(scene="x", sha256="abc", error=1., gpu=10., bias=-1., mean=50.)
        self.assertEqual(list(motion.regressions(base, base)), [])
        worse = dict(base, error=1.2, gpu=12., bias=-2., mean=0.)
        self.assertEqual({s.split()[0] for s in motion.regressions(base, worse)},
                         {"error", "gpu", "bias", "mean"})
        with self.assertRaises(ValueError):
            list(motion.regressions(base, dict(base, sha256="other")))

    def test_paired_load_frames_are_recorded_per_launch(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            view = motion.View("scene", root / "scene.glb")
            candidate, reference, output = (root / name for name in ("candidate", "reference", "out"))
            for path in (view.file, candidate, reference):
                path.touch()
            args = ["motion.py", "--driver", str(candidate), "--reference", str(reference), "--output", str(output),
                    "--motion", "Turn"]
            report = io.StringIO()
            captures = [dict(error=1.0, load_frames=12), dict(error=1.0, load_frames=9)]
            with patch.object(motion, "views", return_value=[view]), patch("sys.argv", args), \
                 patch.object(motion, "capture", side_effect=captures), redirect_stdout(report):
                self.assertEqual(motion.main(), 0)
            self.assertIn("load_frames candidate=12 reference=9", report.getvalue())
            with (output / "runs.csv").open() as file:
                rows = list(csv.DictReader(file))
            self.assertEqual([row["load_frames"] for row in rows], ["12", "9"])
            self.assertEqual((output / "regressions.txt").read_text(), "")

    def test_keep_going_tracks_unavailable_and_failed_paths(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            driver, output = root / "driver", root / "out"
            driver.touch()
            views = [motion.View(name, root / f"{name}.glb") for name in ("missing", "timeout", "ready")]
            for view in views[1:]:
                view.file.touch()
            args = ["motion.py", "--driver", str(driver), "--output", str(output), "--motion", "Turn", "--keep-going"]
            captures = [subprocess.TimeoutExpired([str(driver)], timeout=1), dict(error=1.0)]
            with patch.object(motion, "views", return_value=views), patch("sys.argv", args), \
                 patch.object(motion, "capture", side_effect=captures) as capture, redirect_stdout(io.StringIO()):
                self.assertEqual(motion.main(), 1)
            self.assertEqual(capture.call_count, 2)
            with (output / "coverage.csv").open() as file:
                rows = list(csv.DictReader(file))
            self.assertEqual([row["status"] for row in rows], ["unavailable", "capture_failed", "complete"])
            self.assertIn("Missing file", rows[0]["reason"])
            self.assertIn("timed out", rows[1]["reason"])
            with (output / "metrics.csv").open() as file:
                self.assertEqual([row["scene"] for row in csv.DictReader(file)], ["ready"])

    def test_moving_edge_and_signed_variation(self):
        def image(path):
            _, part, index, _ = path.name.split(".")
            result = Image.new("L", (960, 540), 100)
            if part == "move":
                result.paste(112 if int(index) % 2 else 88, (800, 0, 960, 540))
            return result

        moving = dict(gpu=dict(median=2, p95=3), cpu=dict(median=1),
                      passes={k: dict(median=.1) for k in (*motion.GATHER, "temporal upscale")})
        with tempfile.TemporaryDirectory() as folder, patch.object(Image, "open", image):
            directory = Path(folder)
            log = "motion " + json.dumps(dict(moving=moving)) + "\nok quiet=8 load_frames=12\n"
            (directory / "log.txt").write_text(log)
            view = motion.View("scene", directory)
            result = motion.measure(directory, view, "Travel")
            self.assertEqual(result["error"], 2)
            self.assertEqual(result["variation"], 4)
            self.assertEqual(result["edge"], 12)
            self.assertEqual(result["edgevar"], 24)
            self.assertEqual(result["bias"], 0)
            self.assertEqual(result["stop8"], 0)
            self.assertEqual(result["load_frames"], 12)
            self.assertEqual(motion.measure(directory, view, "Turn")["edge"], 0)


if __name__ == "__main__":
    unittest.main()
