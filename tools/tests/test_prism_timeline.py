"""Check clock alignment and rollback at the Prism report boundary."""

import gzip
import importlib.util
import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

PRISM_TOOLS = Path(__file__).resolve().parents[1] / "std" / "prism"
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
            {"ph": "X", "cat": "frame", "name": "frame 1", "pid": 1, "tid": 0, "ts": 0, "dur": 2000},
            {"ph": "X", "cat": "frame", "name": "frame 2", "pid": 1, "tid": 0, "ts": 2000, "dur": 1000},
            {"ph": "X", "cat": "cpu", "name": "Record", "pid": 1, "tid": 99, "ts": 500.002, "dur": 300},
            {"ph": "M", "name": "thread_name", "pid": 2, "tid": 1, "args": {"name": "graphics queue"}},
            {"ph": "X", "cat": "gpu", "name": "Opaque", "pid": 2, "tid": 1, "ts": 1500, "dur": 1000},
        ]
        load = {"request": 14, "complete_ns": start + 1_000_000,
                "images": [1, 0, 0, 0, 64], "meshes": [0, 1, 0, 0, 128]}
        (directory / "capture.json").write_text(json.dumps(capture), encoding="utf-8")
        (directory / "frames.json").write_text(json.dumps({"traceEvents": frames}), encoding="utf-8")
        (directory / "streaming.ndjson").write_text(json.dumps(load) + "\n", encoding="utf-8")
        return start

    def test_aligns_frames_scheduler_and_streaming_in_report(self):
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
                    ("state", {"ts": start + 1_000_000, "end": start + 2_000_000,
                               "tid": 99, "state": "S", "reason": "Worker queue"}),
                    ("wake", {"ts": start + 2_000_000, "tid": 99, "waker_tid": 78,
                              "waker_pid": 42, "ready_ns": 200, "blocked_ns": 1_000_000}),
                    ("thread", {"tid": 99, "name": "Render worker"}),
                ]
                with patch.object(prism_profile, "trace_rows", return_value=iter(rows)):
                    prism_profile.report(directory)

                report = json.loads((directory / "summary.json").read_text(encoding="utf-8"))
                self.assertEqual(report["files"]["timeline"], "timeline.json.gz")
                events = read_timeline(directory)
                spans = {event["name"]: event for event in events if event["ph"] != "M" and event["ph"] != "C"}
                self.assertEqual(spans["frame 1"]["ts"], 0)
                self.assertEqual(spans["Record"]["ts"], 500.002)
                self.assertEqual(spans["System capture"]["ts"], 500.001)
                self.assertEqual(spans["Prism thread 99"]["ts"], 500.001)
                self.assertEqual(spans["Idle"]["dur"], 2000)
                self.assertEqual(spans["No Prism thread observed"]["ts"], 1500.001)
                self.assertEqual(spans["Worker queue"]["ts"], 1500.001)
                self.assertEqual(spans["Wakeup"]["ts"], 2500.001)
                self.assertEqual(spans["Opaque"]["ts"], 1500)
                self.assertIn("Render worker [TID 99]", [event["args"].get("name") for event in events])
                counters = [event for event in events if event["ph"] == "C"]
                self.assertEqual(counters[0]["args"], {"Prism": 1, "Other": 0, "Idle": 0, "Unobserved": 1})
                occupancy = [event for event in counters if event["name"] == "Equivalent logical cores"]
                self.assertEqual(occupancy[-1]["ts"], 3500.001)
                self.assertEqual(occupancy[-1]["args"], {"Prism": 0, "Other": 0, "Idle": 0, "Unobserved": 2})
                self.assertEqual(next(event["ts"] for event in counters if event["name"] == "Meshes loader"),
                                 1500.001)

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
