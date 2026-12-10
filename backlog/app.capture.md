# Swag Capture Backlog

This file records the product outcomes and investigations for Swag Capture, including its
use of shared `bin/std` facilities.

Evidence, investigations, and intended outcomes owned by the application stay together here.
Operating-system work belongs in [platform.portability.md](platform.portability.md); compiler issues belong in [compiler.frontend.md](compiler.frontend.md), [compiler.build.md](compiler.build.md),
[compiler.codegen.md](compiler.codegen.md), or [compiler.optimization.md](compiler.optimization.md); language changes belong in
[language.design.md](language.design.md).
[README.md](README.md) has the whole layout.


## Entries

Swag Capture is the universal capture, as Swag Scope is the universal viewer: one gesture aims at
a screen, a window, an area or an area anchored to a window, one key chooses what is kept (picture,
animation, video, sound, scrolling page), and the same editor annotates the result. A capture is a
timeline; a picture is a timeline of zero length. The animated GIF is the first timed medium:
it carries the whole interaction and document change with short, bounded recordings, before video
(app.capture.011) and sound (app.capture.013) add their encoders. The proof of concept records, plays, saves and copies animations; native
Windows verification of the recording-control exclusion remains in app.capture.030.

Recordings of several hours are a requirement from the first timed medium on, even though the GIF
itself stays short: the recorded media is an append-only file written while recording and only
referenced by the capture document, so a save never rewrites it; no memory grows with the
duration; and the timeline, trimming and export work from indexes and streams, never from a
whole recording loaded at once.

### app.capture.015 — Assembling complete captures has no layout command

- Evidence: `Capture.paste` inserts clipboard images or form groups into the active canvas with
  remapped group identities and undo, but no command places several saved captures, each with
  its background and editable annotations, on a canvas sized for the composition.
- Next: add a complete-capture assembly command with explicit ordering, spacing and canvas
  bounds, built on the existing form model as one undoable operation.
- Done when: chosen captures land in order on a fitted canvas, their annotations stay editable,
  and one undo restores the previous canvas. Named reusable layouts remain app.capture.016.
- Related: app.capture.016

### app.capture.019 — A combined move-and-resize across monitors may kill Swag Capture

- Evidence: from a maximized window on a two-monitor desktop with different scales,
  `SetWindowPos(hwnd, HWND_TOPMOST, 40, 40, 2400, 1500, 0)` killed the packaged process in
  three of four attempts; move-only (`SWP_NOSIZE`) and hand-dragging never did. `Surface` now
  separates application placement from interactive `WM_DPICHANGED` and skips minimized
  `WM_SIZE`, but `surface.resize.swg` does not cover the maximized mixed-DPI transition and
  the crash has not been reproduced on the current implementation.
- Next: from the maximized two-monitor state, reproduce with the `gui2` example, then bisect
  move-only across the DPI boundary, resize-only on one screen, and both. Move the entry to
  [std.gui.md](std.gui.md) if the defect lands in `Surface`.
- Done when: the combined call survives repeated runs from the maximized mixed-DPI state with a
  regression test at the owning boundary, or the current `Surface` is shown not to reproduce it.

### app.capture.021 — Move remaining capture export work off the interface thread

- Evidence: edited image composition, edited timed-media encoding, linked-image writes, and
  the closing in-place editor's save still include interface-thread work.
- Next: move encoding and eligible composition into owned jobs where renderer ownership permits.
  Preserve save order and failure reports, including when the editor closes immediately.
- Done when: these paths leave the interface responsive and cancel, failure and window-close
  release each result without disturbing save ordering.
- Related: app.capture.025, language.parallelism.001

### app.capture.025 — Capture image chunks have no measured alternative to deflate

- Evidence: capture persistence uses `Core.Scc` deflate chunks. On a large photographed capture,
  BestSpeed stored 17.0 MB as 12.8 MB and slower levels gained only 0.3 MB more. This motivates a
  codec decision, not a format migration without a representative corpus.
- Next: compare stored and faster lossless chunk encodings on the same capture corpus, recording
  decode CPU, peak memory and file size. Keep existing files readable through their codec id.
- Done when: a documented selection rule has measured benefits on representative captures,
  and any new encoding round-trips with compatibility tests for existing deflate files.
- Related: app.capture.021

### app.capture.002 — No capture-level effect pipeline

- Evidence: `Capture` has geometry, a background image and forms, but nowhere to store and
  order capture-level effects; only individual forms carry a shadow.
- Next: add an ordered effect list to `Capture`, applied by one routine shared by preview,
  flatten and export, with its property panel generated through the reflective editor system.
- Done when: a stored effect renders identically in preview, flatten and export, survives save
  and reload, and is edited through the property panel.
- Related: app.capture.003, app.capture.005, app.capture.007, app.capture.008, std.pixel.012

### app.capture.001 — Preserve vector annotations in print output

- Evidence: the shared print dialog receives a composed image from the Capture editor. At
  print resolution, the source capture is still a raster image, and its annotations are already
  flattened into the same pixels.
- Next: pass annotation drawing through the painter-backed page source once it can preserve
  vectors and text.
- Done when: capture pixels and annotations hold the same placement in preview and output,
  and paths and text stay sharp at higher output resolutions.
- Related: std.gui.030, std.pixel.005

### app.capture.004 — No capture drop-shadow effect

- Next: add a drop shadow with offset, blur, spread and color through Pixel's effect graph, as
  an app.capture.002 effect.
- Done when: the shadow parameters are editable and render identically in preview and export.
- Related: std.pixel.012, app.capture.002, app.capture.003

### app.capture.003 — No capture border effect

- Next: add border width, color, placement and corner interaction as the first app.capture.002
  effect.
- Done when: each placement renders correctly with rounded and square corners in preview and
  export.
- Related: app.capture.002, app.capture.004

### app.capture.005 — No torn-edge capture effect

- Next: add deterministic torn-edge mask generation with scale-independent parameters as an
  app.capture.002 effect.
- Done when: the same parameters give the same edge at every zoom and export scale.
- Related: app.capture.002, app.capture.006

### app.capture.006 — No faded-edge capture effect

- Next: add a faded-edge mask as an app.capture.002 effect, independent of torn-edge generation.
- Done when: the fade width and edges are configurable and render identically in preview and
  export.
- Related: app.capture.002, app.capture.005

### app.capture.007 — No capture perspective effect

- Next: add a perspective transformation effect with explicit output bounds and resampling.
- Done when: the transformed capture fits its declared bounds and resamples identically in
  preview and export.
- Related: app.capture.002

### app.capture.008 — No capture watermark effect

- Next: add reusable image and text watermarks with placement, opacity and scale as an
  app.capture.002 effect.
- Done when: a watermark persists with the capture and appears identically in export.
- Related: app.capture.002

### app.capture.010 — No named capture presets

- Next: persist named combinations of capture mode, delay, cursor policy and destination in the
  options.
- Done when: a preset can be created, run, renamed and deleted, survives restart, and can be
  assigned a keyboard shortcut through the shared editor.

### app.capture.030 — Assert recording-control exclusion in Windows capture pixels

- Evidence: the native Windows runner checks accepted affinity `0x11` and can overlap the recording
  pill with the selected desktop. It still lacks a pixel assertion for the pill and frame.
- Next: assert both controls are absent in captured frames for single-monitor and virtual-desktop
  runs, including an overlapped area on an unlocked interactive display.
- Done when: the pixel assertions pass and the controls stay usable throughout the run.
- Related: app.capture.011, app.capture.013, platform.portability.097

### app.capture.038 — The kind menu still needs sound-only and scrolling capture

- Evidence: the in-place editor (`src/screenshot/inplaceeditwnd.swg`) now starts with one
  fixed-width kind menu, ordered by `KindMedia` in `src/screenshot/capturekind.swg`. Picture
  keeps its tools and Copy, GIF shows recording options with sound out of reach, and Video shows
  separate microphone and system-sound switches. Tab cycles the same three kinds. The menu
  leaves room for additional kinds without widening the bar. Sound alone and scrolling capture
  are not yet available.
- Next: add sound-only and scrolling capture to the kind menu when each can be taken, with its
  own options in the bar; keep the picture bar within a 1280-pixel logical screen.
- Done when: every kind Swag Capture can take is chosen from the bar of the zone, and the bar
  shows both sources of sound for a kind that records them.
- Related: app.capture.011, app.capture.013, app.capture.035

### app.capture.014 — A passage cannot be cut out of the middle of a recording

- Evidence: an animation keeps the part between an in point and an out point (`Capture.setTrim`,
  the brackets of the timeline), but a passage inside it cannot be removed.
- Next: add cut ranges inside the kept part, drawn and dragged on the timeline, skipped by playback
  and the export, as one undoable edit each; then the same for video.
- Done when: an export leaves out exactly the cut ranges, the timing of what follows is joined, and
  the stored recording is unchanged.
- Related: app.capture.011, app.capture.037

### app.capture.011 — Prove two-hour capture endurance and interrupted-recording recovery

- Evidence: sustained 1080p I/O and drift still need a native endurance run. `Video.Reader`
  still scans fragment headers on open. DXGI
  tests require an unlocked interactive desktop; intermittent X11 stalls around startup, H.264
  preparation and decode workers remain unisolated.
- Next: verify separate-process termination and reopen, including a partial fragment, disk errors,
  low space and source loss. Preserve the completed prefix, show low-space stops, and handle
  source/window restoration without stopping sound servicing. Decide recording destination
  separately from the library.
- Next: add a two-hour native moving 1080p30 browser recording with synchronized video and audio
  markers. Measure drift, RSS, CPU, byte rate, free space, actual/repeated pictures and queue
  losses at the start, middle and end. Select a bounded recording-quality policy and reduce
  multi-monitor readback through std.screen.002 before promising larger areas.
- Done when: the endurance run stays responsive with bounded memory and reported losses, meets
  app.capture.013 drift bounds and stops without a whole-recording encode. The completed prefix
  survives failures and reopens, seeks near the end and plays promptly using std.video.016.
- Related: app.capture.013, app.capture.030, app.capture.037, std.video.015, std.video.016,
  platform.portability.097, std.screen.004

### app.capture.013 — Verify long-session audio alignment and expose source health

- Evidence: the capture and drain workers can continue with video paused while the target is
  hidden. The UI can delay error polling, and device-open or pump failures can contribute silence
  without an indicator. Drift and device recovery need synchronized markers and device changes.
- Next: expose unavailable or lost sources and a compact signal/health reading independently of
  video and window visibility. Test microphone plus system audio, endpoint changes, and
  unplug/replug on Windows. Use synchronized visual and sound markers in app.capture.011,
  including after seek/export and at the first and last audible samples.
- Done when: every available source stays within one video frame over the two-hour run with
  bounded queues. Source changes and hide/restore preserve the recording and timeline, source
  loss is reported, and std.audio.016 retains the four-hour drift control.
- Related: std.audio.011, std.audio.013, std.audio.015, std.audio.016, app.capture.011,
  app.capture.038

### app.capture.034 — The cursor is burned into the recorded pixels

- Evidence: `drawCursorInto` in `src/screenshot/screenshot.win32.swg` paints the cursor into the
  grabbed pixels; Desktop Duplication delivers pointer shape and position separately.
- Next: keep the cursor as a track (position, shape, clicks) beside the frames. Burn it in at
  export by default, and offer a Studio choice that keeps a cursor-free master and edits the track
  afterwards: hide, enlarge, smooth, mark clicks, zoom towards clicks.
- Done when: one master exports with the cursor hidden, enlarged, or with clicks marked, in GIF
  and in MP4.
- Related: app.capture.011, platform.portability.097

### app.capture.035 — No scrolling capture

- Next: take successive frames of a window or area while it scrolls, by the reader's wheel or by
  synthetic input, register their overlap, and stitch one tall picture capture.
- Done when: long documents scrolled in a browser and in an editor stitch without seams or
  repeated rows, and an overlap that cannot be registered stops with a clear message.
- Related: app.capture.030

### app.capture.036 — No camera overlay

- Next: after app.capture.011, add a camera source (platform.portability.100) drawn as a movable,
  resizable overlay over the recording and kept as its own track until export.
- Done when: a recording with a camera overlay exports it where it was placed, and the overlay can
  be moved or hidden after recording.
- Related: app.capture.011, platform.portability.100

### app.capture.037 — Make export conversion explicit and cancellable

- Evidence: geometry changes, incompatible imported AVC and non-frame-aligned cuts can force
  a synchronous H.264/AAC conversion. The editor offers no progress, cancellation or explicit
  encoder/quality/cadence choice. Reference players can expose final AAC padding.
- Next: distinguish source-preserving export from conversion and add cancellable progress.
  Keep the original and existing destination intact on cancellation. Retain source cadence by
  default, test realistic 1080p I/O and memory, and resolve external AAC end edits in std.video.016.
- Done when: the user can predict whether export copies or converts, stop slow work safely,
  and select a supported conversion setting.
- Related: app.capture.011, app.capture.014, std.video.016, std.video.017, std.audio.015

### app.capture.016 — No reusable capture layout templates

- Next: persist named layout descriptions produced by app.capture.015 and apply them to a new
  selection of captures.
- Done when: a saved template survives restart and reproduces its ordering, spacing and bounds.
- Related: app.capture.015

### app.capture.017 — Stamp library

- Next: design a reusable stamp set following `design-swag-identity` and place stamps as
  `FormImage` instances.
- Done when: stamps can be browsed and placed from the editor and remain editable images.
