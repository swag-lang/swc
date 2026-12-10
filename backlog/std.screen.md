# `std/screen`

The `screen` module owns live desktop acquisition. It delivers reusable frames to callers;
Swag Capture owns area selection, recording pace, cursor policy, encoding, and the capture document.
The first consumer is video recording, but a still picture can use the same source. `std/video`
continues to own media frames and codecs, not desktop access.

### std.screen.001 — Define one live-screen source contract

- Evidence: `Screen.Source` now owns native resources and writes reusable bottom-up BGRA8 for a
  physical desktop area. `SourceMetrics` separates acquisition, change detection, readback, copying
  and composition;
  native Windows and X11 tests exercise opening, capture and recovery. The API reports unchanged
  pixels and can leave the caller's target untouched when `copyUnchanged` is false, avoiding a
  cached-frame copy for a recorder that will emit a held picture. `Source` exposes the monotonic
  capture-completion time and age of its latest fresh frame (zero before the first frame, after a
  successful reopen, or for a frame less than one microsecond old), opens a monitor by enumeration index
  or `Env.Monitor` physical-bounds snapshot,
  and opens the virtual-desktop bounds including gaps.
  It also exposes DXGI presentation time in the monotonic clock (zero on backends without that
  timestamp), supports cursor composition on X11 and Windows, and can reset cumulative metrics
  without reopening. `captureOptions()` returns the selected physical rectangle and cursor policy.
  `openMonitorAt()` selects the containing or nearest physical monitor for a desktop point. Monitor
  values are only snapshots; borrowed GPU frames, persistent monitor IDs, and window targets remain
  unavailable. X11 compares each cursor-composited BGRA8 image against its prior cached frame and
  reports pixel-identical reads as unchanged while preserving a reused target when requested. Its
  readback wait, pixel conversion/copy, and XFixes cursor composition timings are reported separately.
- Next: add a bounded borrowed-frame contract, persistent monitor/window targets, permission and
  source-loss results. Keep pacing and encoding outside the source.
- Done when: callers can distinguish stale pixels, source age, readback delay and loss while
  retaining a frame safely across a consumer handoff on Windows and Linux.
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

### std.screen.003 — Acquire Linux screen frames across X11 and Wayland

- Evidence: X11 acquisition moved behind `Screen.Source` and Swag Capture video uses it.
  Xvfb tests cover native BGRA8 reads, MIT-SHM, broken-socket recovery and seven application
  capture scenarios. A Wayland session cannot read the compositor through the X11 root.
- Next: add ScreenCast portal selection and a PipeWire stream for Wayland monitor/window targets.
  Negotiate the available buffer type,
  starting with shared-memory readback and measuring DMA-BUF where supported. Expose portal
  cancellation and source termination as normal source results.
- Done when: the native consumer records timestamped monitor and window frames on X11 and
  Wayland, survives a resolution change or source closure without a hang, and states the
  measured acquisition and readback cost for each backend.
- Related: std.screen.001, platform.portability.101

### std.screen.004 — Switch Swag Capture to timed screen frames

- Evidence: video uses `Screen.Source` on Windows and Linux/X11; Windows retains GDI for source
  failure and still pictures. The native browser runner verifies 1080p and 2304x1296 recording,
  system sound, editor replay, one-monitor capture and the virtual desktop. The recorder still
  counts requested slots rather than the age of the desktop frame.
- Next: use `Screen.Source` for still pictures, separate source age, readback time, encoder backlog
  and repeated output frames in recording diagnostics, and retain GDI only as a documented
  fallback. Keep audio servicing independent of the screen source.
- Done when: the 1080p and multi-monitor browser recording runners show source and encoder
  losses separately; still pictures, area capture, attached-window recording, cursor policy and
  control exclusion behave as before; and the selected native backend meets its measured
  cadence without growing its queue.
- Related: std.screen.001, std.screen.002, std.screen.003, app.capture.011
