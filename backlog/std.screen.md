# `std/screen`

The `screen` module owns live desktop acquisition. It delivers reusable frames to callers;
Swag Capture owns area selection, recording pace, cursor policy, encoding, and the capture document.
The first consumer is video recording, but a still picture can use the same source. `std/video`
continues to own media frames and codecs, not desktop access.

### std.screen.001 — Define borrowed frames, persistent targets and source-loss results

- Evidence: `Screen.Source` owns resources and writes caller-owned BGRA8 buffers. Target values are
  bounds snapshots, and the API lacks borrowed GPU frames, persistent monitor IDs and window targets.
- Next: specify bounded frame borrowing and retention, stable monitor and window targets, and
  permission and loss results. Keep pacing and encoding outside the source.
- Done when: Windows and Linux callers can retain a frame safely across a consumer handoff and
  distinguish source loss from stale pixels, frame age and readback delay.
- Related: std.screen.002, std.screen.003, app.capture.011

### std.screen.002 — Reduce Windows capture readback and cover window and display changes

- Evidence: crops smaller than three quarters of an output can still trigger full reads without
  filtering dirty rectangles. A 60-second run with shared DXGI readback saw a 319 ms spike and
  missed 42 slots. One deferred staging texture acquired only 450 fresh frames in 901 slots.
- Next: preserve pointer shape and position as metadata, filter small-crop updates, and handle
  rotation, non-default adapters and access loss. Add Windows Graphics Capture for occluded
  window targets. Profile simultaneous-output readback before attempting a two-texture pipeline.
  Queue desktop-surface operations before releasing each acquired DXGI frame.
- Done when: a moving 5120 × 1440 desktop sustains 30 fps under representative load, reports
  source and readback losses separately, resumes after display changes, and captures a covered
  window through the window source.
- Related: std.screen.001, platform.portability.097, platform.portability.098

### std.screen.003 — Capture Wayland screen frames through the portal

- Evidence: an X11 root read cannot capture a Wayland compositor or provide a compositor-owned
  window stream.
- Next: use the ScreenCast portal and a PipeWire stream for monitor/window targets. Negotiate
  shared-memory buffers first and measure DMA-BUF where available. Treat cancellation and
  termination as source results.
- Done when: Wayland publishes timestamped monitor and window frames, resolution changes and
  closure do not hang, and acquisition/readback costs are measured alongside X11.
- Related: std.screen.001, platform.portability.101

### std.screen.004 — Move still capture to Screen.Source and distinguish recording delays

- Evidence: still pictures use the Windows GDI path, and the recorder counts requested slots
  without reporting the age of the desktop frame.
- Next: use `Screen.Source` for still pictures and keep GDI as a documented fallback. Report source
  age, readback time, encoder backlog and repeated frames separately while servicing audio independently.
- Done when: the 1080p and multi-monitor runners distinguish losses and queues stay bounded at
  the measured cadence. Still capture retains area, window, cursor and control-exclusion behavior.
- Related: std.screen.001, std.screen.002, std.screen.003, app.capture.011
