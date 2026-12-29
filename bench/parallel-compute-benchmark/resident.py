"""Measure resident.swgs in fresh processes on one or more adapters."""

import argparse
from collections import Counter
import json
import os
from pathlib import Path
import platform
import shlex
import subprocess
import sys
import tempfile


BENCH = Path(__file__).resolve().parent
REPO = BENCH.parents[1]
CPU_BACKENDS = {"cpu": "pool", "serial": "serial"}
EXECUTABLE = "resident.exe" if os.name == "nt" else "resident"
DEFAULT_COMPILER = REPO / "tools/compiler/swc/.output/release" / ("swc.exe" if os.name == "nt" else "swc")


def options():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--compiler", default=os.environ.get("SWC_COMPILER", str(DEFAULT_COMPILER)))
    parser.add_argument("--backend", choices=("gpu", "vulkan", "softgpu", *CPU_BACKENDS), default="gpu")
    parser.add_argument("--adapter", action="append", help="Vulkan adapter substring. May be repeated.")
    parser.add_argument("--path", choices=("resident", "sync"), action="append", help="Defaults to both paths on a compute device.")
    parser.add_argument("--elements", type=int, default=8193)
    parser.add_argument("--passes", type=int, default=8)
    parser.add_argument("--cold-runs", type=int, default=10)
    parser.add_argument("--no-queue-timing", action="store_true")
    parser.add_argument("--validate", action="store_true", help="Run a separate Vulkan parity check after timing.")
    args = parser.parse_args()
    if not (1 <= args.elements <= 1048576 and 1 <= args.passes <= 64 and 1 <= args.cold_runs <= 100):
        parser.error("Use 1 to 1048576 elements, 1 to 64 passes, and 1 to 100 cold runs.")
    if args.backend in CPU_BACKENDS and args.path:
        parser.error("Device paths require a compute device.")
    if args.backend not in ("gpu", "vulkan") and (args.adapter or args.validate):
        parser.error("Adapter selection and Vulkan validation require gpu or vulkan.")
    return args


def percentiles(values):
    ordered = sorted(values)
    count = len(ordered)
    return {
        "samples": count,
        "p50_ns": ordered[(50 * count + 99) // 100 - 1] if count else None,
        "p95_ns": ordered[(95 * count + 99) // 100 - 1] if count else None,
    }


def fields(line):
    return dict(word.split("=", 1) for word in shlex.split(line) if "=" in word)


def invoke(binary, args, adapter, path, *, validation=False):
    argv = [str(binary), args.backend, str(args.elements), str(args.passes)]
    env = dict(os.environ, SWAG_GPU_VALIDATION="1" if validation else "0")
    if adapter:
        env["SWAG_VULKAN_ADAPTER"] = adapter
    if path == "sync":
        argv.append("sync")
    if validation:
        argv.append("check")
    else:
        env.pop("VK_INSTANCE_LAYERS", None)
        env.pop("VK_LOADER_LAYERS_ENABLE", None)
        disabled = env.get("VK_LOADER_LAYERS_DISABLE")
        env["VK_LOADER_LAYERS_DISABLE"] = ",".join(filter(None, (disabled, "VK_LAYER_KHRONOS_validation")))
        argv.append("samples")
        if args.backend not in CPU_BACKENDS and not args.no_queue_timing:
            argv.append("timing")
    run = subprocess.run(argv, cwd=REPO, env=env, text=True, capture_output=True)
    if run.returncode:
        raise RuntimeError(f"exit {run.returncode}\n{run.stdout}{run.stderr}".rstrip())
    return run.stdout.splitlines()


def run_sample(binary, args, adapter, path):
    lines = invoke(binary, args, adapter, path)
    host = fields(next(line for line in lines if line.startswith("request=")))
    samples = [fields(line) for line in lines if line.startswith("sample=")]
    for sample in samples:
        sample["queue_state"] = sample["queue_state"].rsplit(".", 1)[-1]
    if [int(sample["sample"]) for sample in samples] != list(range(int(host["warm_samples"]) + 1)):
        raise ValueError("the benchmark did not return every sample in order")
    if args.backend == "gpu" and host["actual"] != "vulkan-hardware":
        raise ValueError(f"strict GPU returned {host['actual']}")

    trace_prefix = "source_upload_bytes=" if args.backend in CPU_BACKENDS else "device="
    trace = fields(next(line for line in lines if line.startswith(trace_prefix)))
    caps = next((fields(line) for line in lines if line.startswith("device_caps ")), {})
    driver = next((fields(line) for line in lines if line.startswith("peak_driver_bytes=")), {})
    if driver and driver["validation"] != "false":
        raise ValueError("the measurement used Vulkan validation")
    return host, samples, trace, caps, driver


def summarize(runs):
    host, _, trace, caps, _ = runs[0]
    if any((run[0]["actual"], run[2].get("identity")) != (host["actual"], trace.get("identity")) for run in runs):
        raise ValueError("adapter identity changed during sampling")
    cold_queue = [sample for run in runs for sample in run[1][:1]]
    warm_queue = [sample for run in runs for sample in run[1][1:]]
    peaks = [int(run[4]["peak_driver_bytes"]) for run in runs if run[4]]
    return {
        "actual": host["actual"],
        "clock": "Vulkan graphics queue" if host["actual"].startswith("vulkan-") else None,
        "trace": trace,
        "capabilities": caps,
        "peak_driver_bytes": max(peaks, default=None),
        "host_cold_total": percentiles([int(run[0]["cold_total_ns"]) for run in runs]),
        "host_cold_open": percentiles([int(run[0]["startup_ns"]) for run in runs]),
        "host_cold_setup": percentiles([int(run[0]["setup_ns"]) for run in runs]),
        "host_cold_first": percentiles([int(run[0]["first_ns"]) for run in runs]),
        "host_warm": percentiles([int(sample["host_ns"]) for sample in warm_queue]),
        "queue_cold": percentiles([int(sample["queue_ns"]) for sample in cold_queue if sample["queue_state"] == "Measured"]),
        "queue_warm": percentiles([int(sample["queue_ns"]) for sample in warm_queue if sample["queue_state"] == "Measured"]),
        "queue_cold_states": dict(Counter(sample["queue_state"] for sample in cold_queue)),
        "queue_warm_states": dict(Counter(sample["queue_state"] for sample in warm_queue)),
        "timestamp_writes_per_sample": sorted({int(sample["timestamp_writes"]) for sample in cold_queue + warm_queue}),
    }


def main():
    args = options()
    adapters = args.adapter or [os.environ.get("SWAG_VULKAN_ADAPTER") if args.backend in ("gpu", "vulkan") else None]
    paths = [CPU_BACKENDS[args.backend]] if args.backend in CPU_BACKENDS else args.path or ["resident", "sync"]
    reports = []
    with tempfile.TemporaryDirectory(prefix="swag-resident-") as directory:
        output = Path(directory)
        subprocess.run(
            [args.compiler, "build", "-f", str(BENCH / "resident.swgs"), "-bc", "release", "-ak", "executable",
             "-n", "resident", "--out-dir", directory, "--work-dir", str(output / "work")],
            cwd=REPO, env=dict(os.environ, SWAG_PATH=str(REPO)), check=True, stdout=sys.stderr,
        )
        binary = output / EXECUTABLE
        for adapter in adapters:
            for path in paths:
                report = {"host": platform.platform(), "request": args.backend, "selector": adapter, "path": path,
                          "elements": args.elements, "passes": args.passes}
                reports.append(report)
                try:
                    runs = [run_sample(binary, args, adapter, path) for _ in range(args.cold_runs)]
                    report.update(status="measured", **summarize(runs))
                except (RuntimeError, ValueError, KeyError, StopIteration) as error:
                    report.update(status="failed", error=str(error) or "benchmark output was incomplete")

        by_adapter = {}
        for report in reports:
            if report["status"] != "measured":
                continue
            identity = report["trace"].get("identity")
            previous = by_adapter.setdefault(report["selector"], identity)
            if identity != previous:
                report.update(status="failed", error="adapter identity differs between paths")

        if args.validate:
            for report in reports:
                if report["status"] != "measured":
                    continue
                try:
                    lines = invoke(binary, args, report["selector"], report["path"], validation=True)
                    check = fields(next(line for line in lines if line.startswith("check=pass ")))
                    trace = fields(next(line for line in lines if line.startswith("device=")))
                    driver = fields(next(line for line in lines if line.startswith("peak_driver_bytes=")))
                    if (check["actual"] != report["actual"] or trace["identity"] != report["trace"]["identity"] or
                            driver["validation"] != "true" or driver["validation_messages"] != "0" or driver["state_mismatches"] != "0"):
                        raise ValueError("validated execution did not match the measured adapter")
                    report["validated_parity"] = "passed"
                except (RuntimeError, ValueError, KeyError, StopIteration) as error:
                    report.update(status="failed", validated_parity="failed", error=str(error) or "validation output was incomplete")

    for report in reports:
        print(json.dumps(report, sort_keys=True))
    return int(any(report["status"] == "failed" for report in reports))


if __name__ == "__main__":
    raise SystemExit(main())
