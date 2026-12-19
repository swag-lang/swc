# Profile a Prism View

A snapshot records CPU scheduling for the machine and sampled call stacks for the process
hosting the selected Prism view. The view adds frame boundaries, its existing CPU job and GPU
pass timings, and image and mesh loader counts. The OS collects thread scheduling and stacks
without source tags. Build the program with `-bc release --debug` to preserve names and native
unwind information for an optimized workload.

## Set up the recorder

Set `SWAG_PRISM_PROFILE_TOOL` to the absolute path of `tools/std/prism/profile.py` before
launching the host. The host needs Python 3 on PATH as `python3` on Linux or `python.exe` on
Windows. Keep the profile tool, its timeline writer, and its SQL file together.

- **Linux** uses Perfetto v60 with `tracebox` and `trace_processor_shell` on PATH. Set
  `SWAG_PRISM_TRACEBOX` and `SWAG_PRISM_TRACE_PROCESSOR` to use explicit executable paths.
  The host session needs access to tracefs and permission to record system-wide perf events
  and unwind its process. Tracebox records scheduler transitions and wakeups, plus futex
  syscall events when tracefs exposes them. It requests 499 CPU samples per second per CPU.
- **Windows x64** uses a private ETW session. Publish the recorder with
  `dotnet publish tools/std/prism/etw/prism-etw.csproj -c Release -r win-x64 --self-contained false -o <output>`
  and set `SWAG_PRISM_ETW` to the resulting `prism-etw.exe`. The .NET 8 runtime must be installed
  on the capture machine. Start the host in a Windows session with kernel profiling permission.
  ETW records context switches, ready-thread events, CPU samples at the system profiling
  interval, and blocking stacks. Keep matching PDBs beside the binaries or set
  `SWAG_PRISM_SYMBOL_PATH` to local symbol directories separated by semicolons.

## Record

In Swag Scope, open a model, open the lens with Ctrl+Space, and search for **Start Profiling**,
**Profile for 5 Seconds**, or **Stop Profiling**. The bottom-right log reports the number of frames
completed while recording. A different Prism host can register the same commands using
`Prism.ViewCommands`.

For automation, pass the target returned by Scope's `get_camera` or `list_commands` to
`run_command` with `name: "prism.view.profile"`. Supply one of the following argument vectors.

| `arguments` | Effect |
| --- | --- |
| `["--start"]` | Start a manual capture with a 60-second limit. |
| `["--stop"]` | Stop the capture on this view and write the report. |
| `["--duration-ms=2500"]` | Record for 2,500 ms after the OS recorder is ready. The range is 1 to 60,000 ms. |
| `[]` | Read `phase`, `frames`, `directory`, `report`, and `error`. |

A start first reports `starting`. Poll until `recording` before driving a camera move if you
want to exclude startup. Use several seconds for streaming and shorter captures for a stable
camera. After `stopping` and `writing`, `complete` returns the path of `summary.json`.
A `failed` result includes the diagnostic and the capture directory. Only one view in a given
process can own a snapshot at a time. The host decides when to render, so a stopped, hidden, or
idle view can produce zero frames while the OS trace records activity.

Reports go under `Swag/Prism/Profiles` in the user's application data directory. This is
`%APPDATA%` on Windows and `${XDG_DATA_HOME:-~/.local/share}` on Linux. Each capture has its own
directory. The OS trace is capped at 128 MiB. Check the coverage fields for lost events, a
capture that hit the file limit, or cores that did not have an observed scheduling interval.

## Explore one timeline

Open `timeline.json.gz` in [Perfetto](https://ui.perfetto.dev/) on either platform. Zoom into a
frame in **Prism frames** and pin **CPU gaps** to keep unused capacity beside the frame. A gap
marks observed idle cores while the trace shows zero or one running thread from the profiled
process. Expand **Prism thread states** for running, runnable, and blocked intervals and wakeups.
The OS thread IDs match the **Prism CPU jobs** tracks. **Logical CPUs** shows Prism, other processes, and idle
spans per core, with adjacent background intervals grouped. **CPU occupancy** gives 1 ms means
in equivalent logical cores, including unobserved capacity.

Prism frames, CPU jobs, GPU passes, and the loader counters share the scheduler's time axis.
The **System capture** span marks its requested window. A frame may begin before that span, and
its GPU work may finish after it. An uncalibrated GPU pass uses the submission time as its origin,
as indicated by `gpu_calibrated` on its frame. The native trace retains the sampled call stacks
and full scheduler details. When the first frame began before recording, use the start of
**System capture** to compare the viewer's time with the offsets in the report.

## Read the report

Start with `summary.json`. It ranks the busiest threads and stacks, slowest frames, blocked waits,
wake-up links, and the longest intervals with idle CPU capacity and zero or one running thread
from the profiled process. Check `quality` before attributing a gap. The `prism` CPU category
includes the entire process hosting Prism, including its UI, workers, and driver threads.
The remaining capacity is split into other processes, observed idle time, and time for which
the trace has no scheduler evidence. These figures describe scheduled threads. Interrupts may
run while the scheduler still reports the interrupted thread.

| File | Use |
| --- | --- |
| `timeline.json.gz` | Synchronized scheduling, CPU occupancy, Prism frames, GPU passes, and streaming. Open the gzip file directly in Perfetto. |
| `cpu.csv.gz` | CPU time in 1 ms buckets. Divide a category's CPU nanoseconds by the bucket's duration to get equivalent logical cores, or also divide by `cpu.logical_cpus` to get its share of total capacity. |
| `thread-states.ndjson.gz` | Time ranges per OS thread ID. `Running` is scheduled, `R` is ready, and `R+` is runnable after preemption. Other states are the OS blocking states. On Windows, `blocking_stack` refers to `stacks.ndjson.gz` when the report retained the stack. |
| `wakeups.ndjson.gz` | Observed ready events with the waking thread, blocking duration when available, and scheduling delay after the wake. An interrupt or a thread that completes I/O can be the waker. A wake is evidence of who made the thread runnable at that instant. |
| `futex.ndjson.gz` | Linux futex operations and addresses when present in the trace. The summary attributes off-CPU time that overlaps an observed futex wait. Several synchronization primitives use futexes. A futex address or wake event alone cannot establish lock ownership. |
| `frames.json` | Prism's frame timeline for Perfetto. Each frame has CPU jobs with OS thread IDs and parent links, plus GPU passes. Jobs marked `waits` are measured spans that wait. The frame reports whether GPU timestamps were calibrated to the CPU clock. |
| `streaming.ndjson` | Image and mesh loader readings as each view request completes. Each loader array contains queued reads, active reads, loads waiting on dependencies or decode slots, active decodes, and cumulative bytes read. |
| `cpu.pftrace` or `cpu.etl` | Native scheduling and stack trace. Use Perfetto on Linux or Windows Performance Analyzer on Windows to inspect a time range at full resolution. The raw trace contains system activity. |
| `capture.json` | Process ID, time origins and frame counts. `frames` counts completed view requests. GPU timing can arrive later, so `timed_frames` can be smaller. Detailed frame statistics use an 8 MiB recording budget and streaming records are capped at 12,000 frames. |

The CPU CSV, thread states, and wakeups express time in nanoseconds from
`capture.start_ns`. For a frame event, multiply its microsecond timestamp by 1,000, add
`capture.frame_origin_ns`, and subtract `capture.start_ns`. A negative frame start denotes a
frame that began before recording. Use the same subtraction for `complete_ns` in the streaming
file. The slow-frame summary reports CPU time in the 1 ms buckets that overlap each frame.

Regenerate the report on the same platform with `python3 tools/std/prism/profile.py report <capture-directory>`
or `python` on Windows. This also adds the synchronized timeline to older complete captures.
The recorder and report logs stay in the directory.
