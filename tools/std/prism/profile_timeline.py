"""Write a Perfetto-readable timeline on the capture's monotonic clock."""

import contextlib
import gzip
import json
from pathlib import Path
import tempfile

TIMELINE_FILE = "timeline.json.gz"


@contextlib.contextmanager
def write_timeline(directory, capture, frame_events):
    with tempfile.NamedTemporaryFile(dir=directory, suffix=".json.gz", delete=False) as file:
        temporary = Path(file.name)
    try:
        with gzip.open(temporary, "wt", encoding="utf-8", compresslevel=3) as output:
            output.write('{"displayTimeUnit":"ms","traceEvents":[\n')
            timeline = Timeline(output, capture, frame_events)
            yield timeline
            output.write("\n]}\n")
        temporary.replace(directory / TIMELINE_FILE)
    finally:
        temporary.unlink(missing_ok=True)


class Timeline:
    FRAMES = 1
    OCCUPANCY = 2
    JOBS = 3
    THREADS = 4
    GPU = 5
    STREAMING = 6
    CORES = 7

    def __init__(self, output, capture, frame_events):
        self.output = output
        self.has_events = False
        self.start, self.end = capture["start_ns"], capture["end_ns"]
        self.frame_origin = capture["frame_origin_ns"]
        first_marker = min((self.frame_origin + round(event["ts"] * 1000)
                            for event in frame_events if event["ph"] == "X"), default=self.start)
        self.origin = min(self.start, first_marker)
        self.pending_cores = {}
        self.thread_tracks = set()
        self.job_tracks = set()

        for process, name in (
            (self.FRAMES, "Prism frames"),
            (self.OCCUPANCY, "CPU occupancy"),
            (self.JOBS, "Prism CPU jobs"),
            (self.THREADS, "Prism thread states"),
            (self.GPU, "Prism GPU passes"),
            (self.STREAMING, "Prism streaming"),
            (self.CORES, "Logical CPUs"),
        ):
            self.emit("M", "process_name", process, 0, args={"name": name})

        self.thread_name(self.FRAMES, 0, "Frames")
        self.thread_name(self.FRAMES, 1, "Capture")
        self.thread_name(self.OCCUPANCY, 1, "CPU gaps")
        self.span(self.FRAMES, 1, "System capture", "capture", self.start, self.end)
        for event in frame_events:
            self.frame(event)

    def emit(self, phase, name, pid, tid, **fields):
        if self.has_events:
            self.output.write(",\n")
        self.output.write(json.dumps({"ph": phase, "name": name, "pid": pid, "tid": tid, **fields},
                                     separators=(",", ":"), ensure_ascii=False))
        self.has_events = True

    def thread_name(self, pid, tid, name):
        self.emit("M", "thread_name", pid, tid, args={"name": name})

    def span(self, pid, tid, name, category, start, end, args=None):
        self.emit("X", name, pid, tid, ts=(start - self.origin) / 1000,
                  dur=(end - start) / 1000, cat=category, args=args or {})

    def frame(self, event):
        if event["ph"] == "M":
            if event["pid"] == 2 and event["name"] == "thread_name":
                self.thread_name(self.GPU, event["tid"], event["args"]["name"])
            return
        if event["ph"] != "X":
            return

        category = event["cat"]
        process = {"frame": self.FRAMES, "cpu": self.JOBS, "gpu": self.GPU}.get(category)
        if process is None:
            return

        tid = event["tid"]
        if process == self.JOBS:
            self.job_tracks.add(tid)
        start = self.frame_origin + round(event["ts"] * 1000)
        end = start + round(event["dur"] * 1000)
        self.span(process, tid, event["name"], category, start, end, event.get("args"))

    def schedule(self, row):
        start, end = max(row["ts"], self.start), min(row["end"], self.end)
        if end <= start:
            return

        cpu, role = row["cpu"], row["role"]
        tid = row["tid"] if role == "prism" else None
        previous = self.pending_cores.get(cpu)
        if previous is not None:
            previous_start, previous_end, previous_role, previous_tid = previous
            if (previous_end, previous_role, previous_tid) == (start, role, tid):
                start = previous_start
            else:
                self.core_span(cpu, *previous)
        self.pending_cores[cpu] = (start, end, role, tid)

    def core_span(self, cpu, start, end, role, tid):
        name = {"idle": "Idle", "other": "Other processes", "prism": f"Prism thread {tid}"}[role]
        self.span(self.CORES, cpu, name, role, start, end, {"os_tid": tid} if tid is not None else None)

    def thread_state(self, row):
        start, end = max(row["ts"], self.start), min(row["end"], self.end)
        if end <= start:
            return

        tid, state = row["tid"], row["state"]
        self.thread_tracks.add(tid)
        name = {"Running": "Running", "R": "Runnable", "R+": "Runnable (preempted)"}.get(state)
        if name is None:
            name = row.get("reason") or f"Waiting ({state})"
        args = {key: value for key, value in row.items()
                if key not in ("ts", "end") and value is not None}
        self.span(self.THREADS, tid, name, "thread state", start, end, args)

    def wake(self, row):
        if not self.start <= row["ts"] < self.end:
            return

        tid = row["tid"]
        self.thread_tracks.add(tid)
        args = {key: value for key, value in row.items() if key != "ts" and value is not None}
        self.emit("i", "Wakeup", self.THREADS, tid, ts=(row["ts"] - self.origin) / 1000,
                  cat="wake", s="t", args=args)

    def occupancy(self, offset, width, observed, unknown):
        args = {name: round(value / width, 4)
                for name, value in zip(("Prism", "Other", "Idle", "Unobserved"), (*observed, unknown))}
        self.emit("C", "Equivalent logical cores", self.OCCUPANCY, 0,
                  ts=(self.start + offset - self.origin) / 1000, args=args)

    def end_occupancy(self, logical_cpus):
        # A GPU pass can end past the scheduler window. The final bucket ends at this marker.
        self.emit("C", "Equivalent logical cores", self.OCCUPANCY, 0,
                  ts=(self.end - self.origin) / 1000,
                  args={"Prism": 0, "Other": 0, "Idle": 0, "Unobserved": logical_cpus})

    def gap(self, running, start, end):
        name = "No Prism thread observed" if running == 0 else "One Prism thread observed"
        self.span(self.OCCUPANCY, 1, name, "idle capacity", start, end,
                  {"running_prism_threads": running})

    def streaming(self, rows):
        labels = ("Queued reads", "Active reads", "Waiting", "Decoding", "Bytes read")
        for row in rows:
            ts = row["complete_ns"]
            if self.start <= ts < self.end:
                for kind in ("images", "meshes"):
                    counts = row[kind]
                    self.emit("C", f"{kind.capitalize()} loader", self.STREAMING, 0,
                              ts=(ts - self.origin) / 1000, args=dict(zip(labels[:-1], counts[:-1])))
                    self.emit("C", f"{kind.capitalize()} bytes read", self.STREAMING, 0,
                              ts=(ts - self.origin) / 1000, args={"Bytes": counts[-1]})

    def finish(self, names):
        for cpu, pending in self.pending_cores.items():
            self.core_span(cpu, *pending)
            self.thread_name(self.CORES, cpu, f"CPU {cpu}")

        for process, tracks in ((self.JOBS, self.job_tracks), (self.THREADS, self.thread_tracks)):
            for tid in sorted(tracks):
                name = names.get(tid)
                self.thread_name(process, tid, f"{name} [TID {tid}]" if name else f"TID {tid}")
