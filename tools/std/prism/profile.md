# Profile a Prism View

In Swag Scope, start opening a model and press **F9** when the viewer is available to start
profiling. Press **F9** again or click the
cross on the bottom-right HUD line to stop. The line shows the number of frames completed so
far. The lens offers the same action as **Start Profiling** or **Stop Profiling**.

Click **timeline.json** in the confirmation toast to select the file in the file manager.
You can find it again through **Show Last Perfetto Trace** in the lens. Open the file in
[Perfetto](https://ui.perfetto.dev/) using **Open trace file** or drag it into the timeline.
**Open Last Profile Report** opens `summary.json` in a Scope tab for capture counts and paths.

## Read the timeline

- **Frames** marks the interval up to CPU submission. Match `frame_index` to follow the same
  frame's GPU work after submission.
- **Prism CPU** has one track per thread with recorded jobs. Track labels come from the operating
  system, for example **Prism Device** or **Swag Job**. A thread whose name is unavailable keeps its
  thread ID. Parallel jobs appear on their own tracks.
- Streaming plans, read dispatch, file reads and decodes appear on the threads that performed
  them. These operations can span frames. Decode and cache lookup boxes show the asset when the
  loader knows it. Read byte counts appear in the event details.
- **Opening** shows when the host requested the model, when scene import finished, when the
  first frame was presented and when opening streaming stopped needing service. Milestones can
  precede F9, as can the start of a frame that was already in flight.
- Explicit waits appear on the thread that called the wait. View and read-dispatch waits shorter
  than 0.5 ms are omitted. A blank interval has no recorded event on that track.
- **Prism GPU** has one track per queue. Each box is a named GPU pass. For an uncalibrated GPU
  pass, the CPU submission timestamp is used as the origin.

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
absolute path to the Perfetto trace. `scope.model.revealProfileTimeline` selects that file in
the file manager. A different Prism host can register the capture commands with `Prism.ViewCommands`.
The host decides when to render, so a stopped, hidden, or idle view can produce zero frames.
