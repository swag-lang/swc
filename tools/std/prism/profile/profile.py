#!/usr/bin/env python3
"""Collect an OS CPU trace and write a compact summary beside Prism's frame data."""

import argparse
import collections
import contextlib
import csv
import gzip
import heapq
import json
from math import ceil, isfinite
import os
from pathlib import Path
import selectors
import shutil
import signal
from statistics import median
import subprocess
import sys
import threading
import time

from profile_timeline import TIMELINE_FILE, write_timeline

BUCKET_NS = 1_000_000
RAW_LIMIT = 128 * 1024 * 1024
TOP = 20
ROLES = ("prism", "other", "idle")
HERE = Path(__file__).resolve().parent


def executable(variable, default):
    name = os.environ.get(variable, default)
    path = shutil.which(name)
    if path is None:
        raise RuntimeError(f"Cannot find {name}. Set {variable} to its executable path.")
    return path


def json_file(path, data):
    temporary = path.with_suffix(path.suffix + ".tmp")
    temporary.write_text(json.dumps(data, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    temporary.replace(path)


def kernel_events():
    for root in (Path("/sys/kernel/tracing"), Path("/sys/kernel/debug/tracing")):
        events = root / "events"
        if (events / "sched/sched_switch/id").is_file():
            return events
    raise RuntimeError("Linux scheduler tracing is unavailable. The recorder needs readable tracefs "
                       "and permission to use ftrace and system-wide perf events.")


def perfetto_config(pid, events):
    event_names = ["sched/sched_switch", "sched/sched_waking",
                   "sched/sched_wakeup_new", "sched/sched_process_exit",
                   "task/task_newtask", "task/task_rename"]
    event_names += [name for name in ("sched/sched_blocked_reason",
                                    "syscalls/sys_enter_futex", "syscalls/sys_exit_futex")
                    if (events / name / "id").is_file()]
    ftrace_events = "\n".join(f'ftrace_events: "{name}"' for name in event_names)
    return f"""
buffers {{ size_kb: 16384 fill_policy: RING_BUFFER }}
buffers {{ size_kb: 8192 fill_policy: RING_BUFFER }}
duration_ms: 75000
write_into_file: true
file_write_period_ms: 500
max_file_size_bytes: {RAW_LIMIT}
builtin_data_sources {{ primary_trace_clock: BUILTIN_CLOCK_MONOTONIC }}
data_sources {{
  config {{
    name: "linux.ftrace"
    target_buffer: 0
    ftrace_config {{
      {ftrace_events}
      compact_sched {{ enabled: true }}
    }}
  }}
}}
data_sources {{
  config {{
    name: "linux.process_stats"
    target_buffer: 1
    process_stats_config {{ scan_all_processes_on_start: true }}
  }}
}}
data_sources {{
  config {{
    name: "linux.perf"
    target_buffer: 1
    perf_event_config {{
      timebase {{ frequency: 499 counter: SW_CPU_CLOCK }}
      ring_buffer_pages: 256
      ring_buffer_read_period_ms: 20
      callstack_sampling {{ scope {{ target_pid: {pid} }} user_frames: UNWIND_DWARF }}
    }}
  }}
}}
"""


def check_ready(fd, process):
    with selectors.DefaultSelector() as selector:
        selector.register(fd, selectors.EVENT_READ)
        deadline = time.monotonic() + 35
        while time.monotonic() < deadline:
            if selector.select(0.1):
                if os.read(fd, 1) == b"\0":
                    return
                break
            if process.poll() is not None:
                break
    raise RuntimeError("Perfetto could not start all data sources. See collector.log for "
                       "tracefs or perf_event_open errors.")


@contextlib.contextmanager
def linux_recorder(directory, pid):
    tracebox = executable("SWAG_PRISM_TRACEBOX", "tracebox")
    executable("SWAG_PRISM_TRACE_PROCESSOR", "trace_processor_shell")
    events = kernel_events()
    config = directory / "perfetto.pbtxt"
    config.write_text(perfetto_config(pid, events), encoding="utf-8")
    raw = directory / "cpu.pftrace"
    read_fd, write_fd = os.pipe()
    try:
        with (directory / "collector.log").open("wb") as log:
            try:
                process = subprocess.Popen(
                    [tracebox, "--txt", "-c", str(config), "-o", str(raw),
                     "--notify-fd", str(write_fd)],
                    stdin=subprocess.DEVNULL, stdout=log, stderr=subprocess.STDOUT,
                    pass_fds=(write_fd,),
                )
            finally:
                os.close(write_fd)
            try:
                check_ready(read_fd, process)
                yield
            finally:
                if process.poll() is None:
                    process.send_signal(signal.SIGINT)
                try:
                    process.wait(timeout=12)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.wait()
                    raise RuntimeError("Perfetto did not flush the capture. See collector.log.")
    finally:
        os.close(read_fd)
    if process.returncode:
        raise RuntimeError("Perfetto failed to save the capture. See collector.log.")


def etw_executable():
    return executable("SWAG_PRISM_ETW", "prism-etw.exe")


def record(directory, pid):
    if sys.platform == "win32":
        with (directory / "collector.log").open("wb") as log:
            result = subprocess.run([etw_executable(), "record", str(directory)],
                                    stdout=log, stderr=subprocess.STDOUT, timeout=88,
                                    env={**os.environ, "SWAG_PRISM_PROFILE_PID": str(pid)})
        if result.returncode:
            raise RuntimeError("ETW could not capture scheduler events. See collector.log.")
    elif sys.platform.startswith("linux"):
        with linux_recorder(directory, pid):
            (directory / "ready").touch()
            # Prism closes its pipe after writing the frame data. App exits also close the pipe.
            sys.stdin.buffer.read(1)
    else:
        raise RuntimeError("CPU snapshots require Linux or Windows.")
    if (directory / "capture.json").is_file():
        report(directory)


def perfetto_command(directory, metadata):
    tool = executable("SWAG_PRISM_TRACE_PROCESSOR", "trace_processor_shell")
    sql = (HERE / "profile.sql").read_text(encoding="utf-8")
    for marker, key in (("__PID__", "pid"), ("__START__", "start_ns"), ("__END__", "end_ns")):
        sql = sql.replace(marker, str(int(metadata[key])))
    return [tool, "query", "--format", "csv", "-f", "-", str(directory / "cpu.pftrace")], sql


def trace_rows(directory, metadata, windows):
    if windows:
        command, sql = [etw_executable(), "export", str(directory)], None
    else:
        command, sql = perfetto_command(directory, metadata)
    with (directory / "reporter.log").open("w", encoding="utf-8") as log:
        with subprocess.Popen(command, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=log,
                              encoding="utf-8", errors="replace") as process:
            timeout = threading.Timer(70, process.kill)
            timeout.start()
            try:
                if sql is not None:
                    process.stdin.write(sql)
                process.stdin.close()
                if windows:
                    for line in process.stdout:
                        kind, data = line.split("\t", maxsplit=1)
                        yield kind, json.loads(data)
                else:
                    for row in csv.reader(process.stdout):
                        if len(row) == 2 and row[0] != "kind":
                            yield row[0], json.loads(bytes.fromhex(row[1]))
                if process.wait():
                    raise RuntimeError("Could not read the native CPU trace. See reporter.log.")
            finally:
                timeout.cancel()
                if process.poll() is None:
                    process.kill()


class Occupancy:
    """Integrate observed scheduler intervals and retain exact zero-Prism gaps."""

    def __init__(self, start, end):
        self.start = start
        self.end = end
        self.buckets = [[0] * ((end - start + BUCKET_NS - 1) // BUCKET_NS) for _ in ROLES]
        self.changes = collections.defaultdict(lambda: [0, 0])
        self.cpus = set()
        self.thread_cpu = collections.Counter()

    def add(self, row):
        start = max(row["ts"], self.start)
        end = min(row["end"], self.end)
        if end <= start:
            return

        role = row["role"]
        self.cpus.add(row["cpu"])
        bucket = self.buckets[ROLES.index(role)]
        first = (start - self.start) // BUCKET_NS
        last = (end - self.start - 1) // BUCKET_NS
        for index in range(first, last + 1):
            boundary = self.start + index * BUCKET_NS
            bucket[index] += min(end, boundary + BUCKET_NS) - max(start, boundary)

        if role == "prism":
            self.thread_cpu[row["tid"]] += end - start
        if role in ("prism", "idle"):
            index = 0 if role == "prism" else 1
            self.changes[start][index] += 1
            self.changes[end][index] -= 1

    def idle_intervals(self):
        gap_start = None
        prism = idle = 0
        for ts, (prism_change, idle_change) in sorted(self.changes.items()):
            previous = prism if idle > 0 and prism <= 1 else None
            prism += prism_change
            idle += idle_change
            current = prism if idle > 0 and prism <= 1 else None
            if previous == current:
                continue
            if gap_start is not None:
                yield previous, gap_start, ts
            gap_start = ts if current is not None else None

    def write(self, directory, logical_cpus):
        with gzip.open(directory / "cpu.csv.gz", "wt", encoding="utf-8", newline="", compresslevel=1) as file:
            csv_out = csv.writer(file)
            csv_out.writerow(("start_ns", "duration_ns", "prism_cpu_ns", "other_cpu_ns",
                              "idle_cpu_ns", "unobserved_cpu_ns"))
            for index, observed in enumerate(zip(*self.buckets)):
                offset = index * BUCKET_NS
                width = min(BUCKET_NS, self.end - self.start - offset)
                unknown = max(0, width * logical_cpus - sum(observed))
                csv_out.writerow((offset, width, *observed, unknown))

        longest = {0: [], 1: []}
        for running, start, end in self.idle_intervals():
            entry = (end - start, start - self.start)
            heap = longest[running]
            if len(heap) < TOP:
                heapq.heappush(heap, entry)
            else:
                heapq.heappushpop(heap, entry)
        gaps = {count: [{"start_ns": offset, "duration_ns": duration}
                        for duration, offset in sorted(heap, reverse=True)]
                for count, heap in longest.items()}

        totals = dict(zip(ROLES, (sum(bucket) for bucket in self.buckets)))
        capacity = logical_cpus * (self.end - self.start)
        return {
            "logical_cpus": logical_cpus,
            "observed_cpus": sorted(self.cpus),
            "cpu_ns": totals,
            "unobserved_cpu_ns": max(0, capacity - sum(totals.values())),
            "prism_share_of_capacity": round(totals["prism"] / capacity, 6) if capacity else None,
            "longest_zero_prism_with_idle_cpu": gaps[0],
            "longest_single_prism_with_idle_cpu": gaps[1],
        }


def normalize_time(row, start):
    result = {**row, "ts": row["ts"] - start}
    if "end" in row:
        result["end"] -= start
    return result


def read_trace_events(path):
    opener = gzip.open if path.suffix == ".gz" else open
    with opener(path, "rt", encoding="utf-8") as source:
        return json.load(source)["traceEvents"]


def timing_distribution(samples, percentiles=(95,)):
    values = sorted(samples)
    if not values:
        return None
    return {"median_us": median(values),
            **{f"p{p}_us": values[ceil(p * len(values) / 100) - 1] for p in percentiles}}


def gpu_summary(events):
    """Sum measured GPU spans by frame and pass name before computing percentiles."""
    frames = {}
    for event in events:
        if event.get("ph") == "X" and event.get("cat") == "frame":
            args = event.get("args", {})
            if "frame_index" in args:
                frames[args["frame_index"]] = args

    frame_passes = collections.defaultdict(collections.Counter)
    for event in events:
        if event.get("ph") != "X" or event.get("cat") != "gpu":
            continue
        index = event.get("args", {}).get("frame_index")
        if index in frames and frames[index].get("gpu_timed", True) and "dur" in event:
            frame_passes[index][event["name"]] += event["dur"]

    pass_samples = collections.defaultdict(list)
    for passes in frame_passes.values():
        for name, duration in passes.items():
            pass_samples[name].append(duration)

    return {
        "frames": len(frames),
        "measured_frames": len(frame_passes),
        "unmeasured_frames": len(frames) - len(frame_passes),
        "calibrated_frames": sum(bool(frames[index].get("gpu_calibrated")) for index in frame_passes),
        "passes": [{"name": name, "measured_frames": len(samples), **timing_distribution(samples)}
                   for name, samples in sorted(pass_samples.items())],
    }


def cpu_jobs(events):
    """Yield the original name and kind of each recorded CPU job."""
    for event in events:
        category = event.get("cat")
        if event.get("ph") != "X" or category not in ("cpu", "wait"):
            continue
        args = event.get("args", {})
        if not args.get("job") or "dur" not in event:
            continue
        name = args.get("job_name", event["name"])
        kind = "wait" if category == "wait" or args.get("waits") else "work"
        yield (name, kind), event


def cpu_summary(events):
    """Report scoped CPU job durations and opt-in task dispatch delays."""
    duration = collections.defaultdict(list)
    dispatch = collections.defaultdict(list)
    inverted = collections.Counter()
    for key, event in cpu_jobs(events):
        duration[key].append(event["dur"])

        ready = event["args"].get("ready_us")
        if ready is not None:
            delay = event["ts"] - ready
            # A ready time and start time can round to opposite sides of the same instant.
            if delay < -0.002:
                inverted[key] += 1
            else:
                dispatch[key].append(round(max(delay, 0), 3))

    return {
        "jobs": [
            {"name": name, "kind": kind, "samples": len(samples),
             "duration": timing_distribution(samples, (95, 99)),
             "dispatch_samples": len(dispatch[name, kind]),
             "runnable_to_start": timing_distribution(dispatch[name, kind], (95, 99)),
             "ready_after_start": inverted[name, kind]}
            for (name, kind), samples in sorted(duration.items())
        ],
    }


def cpu_frame_totals(events):
    """Sum recorded job spans within each frame with a complete, unambiguous marker."""
    markers = collections.Counter()
    dropped = set()
    for event in events:
        if event.get("ph") != "X" or event.get("cat") != "frame":
            continue
        args = event.get("args", {})
        index = args.get("frame_index")
        if type(index) is not int or index < 0:
            continue
        markers[index] += 1
        if args.get("dropped_jobs", 0):
            dropped.add(index)

    ambiguous = {index for index, count in markers.items() if count > 1}
    complete = markers.keys() - dropped - ambiguous
    frame_jobs = collections.defaultdict(dict)
    for key, event in cpu_jobs(events):
        args = event["args"]
        index, job = args.get("frame_index"), args["job"]
        duration = event["dur"]
        if (type(index) is int and index in complete and type(job) is int and job > 0
                and type(duration) in (int, float) and 0 <= duration and isfinite(duration)):
            frame_jobs[index].setdefault(job, (key, args.get("parent"), duration))

    totals = collections.defaultdict(collections.Counter)
    roots = collections.defaultdict(collections.Counter)
    for index, jobs in frame_jobs.items():
        for key, parent, duration in jobs.values():
            totals[key][index] += duration
            if type(parent) is not int or parent not in jobs:
                roots[key[1]][index] += duration

    return {
        "frames": len(markers),
        "complete_frames": len(complete),
        "frames_with_dropped_jobs": len(dropped),
        "frames_with_ambiguous_index": len(ambiguous),
        "root_scopes": {kind: {"sampled_frames": len(roots[kind]),
                               "duration": timing_distribution([round(total, 3) for total in roots[kind].values()], (95, 99))}
                        for kind in ("work", "wait")},
        "jobs": [{"name": name, "kind": kind, "sampled_frames": len(samples),
                  "duration": timing_distribution([round(total, 3) for total in samples.values()], (95, 99))}
                 for (name, kind), samples in sorted(totals.items())],
    }


def notification_timing(notifications, timestamps):
    samples = []
    unmatched = inconsistent = 0
    for request, timestamp in notifications:
        if request not in timestamps:
            unmatched += 1
            continue
        delay = timestamp - timestamps[request]
        # Trace timestamps and durations are rounded independently to nanoseconds.
        if delay < -0.002:
            inconsistent += 1
            continue
        samples.append(round(max(delay, 0), 3))

    timings = timing_distribution(samples, (95, 99))
    if timings is not None:
        timings["median_us"] = round(timings["median_us"], 4)
    return len(samples), unmatched, inconsistent, timings


def presentation_summary(events):
    """Match one view's notifications to its request, replacement chain and submission timestamps."""
    requests, submissions, replacements = {}, {}, {}
    original_requests = {}
    publications = {}
    takes = {}
    notifications = []
    retirements = {}
    for event in events:
        args = event.get("args", {})
        request = args.get("frame_request")
        if not request:
            continue
        kind = event.get("cat"), event.get("ph")
        if kind == ("frame", "X"):
            submissions[request] = event_end(event)
        elif kind == ("request", "I"):
            requests[request] = event["ts"]
        elif kind == ("request_replaced", "I"):
            replacement = args.get("replacement_request")
            if (type(request) is int and type(replacement) is int
                    and 0 < request < replacement and request not in replacements):
                replacements[request] = replacement
                original = args.get("requested_us")
                if type(original) in (int, float) and 0 <= original <= event["ts"] + 0.002 and isfinite(original):
                    original_requests[request] = original
        elif kind in (("request_startup_failed", "I"), ("request_device_lost", "I")):
            last = args.get("last_frame_request")
            if type(request) is int and type(last) is int and 0 < request <= last:
                retirements.setdefault(kind[0], (request, last))
        elif kind == ("publication", "I"):
            publications.setdefault(request, event["ts"])
        elif kind == ("take", "I"):
            takes.setdefault(request, event["ts"])
        elif kind == ("presentation", "I"):
            notifications.append((request, event["ts"]))

    first_rejected, last_rejected = retirements.get("request_startup_failed", (0, 0))
    first_lost, last_lost = retirements.get("request_device_lost", (0, 0))
    last_replacements = set(replacements.values()) - replacements.keys()
    rendered = requests.keys() | submissions.keys()
    unfinished_chains = last_replacements - rendered
    notified = {request for request, _ in notifications}
    measured, unmatched, inconsistent, timings = notification_timing(notifications, submissions)
    requested, missing_request, before_request, request_timings = notification_timing(notifications, requests)
    published, missing_start_request, before_start_request, publication_timings = notification_timing(publications.items(), requests)
    presented, missing_publication, before_publication, presentation_timings = notification_timing(notifications, publications)
    taken, takes_unmatched, takes_inverted, take_timings = notification_timing(takes.items(), publications)
    shown, presentations_without_take, presentations_before_take, after_take = notification_timing(notifications, takes)
    # Each link advances the serial. Carry the first request's time through the chain,
    # including a missing time when the chain began outside the capture.
    chain_starts = {}
    for request in sorted(replacements):
        chain_starts[replacements[request]] = chain_starts.pop(request, original_requests.get(request))
    chain_starts = {request: time for request, time in chain_starts.items() if time is not None}
    chain_notifications = [notice for notice in notifications if notice[0] in last_replacements]
    chained, missing_start, before_start, chain_timings = notification_timing(chain_notifications, chain_starts)
    return {
        "timed_requests": len(submissions),
        "presentation_events": len(notifications),
        "timed_requests_without_presentation": len(submissions.keys() - notified),
        "unmatched_presentations": unmatched,
        "presentations_before_submission": inconsistent,
        "measured_presentations": measured,
        "submit_to_host_notification": timings,
        "recorded_host_requests": len(requests),
        "replaced_host_requests": len(replacements),
        "replacement_chains_with_completed_draw": len(last_replacements & rendered),
        "replacement_chains_without_completed_draw": len(unfinished_chains),
        "replacement_chains_with_startup_failure": sum(first_rejected <= request <= last_rejected
                                                       for request in unfinished_chains),
        "startup_failed_host_requests": last_rejected - first_rejected + 1 if first_rejected else 0,
        "replacement_chains_with_device_loss": sum(first_lost <= request <= last_lost for request in last_replacements),
        "device_lost_host_requests": last_lost - first_lost + 1 if first_lost else 0,
        "host_requests_without_presentation": len(requests.keys() - notified),
        "presentations_without_host_request": missing_request,
        "presentations_before_host_request": before_request,
        "presentations_timed_from_request": requested,
        "request_to_host_notification": request_timings,
        "publication_events": len(publications),
        "published_requests_without_presentation": len(publications.keys() - notified),
        "publications_without_host_request": missing_start_request,
        "publications_before_host_request": before_start_request,
        "publications_timed_from_request": published,
        "request_to_publication": publication_timings,
        "presentations_without_publication": missing_publication,
        "presentations_before_publication": before_publication,
        "presentations_timed_from_publication": presented,
        "publication_to_host_notification": presentation_timings,
        "take_events": len(takes),
        "published_requests_without_take": len(publications.keys() - takes.keys()),
        "taken_requests_without_presentation": len(takes.keys() - notified),
        "takes_without_publication": takes_unmatched,
        "takes_before_publication": takes_inverted,
        "takes_timed_from_publication": taken,
        "publication_to_take": take_timings,
        "presentations_without_take": presentations_without_take,
        "presentations_before_take": presentations_before_take,
        "presentations_timed_from_take": shown,
        "take_to_host_notification": after_take,
        "presentations_timed_from_replacement_chain": chained,
        "replacement_chain_presentations_without_start": missing_start,
        "presentations_before_replacement_chain_start": before_start,
        "replacement_chain_to_host_notification": chain_timings,
    }


def slowest_frames(frame_events, capture, occupancy):
    frames = [event for event in frame_events if event.get("cat") == "frame"]
    result = []
    for frame in sorted(frames, key=lambda event: -event["dur"])[:TOP]:
        start = capture["frame_origin_ns"] + round(frame["ts"] * 1000)
        end = start + round(frame["dur"] * 1000)
        first = max(0, (start - occupancy.start) // BUCKET_NS)
        last = max(first, min(len(occupancy.buckets[0]),
                              (end - occupancy.start + BUCKET_NS - 1) // BUCKET_NS))
        result.append({
            "frame": int(frame["name"].split()[-1]),
            "start_ns": start - occupancy.start,
            "submit_ns": end - occupancy.start,
            "duration_ns": end - start,
            "cpu_ns_in_overlapping_1ms_buckets": {
                role: sum(buckets[first:last]) for role, buckets in zip(ROLES, occupancy.buckets)
            },
        })
    return result


def report(directory):
    metadata = json.loads((directory / "capture.json").read_text(encoding="utf-8"))
    start, end = metadata["start_ns"], metadata["end_ns"]
    if not 0 <= end - start <= 60_000_000_000:
        raise RuntimeError("Invalid Prism capture time range.")
    windows = (directory / "cpu.etl").is_file()
    frame_events = read_trace_events(directory / "frames.json")
    occupancy = Occupancy(start, end)
    state_totals = collections.defaultdict(collections.Counter)
    wake_totals = collections.Counter()
    wait_reasons = collections.Counter()
    futex_waits = collections.Counter()
    names, symbols, loss = {}, collections.defaultdict(dict), []
    stacks, samples = collections.defaultdict(list), {}
    trace = {}
    detail_names = {"state": "thread-states.ndjson.gz", "wake": "wakeups.ndjson.gz"}
    if not windows:
        detail_names["futex"] = "futex.ndjson.gz"
    with contextlib.ExitStack() as context:
        timeline = context.enter_context(write_timeline(directory, metadata, frame_events))
        details = {kind: context.enter_context(gzip.open(directory / name, "wt", encoding="utf-8", compresslevel=1))
                   for kind, name in detail_names.items()}
        for kind, row in trace_rows(directory, metadata, windows):
            if kind in details:
                details[kind].write(json.dumps(normalize_time(row, start), separators=(",", ":")) + "\n")
            if kind == "trace":
                trace = row
            elif kind == "sched":
                occupancy.add(row)
            elif kind == "thread":
                names[row["tid"]] = row["name"]
            elif kind == "state" and row["end"] > row["ts"]:
                timeline.thread_state(row)
                duration = row["end"] - row["ts"]
                state_totals[row["tid"]][row["state"]] += duration
                if row.get("reason") and row["state"] not in ("Running", "R", "R+"):
                    wait_reasons[(row["tid"], row["reason"], row.get("blocking_stack"))] += duration
            elif kind == "wake":
                if row["blocked_ns"]:
                    key = (row["tid"], row["waker_tid"], row["waker_pid"], row.get("waker"), row.get("irq"))
                    wake_totals[key] += row["blocked_ns"]
            elif kind == "futex_wait":
                futex_waits[(row["tid"], row["address"])] += row["blocked_ns"]
            elif kind == "symbol":
                stack, depth = row.pop("stack"), row.pop("depth")
                symbols[stack][depth] = row
            elif kind == "stack":
                stacks[row["tid"]].append((row["samples"], row["stack"]))
            elif kind == "sample_count":
                samples[row["tid"]] = {"count": row["samples"], "with_stack": row["with_stack"]}
            elif kind == "sample":
                timeline.sample(row)
            elif kind == "loss":
                loss.append(row)

        if end > start and not occupancy.cpus:
            raise RuntimeError("The capture contains no scheduler intervals in the requested time range. "
                               "See collector.log and reporter.log.")

        logical_cpus = max(trace.get("cpus") or metadata.get("logical_cpus") or 0, len(occupancy.cpus), 1)
        cpu = occupancy.write(directory, logical_cpus)
        timeline.finish(names, symbols, occupancy.thread_cpu)

    tids = set(names) | set(occupancy.thread_cpu) | set(samples)
    ordered = sorted(tids, key=lambda tid: (-occupancy.thread_cpu[tid], tid))
    threads = [{
        "tid": tid, "name": names.get(tid), "cpu_ns": occupancy.thread_cpu[tid],
        "state_ns": dict(state_totals[tid]), "samples": samples.get(tid, {"count": 0, "with_stack": 0}),
        "hot_stacks": [{"samples": count, "leaf_first": [stack[depth] for depth in sorted(stack)]}
                       for count, callsite in sorted(stacks[tid], reverse=True)[:3]
                       for stack in [symbols[callsite]]],
    } for tid in ordered[:TOP]]
    wake_dependencies = [
        {"tid": tid, "waker_tid": waker_tid, "waker_pid": waker_pid, "waker": waker,
         "irq": irq, "blocked_ns": duration}
        for (tid, waker_tid, waker_pid, waker, irq), duration in wake_totals.most_common(TOP)
    ]
    quality = {
        "trace_bounds_ns": trace,
        "scheduler_seen": bool(occupancy.cpus),
        "sample_count": sum(row["count"] for row in samples.values()),
        "samples_with_stack": sum(row["with_stack"] for row in samples.values()),
        "loss": loss[:TOP],
        "loss_record_count": len(loss),
        "capture_start_observed": trace.get("start", end) <= start,
        "capture_end_observed": trace.get("end", 0) >= end,
    }
    with gzip.open(directory / "stacks.ndjson.gz", "wt", encoding="utf-8", compresslevel=1) as file:
        for id, stack in sorted(symbols.items()):
            entry = {"id": id, "leaf_first": [stack[depth] for depth in sorted(stack)]}
            file.write(json.dumps(entry, separators=(",", ":")) + "\n")

    json_file(directory / "summary.json", {
        "schema": 1,
        "backend": "windows-etw" if windows else "linux-perfetto",
        "capture": metadata,
        "cpu": cpu,
        "gpu": gpu_summary(frame_events),
        "quality": quality,
        "thread_count": len(tids),
        "threads": threads,
        "wake_dependencies": wake_dependencies,
        "blocked_waits": [{"tid": tid, "reason": reason, "stack": stack, "blocked_ns": duration}
                          for (tid, reason, stack), duration in wait_reasons.most_common(TOP)],
        "futex_waits": [{"tid": tid, "address": address, "blocked_ns": duration}
                        for (tid, address), duration in futex_waits.most_common(TOP)],
        "slowest_frames": slowest_frames(frame_events, metadata, occupancy),
        "files": {"timeline": TIMELINE_FILE, "native_trace": "cpu.etl" if windows else "cpu.pftrace",
                  "occupancy": "cpu.csv.gz", "stacks": "stacks.ndjson.gz",
                  "frames": "frames.json", "streaming": "streaming.ndjson", **detail_names},
    })


def prefix_replay_frames(path):
    """Read the CPU recording and calibrated GPU spans of the delayed screen-pass replay."""
    events = read_trace_events(path)
    frames = collections.defaultdict(list)
    for event in events:
        index = event.get("args", {}).get("frame_index")
        if index is not None and event.get("ph") == "X":
            frames[index].append(event)

    tails = {"replay late overlay 0ms": 0, "replay late overlay 20ms": 20}
    groups = collections.defaultdict(list)
    for index, frame in sorted(frames.items()):
        jobs = [event for event in frame if event.get("cat") == "cpu"]
        tail = [job for job in jobs if job["name"] in tails]
        if not tail:
            continue
        named = collections.defaultdict(list)
        for job in jobs:
            named[job["args"].get("job_name", job["name"])].append(job)
        stamp = [event for event in frame if event.get("cat") == "frame"]
        if len(tail) != 1 or len(stamp) != 1 or not named["compile graph"] or not named["submit"]:
            raise ValueError(f"Frame {index} has incomplete replay timing")
        tail, stamp = tail[0], stamp[0]
        if stamp["args"].get("dropped_jobs", 0):
            raise ValueError(f"Frame {index} dropped profiler jobs")

        compile_end = max(event_end(job) for job in named["compile graph"])
        submit = min(named["submit"], key=lambda job: job["ts"])
        parts = [job for job in jobs if job["args"].get("parent") == tail["args"]["parent"]]
        first_list = min(map(event_end, parts))
        tail_end = event_end(tail)
        occupying = collections.Counter()
        for job in parts:
            if job["tid"] == submit["tid"]:
                overlap = min(event_end(job), tail_end) - max(job["ts"], first_list)
                if overlap > 0:
                    occupying[job["name"]] += overlap

        gpu = [event for event in frame if event.get("cat") == "gpu"]
        gpu_window = None
        if stamp["args"].get("gpu_timed", True) and stamp["args"].get("gpu_calibrated") and gpu:
            first_gpu = min(event["ts"] for event in gpu)
            deviation = stamp["args"].get("gpu_clock_deviation_ns", 0) / 1000
            gpu_window = first_gpu - compile_end, max(map(event_end, gpu)) - compile_end, first_gpu + deviation < tail_end
        groups[tails[tail["name"]]].append((first_list - compile_end, tail["tid"] == submit["tid"], occupying, gpu_window))

    if not groups:
        raise ValueError("The timeline has no delayed screen-pass replay frames")
    return groups


def event_end(event):
    return event["ts"] + event["dur"]


def trial_timings(samples):
    result = timing_distribution(samples)
    if result is None:
        return "—"
    return f"{result['median_us']:.1f} / {result['p95_us']:.1f}"


def report_prefix_replay(path):
    groups = prefix_replay_frames(path)
    print("Median / p95 in microseconds")
    print("| Tail delay (ms) | Frames | Calibrated | GPU before tail | Tail on submitter | Submitter recording | First list ready | First GPU work | Last GPU work |")
    print("| ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |")
    for delay, frames in sorted(groups.items()):
        gpu = [window for _, _, _, window in frames if window is not None]
        tail_on_submitter = sum(same_thread for _, same_thread, _, _ in frames)
        submitter = trial_timings(sum(occupying.values()) for _, _, occupying, _ in frames)
        first = trial_timings(first for first, _, _, _ in frames)
        gpu_start = trial_timings(start for start, _, _ in gpu)
        gpu_end = trial_timings(end for _, end, _ in gpu)
        early_gpu = sum(early for _, _, early in gpu)
        print(f"| {delay} | {len(frames)} | {len(gpu)} | {early_gpu} | {tail_on_submitter} | "
              f"{submitter} | {first} | {gpu_start} | {gpu_end} |")

    for delay, frames in sorted(groups.items()):
        by_pass = collections.Counter()
        for _, _, occupying, _ in frames:
            by_pass.update(occupying)
        if by_pass:
            labels = ", ".join(f"{name} ({duration:.1f} µs)" for name, duration in by_pass.most_common())
            print(f"\nSubmitter recording at {delay} ms delay, total across these frames. {labels}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="action", required=True)
    capture = commands.add_parser("record")
    capture.add_argument("directory", type=Path)
    capture.add_argument("pid", type=int)
    existing = commands.add_parser("report")
    existing.add_argument("directory", type=Path)
    prefix = commands.add_parser("prefix-replay", help="compare the delayed screen-pass replay")
    prefix.add_argument("timeline", type=Path)
    gpu = commands.add_parser("gpu-summary", help="summarize the measured GPU passes in a Prism trace")
    gpu.add_argument("timeline", type=Path)
    cpu = commands.add_parser("cpu-summary", help="summarize the duration and dispatch delay of Prism CPU jobs")
    cpu.add_argument("timeline", type=Path)
    cpu.add_argument("--frame-totals", action="store_true", help="also sum job durations by frame")
    presentation = commands.add_parser("presentation-summary", help="summarize latency from request and CPU submission to host presentation notifications")
    presentation.add_argument("timeline", type=Path)
    args = parser.parse_args()
    try:
        if args.action == "record":
            record(args.directory, args.pid)
        elif args.action == "report":
            report(args.directory)
        elif args.action == "prefix-replay":
            report_prefix_replay(args.timeline)
        elif args.action == "gpu-summary":
            print(json.dumps(gpu_summary(read_trace_events(args.timeline)), indent=2))
        elif args.action == "cpu-summary":
            events = read_trace_events(args.timeline)
            summary = cpu_summary(events)
            if args.frame_totals:
                summary["frame_totals"] = cpu_frame_totals(events)
            print(json.dumps(summary, indent=2))
        else:
            print(json.dumps(presentation_summary(read_trace_events(args.timeline)), indent=2))
    except (OSError, RuntimeError, ValueError, subprocess.SubprocessError) as error:
        print(str(error), file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
