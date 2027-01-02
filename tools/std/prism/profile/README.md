# Profile a Prism View

In Swag Scope, start opening a model and press **F9** when the viewer is available to start
profiling. Press **F9** again or click the
cross on the bottom-right HUD line to stop. The line shows the number of frames completed so
far. The lens offers the same action as **Start Profiling** or **Stop Profiling**.

Click the timeline file in the confirmation toast, or choose **Open Last Performance Trace**
in the lens, to open a timeline tab in Swag Scope. Opening milestones, frames and GPU queues
appear above the CPU threads. Scroll over the timeline to zoom around the pointer, drag to move
through time, and select an event to inspect its timing. The overview moves the current time
window through the capture and shows recorded work. Waits are muted on their tracks.
Frame a selected frame to include its GPU passes. Scope outlines those passes using their frame
index, even if they ran during submission of a later frame. The inspector shows the arguments
from the JSON event, including asset type, name, and bytes read when Prism provides them.

Swag Scope recognizes Chrome Trace Event JSON by content, including gzip-compressed
`timeline.json.gz`. It can also read native `.perfetto-trace` and `.pftrace` files through
the [Perfetto Trace Processor](https://perfetto.dev/docs/analysis/trace-processor).
Put `trace_processor_shell` on PATH or set `SWAG_SCOPE_TRACE_PROCESSOR` to its executable path.
Existing `SWAG_PRISM_TRACE_PROCESSOR` settings still work as a fallback.

Use **Show Last Perfetto Trace** to reveal the timeline in the file manager if you need to open it
in [Perfetto](https://ui.perfetto.dev/). **Open Last Profile Report** opens `summary.json` in a Scope
tab for capture counts and paths.

## Read the timeline

- **Frames** marks the interval up to CPU submission. Match `frame_index` to follow the same
  frame's GPU work after submission.
- **Host publication** records when the view publishes a CPU image or makes a borrowed target
  offer visible to its presenter. An offer can be published before its graphics ticket completes.
  `capture.json` counts publication events and the older ones that newer events replaced.
- **Presenter take** records when `View.takeFrame` or `View.takeBorrowedFrame` delivers a frame.
  Empty takes leave no event. `capture.json` counts takes and the older ones that newer events replaced.
- **Host presentation** records when the presenter first reports each newly displayed request
  through `View.setPresentedFrame`. Match `frame_request` to the corresponding event on the
  **Frames** track, which carries queue tickets and any hosted submission serial. The timestamp
  measures the host notification and can precede display scanout. `capture.json` counts recorded
  notifications and the older ones that newer notifications replaced.
- **Host requests** marks the original request time of each draw completed while the capture was
  recording. The request timestamp must also fall within the recording window. A
  `request_replaced` event marks when a host request replaced a pending draw. It carries the
  pending serial as `frame_request` and the new serial as `replacement_request`. If the pending
  request began within the capture, `requested_us` gives its original timestamp on the trace
  clock. One frame can replace another and then be replaced in turn. `capture.json` reports
  `replaced_request_events` and, for the older events that newer ones took the place of,
  `overwritten_replaced_request_events`.
  A `request_startup_failed` event records the first observed rejection and identifies the inclusive
  range of requests retired during capture with `frame_request` and `last_frame_request`.
  `capture.json` counts these requests as `startup_failed_requests`. The `request_device_lost`
  event uses the same range for requests retired after device loss without a published frame
  result. `device_lost_requests` counts that range.
- **Prism CPU** has one track per thread with recorded jobs. Perfetto sorts the tracks by their
  operating system names, such as **Prism Device** or **Swag Job**. Threads with the same name
  sort by ID. Threads with no name appear last and display their ID. Parallel jobs appear on
  their own tracks.
- Streaming plans, read dispatch, file reads and decodes appear on the threads that performed
  them. These operations can span frames. Reads, decodes and cache lookups show the asset name
  and type when the loader knows them. Read byte counts appear in the event details.
  **Texture Loader** and **Mesh Loader** dispatch reads for their respective asset types.
- **Look up cooked asset** separates making the key, reading the local file metadata and pack
  index, and recording recency for eviction. A lookup can include a shared-tier read. With a
  bounded local cache, a streaming hit refreshes the disk timestamp when it is at least ten
  minutes old.
- Cooked textures read directly from a shared cache are checked during the read.
  **Verify cooked texture** breaks down time waiting for loader locks, checking chunks,
  publishing results, scheduling work and submitting reads. **Check texture chunks** reports
  the elapsed time summed across chunk hashes in `hash_us`. A wait for the dispatch lock is nested
  inside **Submit streaming reads**. Local texture uploads from contiguous raw chunks finish at
  read completion.
- Cooked mesh LODs and cluster pages read from the local cache skip the per-chunk hash.
  Mesh packs keep their format and range checks, and chunks read directly from a shared
  cache are verified.
- **Transfer traced proxy geometry** starts when the device queues the geometry and lasts until
  Prism observes completion and publishes the tables. `transfer_bytes` includes new data and
  any existing data copied into replacement buffers.
- **Complete proxy acceleration batch** covers the time from preparing a Vulkan batch until the
  device thread observes its finished fence. **Record and submit proxy acceleration** covers
  the worker portion on the Prism Proxy track. The batch reports its proxy and triangle counts,
  its time budget and its measured build time. The budget is 15% of the view's target frame time
  (`render.targetFps`). The admission window shrinks when a multi-proxy batch overruns
  and recovers as later builds fit. Compare `admission_us`, `predicted_us` and `build_us` in the
  batch details. The first batch measures a single proxy before adapting. Its extra spans on the
  Prism Proxy track time the build command, barrier, command-buffer end and submission.
  `gpu_timed` distinguishes GPU timestamps from the measured submission-to-fence interval on
  a queue without timestamps.
- On an adapter that needs streamed builder preparation, Swag Scope first presents a frame.
  **Prewarm fast-build proxy acceleration** or **Prewarm fast-trace proxy acceleration** then
  records an indexed bottom-level build on the Prism Proxy worker with no GPU submission. The
  same worker records the real builds. Their `fast_build_count` and `opaque_build_count` fields
  show which preference and geometry flags took effect.
- **Opening** shows when the host requested the model, when scene import finished, when the
  graphics device and renderer were ready, when the first frame was presented and when opening
  streaming stopped needing service. On an opening capture, the Prism View thread shows the
  startup work that led to those milestones, including work before F9. A capture started after
  opening settles starts with the work of that capture.
  The Vulkan pipeline-cache file is read on a worker during device and shader-cache setup. The
  view thread shows any remaining wait for the file before it creates the native cache object.
  **Prepare HUD font atlas** shows the CPU preparation that overlaps Vulkan startup.
- **Queue prepared pipeline**, **Queue base material pipeline** and **Queue exact material pipeline**
  measure time from enqueue to the start of work on the thread shown. **Load pipeline SPIR-V** and
  **Cook pipeline SPIR-V** include shader cache work. **Compile shader to SPIR-V** measures the compiler
  call within a cache miss. **Vulkan create graphics pipeline** and **Vulkan create compute pipeline**
  measure the native driver calls. Pipeline events have their own capacity so frequent streaming
  events cannot crowd them out.
- **Declare render passes** groups the CPU work that builds the frame graph. Its children show
  setup and shadows, tracing and probes, visibility, lighting, forward shading, overlays,
  transparency and output. **Compile render passes** measures the next step. The GPU tracks
  show how long the declared passes actually run.
- Explicit waits appear on the thread that called the wait. View and read-dispatch waits shorter
  than 0.5 ms are omitted. A blank interval has no recorded event on that track.
- **Prism GPU** has one track per queue. Each box is a named GPU pass. For an uncalibrated GPU
  pass, the CPU submission timestamp is used as the origin.
- A frame with virtual shadow readback reports pages requested, invalidated, drawn without
  cached depths, redrawn, cached, and still waiting. Invalidation counts pages marked stale in
  that frame, including pages the camera did not request. A redraw can refresh a page that
  became stale on an earlier frame. Subtract the stale pages still waiting from all waiting pages
  to count those without usable depth. Compare these fields with the **virtual shadow row** times
  for the same `frame_index`. Repeated feedback counts readbacks from older cluster geometry
  for which the affected shadow levels were already invalidated.

In Swag Scope, the histogram button beside **Overview** opens frame analysis for traces
with frame markers. The chart and
ranked table open the corresponding frame in the timeline. Set a budget in milliseconds to
show only overruns. Each chart bar represents the longest period in its time bucket. The
median and p95 use nearest rank so each summary can open a recorded frame.

- **Frame period** runs between successive frame starts on the same track. For Prism frames,
  the recorded `frame_index` identifies gaps in the sequence. A gap or the last recorded frame
  has no measured period.
- **Prism frame spans** run from the frame start to CPU submission. The frame inspector lists waits
  linked by `frame_index` and the portion of unlinked waits that overlaps submission.
- **GPU extent** runs from the first recorded pass start to the last pass end. **GPU busy
  time** counts the union of pass intervals across the queues. The inspector identifies
  calibrated and estimated GPU clock origins and marks frames without GPU passes as unmeasured.

Captures are stored under `Swag/Prism/Profiles` in the user's application data directory. This is
`%APPDATA%` on Windows and `${XDG_DATA_HOME:-~/.local/share}` on Linux. Each capture has its own
directory. `summary.json` lists the timeline and streaming statistics. The `frames` field counts
completed view requests, while `timed_frames` counts frames with detailed job and pass timings.

A capture takes up to one sixteenth of the memory that is free when it starts, and 64 MiB at least.
Each kind of measure has its own share. When a share is full, new measures replace the oldest ones,
so the capture always holds the moments before it stops. `complete_from_ns` gives the time from which
every measure is present. It equals `start_ns` when nothing was replaced. The `overwritten_*` fields
count the measures replaced. In the timeline, the **Capture** track of **Frames** then shows
**Incomplete: older measures replaced** over that first part, with the number of frame timings and
streaming spans replaced.

## Automate a capture

Pass the target returned by Scope's `get_camera` or `list_commands` to `run_command` with
`name: "prism.view.profile.toggle"` to toggle profiling. Pass `{"stop": true}` to stop without
starting. Use `prism.view.profile` for explicit control or to read status.

| `arguments` | Effect |
| --- | --- |
| `{"start": true}` | Start a capture that lasts until it is stopped. |
| `{"stop": true}` | Stop the capture on this view and write its files. |
| `{"durationMs": 2500}` | Record for 2,500 ms. Any positive duration is accepted. |
| `{}` | Read `phase`, `frames`, `directory`, `report`, `timeline`, and `error`. |

Poll for `recording` before driving a camera move. After `complete`, `timeline` contains the
absolute path to the trace. `scope.model.openProfileTimeline` opens it in Scope.
`scope.model.revealProfileTimeline` selects that file in the file manager. On the trace viewer's
target, `scope.trace.setRange` accepts `startUs:` and `endUs:` measured from the beginning
of the trace. A different Prism host can register the capture commands with `Prism.ViewCommands`.
The host decides when to render, so a stopped, hidden, or idle view can produce zero frames.

## Summarize measured GPU passes

Run this against `frames.json`, `timeline.json` or `timeline.json.gz` from a Prism capture.

```sh
python3 tools/std/prism/profile/profile.py gpu-summary <timeline-path>
```

The report counts frames with and without a pass measurement and reports how many measured
frames have GPU clock calibration. Durations use microseconds. Within one frame, passes with
the same name contribute their sum to one sample. Each pass reports the number of frames
with a sample, the median and the nearest-rank p95. A measured zero contributes to the
percentiles. Passes with no measurement in the capture have no row. The Python capture
report includes the same data in the `gpu` object of `summary.json`.

## Summarize CPU jobs

```sh
python3 tools/std/prism/profile/profile.py cpu-summary <timeline-path>
```

The report groups scoped CPU jobs by their original names and by work or wait. Each group
reports the median, p95 and p99 duration in microseconds across individual job spans.
For jobs with a recorded runnable time, it also reports the delay from becoming runnable to
beginning work. Enable `TaskGraph.setRunnableTiming` on a host graph to capture these samples
for scheduled command-list pieces and for the submission job. The `submit executor dispatch`
and `submit caller dispatch` groups report the queue delay as a zero-duration mark before any
in-place recording. Read `submit` for the CPU time spent flushing and submitting commands.
Groups without readiness samples report a null dispatch distribution. A ready time after the
job starts is counted in `ready_after_start` when it falls outside the trace's rounding tolerance.

Add `--frame-totals` to sum each job group's recorded durations within a frame before
computing its median, p95 and p99. The group receives one sample for each eligible frame in
which the trace contains that job, including jobs measured at zero. Durations add even when
scopes overlap. `root_scopes` also sums work and wait separately for jobs with no visible
parent. A child contributes when the timeline omits its parent. The `frame_totals` section
counts frame indices with duplicate markers or dropped profiler jobs and excludes them
from these sums. Jobs without a matching frame marker still contribute to the individual
job summary.

## Summarize host presentation latency

Use a per-view capture to report median, p95 and p99 in microseconds from the host's request
and from CPU submission to the call to `View.setPresentedFrame`. `request_to_publication`
measures the time until a CPU image or borrowed offer is published. `publication_to_host_notification`
measures the remaining time until the host's notification, including any wait for a borrowed
frame's ticket to complete. `publication_to_take` ends at the successful take, and
`take_to_host_notification` tracks the time the presenter holds the result before its notification.
The report also measures from the first request in a captured replacement chain to its eventual
presentation notification.

```sh
python3 tools/std/prism/profile/profile.py presentation-summary <timeline-path>
```

The report joins each interval's endpoints by `frame_request`. Each latency distribution uses
its own matching pairs. Counts describe missing events at either end
and negative intervals outside trace rounding. Notifications can precede scanout. Captures without
a starting or ending event for an interval return a null distribution for that interval.
`published_requests_without_presentation` counts recorded publications without a matching notification.
`published_requests_without_take` and `taken_requests_without_presentation` locate gaps before or
after a take in the recorded timeline.

`replaced_host_requests` counts distinct pending requests reported as replaced before
rendering. The two `replacement_chains` counts describe whether the last observed replacement
in each chain has a recorded draw. A completed draw can still lack a presentation notification.
These counts reflect the observed trace events. Use `overwritten_replaced_request_events` in
`capture.json` to see whether the replacement event budget was reached.
`startup_failed_host_requests` counts requests retired after a startup failure within the capture.
`replacement_chains_with_startup_failure` counts chains without a draw whose last request was
retired this way. `device_lost_host_requests` counts requests retired after device loss.
`replacement_chains_with_device_loss` counts chains whose last request was retired for that
reason. A render may have recorded timings before the device loss prevented publication.

`replacement_chain_to_host_notification` uses the timestamp of the first observed request in
each chain whose final replacement was presented. `replacement_chain_presentations_without_start`
counts presentations whose chain start time is missing. This includes chains starting before
the capture and captures made before `requested_us` was recorded.

## Replay a delayed screen pass

The replay alternates an immediate screen overlay and one that takes 20 ms to record.
It warms a 64 × 48 borrowed Vulkan view before capturing 30 frame requests. Two extra
requests let the profiler publish delayed GPU results before stopping. Build and run the
tagged test with the Vulkan validation layer available. On Linux, run the
resulting test executable directly to keep its timeline in the selected data directory.

```sh
prism_replay_dir=$(mktemp -d)
python tools/tool.py std test prism -bc release \
  --test-tag integration.renderer.vulkan.earlyprefix \
  --test-file cases/integration/earlyprefix.replay.swg \
  --work-dir "$prism_replay_dir/build" --out-dir "$prism_replay_dir/out"
XDG_DATA_HOME="$prism_replay_dir" "$prism_replay_dir/out/prism.test" \
  swag.test swag.test-tag=integration.renderer.vulkan.earlyprefix
```

Pass the printed timeline path to the report command.

```sh
python3 tools/std/prism/profile/profile.py prefix-replay <timeline-path>
```

The report groups measured frames by overlay delay and excludes the two drain requests.
First list readiness and the first and last GPU timestamps are relative to the end of
`Compile render passes`. GPU comparisons use calibrated frames. The report also shows
which passes the submitting thread recorded between the first list becoming ready and
the overlay finishing, with the time spent recording in that interval. Open the timeline
and group events by `frame_index` to inspect individual frames.

## Check reflection changes in motion

Run the Vulkan image tests alongside the pass timings. A graph test can verify that the
renderer schedules one trace and one history while missing changes to the light they carry.

```sh
python tools/tool.py std test prism -bc release --test-tag integration.renderer.vulkan --test-file cases/integration/tracedreflections.swg --test-file cases/integration/forgereflections.swg --test-file cases/integration/screenspace.swg
python tools/tool.py std test prism -bc release --test-tag integration.renderer.vulkan --test-file cases/integration/finalgather.motion.swg --test-file cases/integration/finalgather.scale.swg --test-file cases/integration/upscaling.swg
```

The rotating floor tests use the High reflection settings. One follows a polished strip
between matte neighbors. The other follows the same floor points under thin emitters
through a turn and a forward move. It checks brightness and mean absolute change
separately for each motion. The forge
checks sky leakage under a roof. The screen-space tests include a rough metal corner
and an open floor. The gather tests check how a wall settles after a turn and a translation
and how each active history survives render scale changes. High uses one shared reflection
history. Disable traced reflections to exercise the separate screen-only history.

For a scene comparison, record the revision, camera, preset, output **and** internal sizes.
Wait for `prism.view.cookStats` to report no queued or active work and check for failures.
Keep cold loading separate. Capture a still interval, a turn about a fixed eye, then a
translation and a stop. Compare the same projected surface points on each frame. Record
the mean brightness alongside the variation so a missing reflection cannot pass for a
stable one. A fixed screen rectangle during a turn measures different parts of the scene.

For Bistro Exterior in Swag Scope, check the names with `prism.view.scene.camera.get`.
Start with Scooter at rest. Select the authored 51-second streaming route with
`prism.view.scene.camera.select camera: 2` and let it run continuously. Watch the shaded
paving as the camera advances at 9.5–12.35 seconds, the pause at 16–17.4 seconds
and the rapid turn at 18–20.8 seconds. Stepping the camera with individual commands
can leave several still frames between poses and hide instability. For each segment
record the frame count and motion in pixels. Check detail on the railings as well as
flicker in the shadows. A smoother image can also mean lost detail.

For the shaded paving by the door at 10.8–12.25 seconds, repeat the route
with at least two starting frame numbers. Match those numbers across builds.
The GGX directions depend on the frame even at identical camera poses.
Measure both the change between consecutive views after compensating for
ground motion and the difference between repeated runs at the same pose.
Check mean brightness and the contrast of persistent joints separately.
Clamping a rare bright hit can hide noise by darkening the whole reflection.
Keep the narrow reflections in the Arcade turn and the moving glossy floor
in the Vulkan checks when changing ray reuse.

For a reproducible material comparison, check streaming at the first pose
and during capture. Discard a run if visible textures are missing or still
using coarse mips. Record the actual panorama set by the viewer, the sun,
the exposure and the internal and output resolutions. A camera match alone
is insufficient. In the Bistro Exterior GLB, the large cobbles by the green
door use a metallic factor of 0.4 and roughness of about 0.302, inherited
from the Phong conversion. Keep both values and the normal map in the
reference renderer.

Isolate the environment on world misses separately from lighting on hits
and screen reuse. Compare the same ground points in each run. For Cycles,
multiply the sum of direct and indirect glossy passes by glossy color,
and do the same for diffuse. Compare the share of linear luminance before
tone mapping. For sharpness, compare signed gradients at the strongest
reference edges. A bright reflection that reverses the contrast of a
joint can increase gradient magnitude while destroying the relief.

For an uneven turn, check the camera before changing a temporal filter. Sample
`get_camera` through the rotation. Match each `displayedRevision` to the yaw read
at that `cameraRevision`, unwrap angles across 180 degrees and compare angular
steps between consecutive painted frames. The current yaw can be several requests
ahead of the image. Report missing observations separately. A `displayedRequest`
increment greater than the `frame` increment means some requests never reached
the screen. On the CPU readback path, two reserved copies and one pending pose
fill the pipeline. Submitting another pose can replace the pending one.

Time a separate run without image readbacks. Compare median and p95 frame intervals and
the GPU span from first start to last finish per frame. Overlapping queues make the sum
of pass times misleading. Record GPU clocks, power limits and other workloads. When
unrelated passes slow together, rerun the previous revision under the same conditions
before attributing the frame time change to a shader.
