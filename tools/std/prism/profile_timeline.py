"""Show Prism work on CPU threads and GPU queues in Perfetto."""

from bisect import bisect_left, bisect_right
from collections import Counter, defaultdict
import contextlib
import gzip
import json
from pathlib import Path
import tempfile

TIMELINE_FILE = "timeline.json.gz"
MIN_SCHEDULER_SPAN_NS = 100_000
CPU_JOB_LABELS = {
    "animation": "Evaluate scene animation",
    "compile graph": "Compile render passes",
    "cull": "Cull visible instances",
    "cull batch": "Cull instance batch",
    "declare passes": "Declare render passes",
    "environment": "Bake environment lighting",
    "extract": "Extract scene and bind animation",
    "frame wait": "Wait for a GPU frame slot",
    "light grid": "Build spatial light grid",
    "light upload": "Upload light and shadow data",
    "lights": "Prepare scene lighting",
    "plan shadows": "Plan shadow views",
    "readback": "Wait for frame readback",
    "receive": "Apply world handoff",
    "record": "Record GPU commands",
    "relay": "Apply world changes to frame",
    "sort": "Sort draw commands",
    "submit": "Submit GPU commands",
    "upload": "Upload scene resources",
}


@contextlib.contextmanager
def write_timeline(directory, capture, frame_events):
    with tempfile.NamedTemporaryFile(dir=directory, suffix=".json.gz", delete=False) as file:
        temporary = Path(file.name)
    try:
        with gzip.open(temporary, "wt", encoding="utf-8", compresslevel=1) as output:
            output.write('{"displayTimeUnit":"ms","traceEvents":[\n')
            timeline = Timeline(output, capture, frame_events)
            yield timeline
            output.write("\n]}\n")
        temporary.replace(directory / TIMELINE_FILE)
    finally:
        temporary.unlink(missing_ok=True)


class Timeline:
    CPU = 1
    GPU = 2
    FRAMES = 3

    def __init__(self, output, capture, frame_events):
        self.output = output
        self.has_events = False
        self.start, self.end = capture["start_ns"], capture["end_ns"]
        self.frame_origin = capture["frame_origin_ns"]
        first_marker = min((self.frame_origin + round(event["ts"] * 1000)
                            for event in frame_events if event["ph"] == "X"), default=self.start)
        self.origin = min(self.start, first_marker)
        self.threads = set()
        self.queues = set()
        self.job_coverage = defaultdict(list)
        self.running = defaultdict(list)
        self.samples = defaultdict(list)
        queue_names = {}
        cpu_jobs = [event for event in frame_events if event.get("cat") == "cpu" and event["ph"] == "X"]
        job_threads = {}
        for event in cpu_jobs:
            args = event.get("args", {})
            job_threads[args.get("frame_index"), args.get("job")] = event["tid"]

        # A parent spanning jobs on several threads describes elapsed pipeline time.
        # Its children and scheduler samples are the meaningful boxes on the CPU tracks.
        self.parallel_jobs = set()
        for event in cpu_jobs:
            args = event.get("args", {})
            parent = args.get("parent")
            key = args.get("frame_index"), parent
            if parent and key in job_threads and job_threads[key] != event["tid"]:
                self.parallel_jobs.add(key)

        for process, name in (
            (self.CPU, "CPU threads"),
            (self.GPU, "GPU queues"),
            (self.FRAMES, "Frames"),
        ):
            self.emit("M", "process_name", process, 0, args={"name": name})

        self.thread_name(self.FRAMES, 0, "Frames")
        for event in frame_events:
            if event["ph"] == "X":
                self.frame(event)
            elif event["ph"] == "M" and event["pid"] == 2 and event["name"] == "thread_name":
                queue_names[event["tid"]] = event["args"]["name"]

        for tid, intervals in self.job_coverage.items():
            self.job_coverage[tid] = self.merge_intervals(intervals)

        for queue in sorted(self.queues):
            self.thread_name(self.GPU, queue, queue_names.get(queue, f"Queue {queue}"))

    def emit(self, phase, name, pid, tid, **fields):
        prefix = ",\n" if self.has_events else ""
        event = {"ph": phase, "name": name, "pid": pid, "tid": tid, **fields}
        self.output.write(prefix + json.dumps(event, separators=(",", ":"), ensure_ascii=False))
        self.has_events = True

    def thread_name(self, pid, tid, name):
        self.emit("M", "thread_name", pid, tid, args={"name": name})

    def span(self, pid, tid, name, category, start, end, args=None):
        self.emit("X", name, pid, tid, ts=(start - self.origin) / 1000,
                  dur=(end - start) / 1000, cat=category, args=args or {})

    def frame(self, event):
        category = event["cat"]
        process = {"frame": self.FRAMES, "cpu": self.CPU, "gpu": self.GPU}.get(category)
        if process is None:
            return

        tid = event["tid"]
        args = event.get("args", {})
        start = self.frame_origin + round(event["ts"] * 1000)
        end = start + round(event["dur"] * 1000)
        if process == self.CPU:
            if (args.get("frame_index"), args.get("job")) in self.parallel_jobs:
                return

            self.threads.add(tid)
            self.job_coverage[tid].append((start, end))
        elif process == self.GPU:
            self.queues.add(tid)
        name = event["name"]
        if process == self.CPU and (label := args.get("display_name") or CPU_JOB_LABELS.get(name)):
            args = {key: value for key, value in args.items() if key != "display_name"}
            args["job_name"] = name
            name = label
        self.span(process, tid, name, category, start, end, args)

    @staticmethod
    def merge_intervals(intervals):
        merged = []
        for start, end in sorted(intervals):
            if merged and start <= merged[-1][1]:
                merged[-1] = (merged[-1][0], max(end, merged[-1][1]))
            else:
                merged.append((start, end))
        return merged

    def thread_state(self, row):
        start, end = max(row["ts"], self.start), min(row["end"], self.end)
        if row["state"] != "Running" or end <= start:
            return

        tid = row["tid"]
        args = {key: value for key, value in row.items() if key not in ("ts", "end", "tid") and value is not None}

        # A named job stays whole. Fill only its gaps with other observed CPU execution.
        covered = self.job_coverage.get(tid, ())
        first = bisect_right(covered, start, key=lambda interval: interval[1])
        for index in range(first, len(covered)):
            job_start, job_end = covered[index]
            if job_start >= end:
                break
            if start < job_start:
                self.running_span(tid, start, job_start, args)
            start = max(start, job_end)
            if start >= end:
                return

        self.running_span(tid, start, end, args)

    def running_span(self, tid, start, end, args):
        if end - start < MIN_SCHEDULER_SPAN_NS:
            return

        self.threads.add(tid)
        self.running[tid].append((start, end, args))

    def sample(self, row):
        module = (row["module"] or "").rsplit("/", 1)[-1]
        self.samples[row["tid"]].append((row["ts"], row["stack"], module))

    def finish(self, names, symbols, cpu_time):
        threads = sorted(self.threads, key=lambda tid: (-cpu_time.get(tid, 0), tid))
        for order, tid in enumerate(threads):
            self.thread_name(self.CPU, tid, names.get(tid) or "Thread")
            self.emit("M", "thread_sort_index", self.CPU, tid, args={"sort_index": order})
            self.write_running(tid, symbols)

    def write_running(self, tid, symbols):
        samples = sorted(self.samples.get(tid, ()), key=lambda sample: sample[0])
        timestamps = [sample[0] for sample in samples]
        for start, end, args in self.running.get(tid, ()):
            first = bisect_left(timestamps, start)
            last = bisect_left(timestamps, end, lo=first)
            observed = Counter()
            for index in range(first, last):
                _, stack, module = samples[index]
                leaf = symbols.get(stack, {}).get(0, {})
                label = leaf.get("name") or module
                if label:
                    observed[label] += 1

            name = "Running"
            if observed:
                work, count = observed.most_common(1)[0]
                name = f"Running · {work}"
                args = {**args, "sampled_work": work, "matching_samples": count, "samples": last - first}
            self.span(self.CPU, tid, name, "scheduler", start, end, args)
