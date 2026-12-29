"""Check clock alignment and rollback at the Prism report boundary."""

import gzip
import importlib.util
import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

PRISM_TOOLS = Path(__file__).resolve().parents[1] / "std" / "prism" / "profile"
sys.path.insert(0, str(PRISM_TOOLS))
spec = importlib.util.spec_from_file_location("prism_profile", PRISM_TOOLS / "profile.py")
prism_profile = importlib.util.module_from_spec(spec)
spec.loader.exec_module(prism_profile)


def read_timeline(directory):
    with gzip.open(directory / prism_profile.TIMELINE_FILE, "rt", encoding="utf-8") as file:
        return json.load(file)["traceEvents"]


class PrismTimelineTests(unittest.TestCase):
    def write_capture(self, directory):
        # The first frame begins before the scheduler capture, on a long-running host clock.
        start = 10_000_000_000_000_001
        capture = {"pid": 42, "logical_cpus": 2, "start_ns": start, "end_ns": start + 3_000_000,
                   "frame_origin_ns": start - 500_001, "frames": 2}
        frames = [
            {"ph": "X", "cat": "frame", "name": "frame 1", "pid": 1, "tid": 0, "ts": 0, "dur": 2000,
             "args": {"frame_index": 1, "gpu_timed": True}},
            {"ph": "X", "cat": "frame", "name": "frame 2", "pid": 1, "tid": 0, "ts": 2000, "dur": 1000,
             "args": {"frame_index": 2, "gpu_timed": False}},
            {"ph": "X", "cat": "cpu", "name": "record", "pid": 1, "tid": 99, "ts": 500.002, "dur": 300},
            {"ph": "X", "cat": "cpu", "name": "Lighting group", "pid": 1, "tid": 98, "ts": 500, "dur": 400,
             "args": {"frame_index": 1, "job": 1, "parent": 0}},
            {"ph": "X", "cat": "cpu", "name": "Upload lights", "pid": 1, "tid": 97, "ts": 600, "dur": 100,
             "args": {"frame_index": 1, "job": 2, "parent": 1, "display_name": "Upload light data"}},
            {"ph": "M", "name": "thread_name", "pid": 2, "tid": 1, "args": {"name": "graphics queue"}},
            {"ph": "X", "cat": "gpu", "name": "Opaque", "pid": 2, "tid": 1, "ts": 1500, "dur": 1000,
             "args": {"frame_index": 1}},
        ]
        load = {"request": 14, "complete_ns": start + 1_000_000,
                "images": [1, 0, 0, 0, 64], "meshes": [0, 1, 0, 0, 128]}
        (directory / "capture.json").write_text(json.dumps(capture), encoding="utf-8")
        (directory / "frames.json").write_text(json.dumps({"traceEvents": frames}), encoding="utf-8")
        (directory / "streaming.ndjson").write_text(json.dumps(load) + "\n", encoding="utf-8")
        return start

    def test_places_jobs_and_scheduler_gaps_on_the_same_thread(self):
        for native_trace in ("cpu.pftrace", "cpu.etl"):
            with self.subTest(native_trace=native_trace), tempfile.TemporaryDirectory() as temporary:
                directory = Path(temporary)
                start = self.write_capture(directory)
                (directory / native_trace).touch()
                rows = [
                    ("sched", {"ts": start - 100, "end": start + 1_000_000,
                               "cpu": 0, "tid": 99, "role": "prism"}),
                    ("sched", {"ts": start + 1_000_000, "end": start + 3_000_099,
                               "cpu": 0, "tid": 0, "role": "idle"}),
                    ("state", {"ts": start, "end": start + 1_000_000,
                               "tid": 99, "state": "Running", "cpu": 0}),
                    ("state", {"ts": start + 1_000_000, "end": start + 2_000_000,
                               "tid": 99, "state": "S", "reason": "Worker queue"}),
                    ("state", {"ts": start + 2_000_000, "end": start + 3_000_000,
                               "tid": 99, "state": "R"}),
                    ("sample", {"ts": start + 5_000, "tid": 99, "stack": 6, "module": "/lib/inside.so"}),
                    ("sample", {"ts": start + 600_000, "tid": 99, "stack": 7, "module": "/lib/driver.so"}),
                    ("wake", {"ts": start + 2_000_000, "tid": 99, "waker_tid": 78,
                              "waker_pid": 42, "ready_ns": 200, "blocked_ns": 1_000_000}),
                    ("thread", {"tid": 99, "name": "Render worker"}),
                ]
                with patch.object(prism_profile, "trace_rows", return_value=iter(rows)):
                    prism_profile.report(directory)

                report = json.loads((directory / "summary.json").read_text(encoding="utf-8"))
                self.assertEqual(report["files"]["timeline"], "timeline.json.gz")
                self.assertEqual(report["gpu"], {
                    "frames": 2, "measured_frames": 1, "unmeasured_frames": 1, "calibrated_frames": 0,
                    "passes": [{"name": "Opaque", "measured_frames": 1, "median_us": 1000, "p95_us": 1000}],
                })
                self.assertEqual(report["cpu"]["cpu_ns"], {"prism": 1_000_000, "other": 0, "idle": 2_000_000})
                self.assertEqual(report["cpu"]["longest_zero_prism_with_idle_cpu"],
                                 [{"start_ns": 1_000_000, "duration_ns": 2_000_000}])
                self.assertEqual(report["wake_dependencies"][0]["waker_tid"], 78)
                self.assertTrue((directory / "streaming.ndjson").is_file())
                events = read_timeline(directory)
                spans = {event["name"]: event for event in events if event["ph"] == "X"}
                self.assertEqual(spans["frame 1"]["ts"], 0)
                self.assertEqual(spans["Record GPU commands"]["ts"], 500.002)
                self.assertEqual(spans["Record GPU commands"]["args"]["job_name"], "record")
                self.assertNotIn("Lighting group", spans)
                self.assertEqual(spans["Upload light data"]["tid"], 97)
                self.assertEqual(spans["Upload light data"]["args"]["job_name"], "Upload lights")
                self.assertEqual(spans["Running · driver.so"]["ts"], 800.002)
                self.assertEqual(spans["Running · driver.so"]["dur"], 699.999)
                self.assertEqual(spans["Running · driver.so"]["args"]["samples"], 1)
                self.assertNotIn("Waiting", spans)
                self.assertNotIn("Ready", spans)
                with gzip.open(directory / report["files"]["state"], "rt", encoding="utf-8") as file:
                    states = [json.loads(line) for line in file]
                self.assertEqual(states[1]["reason"], "Worker queue")
                self.assertEqual(states[2]["state"], "R")
                self.assertEqual(spans["Opaque"]["ts"], 1500)
                self.assertNotEqual(spans["Record GPU commands"]["pid"], spans["Opaque"]["pid"])
                self.assertEqual({(spans[name]["pid"], spans[name]["tid"])
                                  for name in ("Record GPU commands", "Running · driver.so")}, {(1, 99)})
                self.assertEqual({event["args"]["name"] for event in events if event["name"] == "process_name"},
                                 {"CPU threads", "GPU queues", "Frames"})
                thread_names = [event["args"]["name"] for event in events
                                if event["name"] == "thread_name" and event["tid"] == 99]
                self.assertEqual(thread_names, ["Render worker"])

    def test_gpu_summary_keeps_measured_zero_and_sums_repeated_passes(self):
        def frame(index, **args):
            return {"ph": "X", "cat": "frame", "args": {"frame_index": index, **args}}

        def gpu(index, name, duration):
            return {"ph": "X", "cat": "gpu", "name": name, "dur": duration, "args": {"frame_index": index}}

        events = [frame(0, gpu_timed=True), frame(1, gpu_timed=False), frame(2), frame(3),
                  frame(4, gpu_timed=True, gpu_calibrated=True),
                  gpu(0, "draw", 0), gpu(1, "draw", 100), gpu(2, "draw", 4), gpu(2, "draw", 6),
                  gpu(4, "overlay", 0), gpu(5, "draw", 100)]
        self.assertEqual(prism_profile.gpu_summary(events), {
            "frames": 5, "measured_frames": 3, "unmeasured_frames": 2, "calibrated_frames": 1,
            "passes": [
                {"name": "draw", "measured_frames": 2, "median_us": 5, "p95_us": 10},
                {"name": "overlay", "measured_frames": 1, "median_us": 0, "p95_us": 0},
            ],
        })

    def test_preserves_previous_timeline_if_trace_cannot_be_read(self):
        with tempfile.TemporaryDirectory() as temporary:
            directory = Path(temporary)
            self.write_capture(directory)
            path = directory / prism_profile.TIMELINE_FILE
            path.write_bytes(b"previous timeline")
            with patch.object(prism_profile, "trace_rows", return_value=iter(())):
                with self.assertRaisesRegex(RuntimeError, "no scheduler intervals"):
                    prism_profile.report(directory)
            self.assertEqual(path.read_bytes(), b"previous timeline")
            self.assertEqual(list(directory.glob("*.json.gz")), [path])


if __name__ == "__main__":
    unittest.main()
