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
  (`--render.resolution.targetMs`). The admission window shrinks when a multi-proxy batch overruns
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
  **Cook pipeline SPIR-V** include shader cache work. **Compile GLSL to SPIR-V** measures the compiler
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
Detailed timings use an 8 MiB recording budget. Streaming counters are capped at 12,000 frames
and streaming work at 96,000 spans. The report counts omitted streaming spans.

## Automate a capture

Pass the target returned by Scope's `get_camera` or `list_commands` to `run_command` with
`name: "prism.view.profile.toggle"` to toggle profiling. Pass `["--stop"]` to stop without
starting. Use `prism.view.profile` for explicit control or to read status.

| `arguments` | Effect |
| --- | --- |
| `["--start"]` | Start a manual capture with a 60-second limit. |
| `["--stop"]` | Stop the capture on this view and write its files. |
| `["--duration-ms=2500"]` | Record for 2,500 ms. The range is 1 to 60,000 ms. |
| `[]` | Read `phase`, `frames`, `directory`, `report`, `timeline`, and `error`. |

Poll for `recording` before driving a camera move. After `complete`, `timeline` contains the
absolute path to the trace. `scope.model.openProfileTimeline` opens it in Scope.
`scope.model.revealProfileTimeline` selects that file in the file manager. On the trace viewer's
target, `scope.trace.setRange` accepts `--start-us` and `--end-us` measured from the beginning
of the trace. A different Prism host can register the capture commands with `Prism.ViewCommands`.
The host decides when to render, so a stopped, hidden, or idle view can produce zero frames.
