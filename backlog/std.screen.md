# `std/screen`

The `screen` module owns live desktop acquisition. It delivers reusable frames to callers;
Swag Capture owns area selection, recording pace, cursor policy, encoding, and the capture document.
A recorder and a still capture can use the same source. `std/video` owns media frames and codecs.

### std.screen.001 — Define borrowed frames, persistent targets and source-loss results

- Tags: #feature #design #api #video
- Evidence: `Screen.Source` owns resources and writes caller-owned BGRA8 buffers. Target values are
  bounds snapshots, and the API lacks borrowed GPU frames, persistent monitor IDs and window targets.
  OBS persists monitor identity and selects between DXGI and Windows Graphics Capture.
  [OBS display source](https://github.com/obsproject/obs-studio/blob/master/plugins/win-capture/duplicator-monitor-capture.c)
- Next: specify bounded frame borrowing and retention, stable monitor and window targets, and
  permission and loss results. Define how a backend replaces a frame after permission or source
  revocation and how callers detect a deferred readback.
- Done when: Windows and Linux callers can retain a frame safely across a consumer handoff and
  distinguish source loss from stale pixels, frame age and readback delay.
- Related: std.screen.002, std.screen.003, app.capture.011

### std.screen.002 — Reduce Windows capture readback and cover window and display changes

- Tags: #feature #optim #robustness #windows #video
- Evidence: crops smaller than three quarters of an output can still trigger full reads without
  filtering dirty rectangles. A 60-second run with shared DXGI readback saw a 319 ms spike and
  missed 42 slots. One deferred staging texture acquired only 450 fresh frames in 901 slots.
  The existing DXGI path queues its copies while the acquired texture is held and filters move
  and dirty rectangles for larger crops.
- Next: preserve pointer shape and position as metadata, filter small-crop updates, and handle
  rotation, non-default adapters and access loss. Add Windows Graphics Capture for occluded
  window targets. Profile simultaneous-output readback before attempting a two-texture pipeline.
- Done when: a moving 5120 × 1440 desktop sustains 30 fps under representative load, reports
  source and readback losses separately, resumes after display changes, and captures a covered
  window through the window source.
- Related: std.screen.001, platform.portability.097, platform.portability.098

### std.screen.003 — Capture Wayland screen frames through the portal

- Tags: #feature #linux #video
- Evidence: an X11 root read cannot capture a Wayland compositor or provide a compositor-owned
  window stream. The ScreenCast portal supports cursor metadata and permission-scoped restore
  tokens. [ScreenCast portal interface](https://github.com/flatpak/xdg-desktop-portal/blob/main/data/org.freedesktop.portal.ScreenCast.xml)
- Next: use the ScreenCast portal and a PipeWire stream for monitor/window targets, requesting
  supported cursor modes and restoring approved targets where the portal permits it. Negotiate
  shared-memory buffers first and measure DMA-BUF where available. Treat denial, cancellation and
  termination as source results.
- Done when: Wayland publishes timestamped monitor and window frames, resolution changes and
  closure do not hang, and acquisition/readback costs are measured alongside X11.
- Related: std.screen.001, platform.portability.101

### std.screen.004 — Move Windows still capture to Screen.Source and expose recording delays

- Tags: #refactor #dedup #robustness #api #windows #video #image
- Evidence: Windows `getScreenRectImageInto` uses GDI. `Source` already provides capture age,
  native presentation time and cumulative readback metrics. `VideoCaptureSession` counts
  repeats, but its `ScreenFrameSource` does not expose the source age or readback deltas.
- Next: use `Screen.Source` for Windows still pictures with GDI as a documented fallback, and
  forward per-run source metrics to the recorder's diagnostics alongside encoder queue depth.
- Done when: still capture retains area, window, cursor and control-exclusion behavior, and
  recording diagnostics distinguish stale frames, readback delays, repeated frames and encoder backlog.
- Related: std.screen.001, std.screen.002, std.screen.003, app.capture.011

### std.screen.005 — Capture HDR with explicit color and SDR fallback

- Tags: #feature #rendering #api #windows #video #image
- Evidence: `Source.grabInto` writes BGRA8 and exposes no capture color information. OBS
  negotiates float surfaces and tags scRGB for HDR display capture.
  [OBS D3D11 duplicator](https://github.com/obsproject/obs-studio/blob/master/libobs-d3d11/d3d11-duplicator.cpp)
- Next: define native capture format and output color metadata beside the BGRA8 compatibility
  path. Prototype on an HDR Windows monitor and define a policy for composing HDR and SDR outputs.
- Done when: a captured HDR ramp retains values above SDR white in the native format, SDR callers
  receive documented conversion, and moving between HDR and SDR sources produces an observable
  format change or an explicit unsupported result.
- Related: std.screen.001, std.pixel.001, std.pixel.003

### std.screen.006 — Make the Windows capture source strict

- Tags: #refactor #safety #screen #windows
- Evidence: `source.win32.swg` had 65 errors under `sema --os windows`. View marks on its COM pointers, slices and
  `Swag.lanesOf` for the row copy, trusted blocks around the COM calls and clauses left 5: a view field of `me`
  may show the storage that `changedBounds`, `beginGrab` and `finishGrab` end in the arrays of `me`, and `reopen`
  still needs clauses. The two integration files also need contracts for the mutable polling callback
  and for the native views. Marking the Linux and Windows integration files produced 56 and 45 diagnostics
  on their respective targets. They include XCB and DXGI calls, cursor bytes and mapped backing storage.
- Evidence: DXGI row copies take bounded source and destination ranges. Parallel workers
  receive disjoint destination lanes and leave row padding intact. The five heap-backed cases
  pass natively on Linux in Release and Release Safe, and the three portable copy cases check
  on Windows in both configurations. Constructing the mapped source view remains at the Win32
  boundary. Native screen grab tests still need the host integration run.
- Next: state what the polling callback can end and model which native buffers stay valid across a grab.
  Separate those views from the arrays that `changedBounds`, `beginGrab` and `finishGrab` can replace.
- Done when: the three files have `#[Swag.StrictSafety]` and the capture tests pass natively on Linux and Windows.
- Related: design.safety.001
