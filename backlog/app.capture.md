# Swag Capture Backlog

This file records the product outcomes and investigations for Swag Capture, including its
use of shared `std` facilities.

Evidence, investigations, and intended outcomes owned by the application stay together here.
Operating-system work belongs in [platform.portability.md](platform.portability.md); compiler issues belong in [std.compiler.md](std.compiler.md); language changes belong in
[language.design.md](language.design.md).
[README.md](README.md) has the whole layout.


## Entries

Swag Capture records still pictures, short silent animations and screen video with optional
separate audio tracks in the same editor. The next capture kinds are standalone sound and
scrolled pages. A still is a zero-length timeline. A long video stores its media beside the
editable capture, so the editor can keep memory bounded and seek, trim and export by range.

### app.capture.001 — Preserve vector annotations in print output

- Tags: #feature #conformance #rendering #image
- Evidence: the shared print dialog receives a composed image from the Capture editor. At
  print resolution, the source capture is still a raster image, and its annotations are already
  flattened into the same pixels.
- Next: pass annotation drawing through the painter-backed page source once it can preserve
  vectors and text.
- Done when: capture pixels and annotations hold the same placement in preview and output,
  and paths and text stay sharp at higher output resolutions.
- Related: std.gui.030, std.pixel.005

### app.capture.002 — No capture-level effect pipeline

- Tags: #feature #design #ui #image
- Evidence: `Capture` has geometry, a background image and forms, but nowhere to store and
  order capture-level effects; only individual forms carry a shadow. [ShareX](https://github.com/ShareX/ShareX#built-in-image-editor)
  provides image-wide effects alongside area annotations.
- Next: add an ordered effect list to `Capture`, applied by one routine shared by preview,
  flatten and export, with its property panel generated through the reflective editor system.
- Done when: a stored effect renders identically in preview, flatten and export, survives save
  and reload, and is edited through the property panel.
- Related: app.capture.003, app.capture.005, app.capture.007, app.capture.008, std.pixel.012

### app.capture.003 — No capture border effect

- Tags: #feature #ui #rendering #image
- Next: add border width, color, placement and corner interaction as the first app.capture.002
  effect.
- Done when: each placement renders correctly with rounded and square corners in preview and
  export.
- Related: app.capture.002, app.capture.004

### app.capture.004 — No capture drop-shadow effect

- Tags: #feature #ui #rendering #image
- Next: add a drop shadow with offset, blur, spread and color through Pixel's effect graph, as
  an app.capture.002 effect.
- Done when: the shadow parameters are editable and render identically in preview and export.
- Related: std.pixel.012, app.capture.002, app.capture.003

### app.capture.005 — No torn-edge capture effect

- Tags: #feature #rendering #image
- Next: add deterministic torn-edge mask generation with scale-independent parameters as an
  app.capture.002 effect.
- Done when: the same parameters give the same edge at every zoom and export scale.
- Related: app.capture.002, app.capture.006

### app.capture.006 — No faded-edge capture effect

- Tags: #feature #rendering #image
- Next: add a faded-edge mask as an app.capture.002 effect, independent of torn-edge generation.
- Done when: the fade width and edges are configurable and render identically in preview and
  export.
- Related: app.capture.002, app.capture.005

### app.capture.007 — No capture perspective effect

- Tags: #feature #rendering #image
- Next: add a perspective transformation effect with explicit output bounds and resampling.
- Done when: the transformed capture fits its declared bounds and resamples identically in
  preview and export.
- Related: app.capture.002

### app.capture.008 — No capture watermark effect

- Tags: #feature #ui #rendering #image
- Next: add reusable image and text watermarks with placement, opacity and scale as an
  app.capture.002 effect.
- Done when: a watermark persists with the capture and appears identically in export.
- Related: app.capture.002

### app.capture.010 — Save named capture workflows and bind shortcuts

- Tags: #feature #ui
- Evidence: `CaptureOptions` stores current capture choices, and quick styles save annotation
  appearance. [ShareX](https://github.com/ShareX/ShareX#custom-workflows-and-hotkeys) binds a capture method and
  post-capture tasks to a hotkey.
- Next: persist named capture mode, delay, cursor policy and ordered local destinations using
  the existing capture and export commands.
- Done when: a preset survives restart, can be edited and assigned a shortcut, exposes its target
  paths before running, and reports which step stopped when a destination fails.

### app.capture.011 — Prove two-hour capture endurance and interrupted-recording recovery

- Tags: #test #validate #robustness #memory #windows #audio #video
- Evidence: fabricated long media covers two-hour seeking and trimming, the recovery journey
  reopens an interrupted fixture, and `VideoCaptureSession` already stops when storage is low.
  Sustained native 1080p I/O, audio drift, separate-process termination, device loss and partial
  fragment handling still need an end-to-end run. DXGI needs an unlocked desktop, and intermittent
  X11 startup/worker stalls remain unisolated.
- Next: extend the native browser recording probe to two hours of 1080p30 with synchronized
  video/audio markers. Measure drift, RSS, CPU, bytes, space and queue losses, then stop a separate
  process during a fragment and exercise low space, I/O errors and source restoration.
- Done when: the endurance run stays responsive with bounded memory and reported losses, meets
  app.capture.013 drift bounds and stops without a whole-recording encode. The completed prefix
  survives failures and reopens, seeks near the end and plays promptly using std.video.016.
- Related: app.capture.013, app.capture.030, app.capture.037, std.video.015, std.video.016,
  platform.portability.097, std.screen.004

### app.capture.013 — Verify long-session audio alignment and expose source health

- Tags: #feature #test #validate #robustness #ui #windows #audio #video
- Evidence: native sound sources and key encoders run on separate workers while the target is
  hidden. The browser integration verifies a replayed tone, but that does not check two-hour
  drift. The UI can delay error polling, and a device-open or pump failure can contribute silence
  without an indicator.
- Next: expose unavailable or lost sources and a compact signal/health reading independently of
  video and window visibility. Test microphone plus system audio, endpoint changes, and
  unplug/replug on Windows. Use synchronized visual and sound markers in app.capture.011,
  including after seek/export and at the first and last audible samples.
- Done when: every available source stays within one video frame over the two-hour run with
  bounded queues. Source changes and hide/restore preserve the recording and timeline, source
  loss is reported, and std.audio.016 retains the four-hour drift control.
- Related: std.audio.011, std.audio.013, std.audio.015, std.audio.016, app.capture.011,
  app.capture.043, app.capture.046

### app.capture.014 — A passage cannot be cut out of the middle of a recording

- Tags: #feature #ui #video
- Evidence: an animation keeps the part between an in point and an out point (`Capture.setTrim`,
  the brackets of the timeline). Video export likewise consumes one kept span. An interior cut
  still needs a list of kept spans and a joined output clock.
- Next: add cut ranges inside the kept part, drawn and dragged on the timeline, skipped by playback
  and the export, as one undoable edit each; then the same for video.
- Done when: an export leaves out exactly the cut ranges, the timing of what follows is joined, and
  the stored recording is unchanged.
- Related: app.capture.011, app.capture.037

### app.capture.015 — Assembling complete captures has no layout command

- Tags: #feature #ui
- Evidence: `Capture.paste` inserts clipboard images or form groups into the active canvas with
  remapped group identities and undo, but no command places several saved captures, each with
  its background and editable annotations, on a canvas sized for the composition.
- Next: add a complete-capture assembly command with explicit ordering, spacing and canvas
  bounds, built on the existing form model as one undoable operation.
- Done when: chosen captures land in order on a fitted canvas, their annotations stay editable,
  and one undo restores the previous canvas. Named reusable layouts remain app.capture.016.
- Related: app.capture.016

### app.capture.016 — No reusable capture layout templates

- Tags: #feature #ui
- Next: persist named layout descriptions produced by app.capture.015 and apply them to a new
  selection of captures.
- Done when: a saved template survives restart and reproduces its ordering, spacing and bounds.
- Related: app.capture.015

### app.capture.017 — Stamp library

- Tags: #feature #design #ui #image
- Next: design a reusable stamp set following `design-swag-identity` and place stamps as
  `FormImage` instances.
- Done when: stamps can be browsed and placed from the editor and remain editable images.

### app.capture.019 — A combined move-and-resize across monitors may kill Swag Capture

- Tags: #bug #crash #investigate #ui #windows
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

### app.capture.025 — Capture image chunks have no measured alternative to deflate

- Tags: #optim #test #conformance #memory #image #archive
- Evidence: capture persistence reuses unchanged stored background blocks and uses `Core.Scc`
  deflate for new editable image blocks. On one photographed capture, BestSpeed stored 17.0 MB
  as 12.8 MB and slower levels gained 0.3 MB. A representative corpus is needed for an encoding rule.
- Next: compare stored and faster lossless chunk encodings on the same capture corpus, recording
  decode CPU, peak memory and file size. Keep existing files readable through their codec id.
- Done when: a documented selection rule has measured benefits on representative captures,
  and any new encoding round-trips with compatibility tests for existing deflate files.

### app.capture.030 — Assert recording-control exclusion in Windows capture pixels

- Tags: #test #validate #windows #video #image
- Evidence: the native Windows runner checks accepted affinity `0x11` and can overlap the recording
  pill with the selected desktop. It still lacks a pixel assertion for the pill and frame.
- Next: assert both controls are absent in captured frames for single-monitor and virtual-desktop
  runs, including an overlapped area on an unlocked interactive display.
- Done when: the pixel assertions pass and the controls stay usable throughout the run.
- Related: app.capture.011, app.capture.013, platform.portability.097

### app.capture.034 — The cursor is burned into the recorded pixels

- Tags: #feature #ui #rendering #windows #video
- Evidence: `drawCursorInto` in `src/screenshot/screenshot.win32.swg` paints the cursor into the
  grabbed pixels; Desktop Duplication delivers pointer shape and position separately.
- Next: keep the cursor as a track (position, shape, clicks) beside the frames. Burn it in at
  export by default, and offer a Studio choice that keeps a cursor-free master and edits the track
  afterwards: hide, enlarge, smooth, mark clicks, zoom towards clicks.
- Done when: one master exports with the cursor hidden, enlarged, or with clicks marked, in GIF
  and in MP4.
- Related: app.capture.011, platform.portability.097

### app.capture.035 — No scrolling capture

- Tags: #feature #memory #ui #image
- Evidence: the picture mode grabs a selected viewport once. [ShareX](https://github.com/ShareX/ShareX#screenshot-and-screen-recording-features)
  also captures scrolling documents.
- Next: register overlapping frames obtained through platform.portability.070, preserving a
  preview and a bounded accepted prefix when alignment fails.
- Done when: browser and editor documents stitch without seams or repeated rows, sticky headers
  are handled explicitly, memory stays bounded as the stitched document grows, and failures show
  the captured prefix and the rejected overlap.
- Related: app.capture.038, platform.portability.070

### app.capture.036 — No camera overlay

- Tags: #feature #ui #video
- Next: after app.capture.011, add a camera source (platform.portability.100) drawn as a movable,
  resizable overlay over the recording and kept as its own track until export.
- Done when: a recording with a camera overlay exports it where it was placed, and the overlay can
  be moved or hidden after recording.
- Related: app.capture.011, platform.portability.100

### app.capture.037 — Make export conversion explicit and cancellable

- Tags: #feature #optim #robustness #memory #ui #audio #video
- Evidence: worker exports now distinguish copying, retaining compatible compressed passages
  and conversion in the timeline status, with progress and cancellation; copies stream through a
  bounded buffer, and cancellation leaves the destination untouched. Conversion uses the video
  quality option and retains source cadence. Renderer-bound exports still run synchronously, and
  the status does not yet explain the conversion choice before work starts.
  [OBS Studio](https://github.com/obsproject/obs-studio/blob/master/frontend/data/locale/en-US.ini)
  names remuxing as a distinct export operation.
- Next: move renderer-bound conversion into cancellable work with bounded frame handoff; add an
  up-front mode decision and verify realistic 1080p I/O and memory. Resolve external AAC end edits
  in std.video.016.
- Done when: the user can predict whether export copies or converts, stop slow work safely,
  and select a supported conversion setting.
- Related: app.capture.011, app.capture.014, std.video.016, std.video.017, std.audio.015

### app.capture.038 — The kind menu still needs sound-only and scrolling capture

- Tags: #feature #ui #video #image
- Evidence: `KindMedia` contains Picture, Animation and Video and already has distinct
  per-kind options.
- Next: add the app.capture.035 and app.capture.043 modes to the existing menu as their capture
  paths become available, keeping each kind's controls within a 1280-pixel logical screen.
- Done when: keyboard and pointer can switch to each new kind and back without discarding zone
  coordinates, applicable options fit, and source availability remains visible.
- Related: app.capture.035, app.capture.043

### app.capture.043 — Record sound without a picture track

- Tags: #feature #robustness #ui #audio
- Evidence: `VideoRecordingAudio` acquires microphone and system output separately but feeds
  an MP4 video session. `CaptureMedia` has no sound-only document; the workspace already has
  native WAV and FLAC writers for a bounded audio path.
- Next: connect the existing source queues and clock to an audio-only session and reuse timeline
  trimming with a waveform in the editor. Choose an explicit one-source or mixed export policy.
- Done when: microphone, system sound or both can be recorded without starting a screen or
  video encoder. Pause, stop, recovery, seek and export preserve audible counts, and source-loss
  messages distinguish intentional silence from dropped input.
- Related: app.capture.013, app.capture.038, app.capture.046

### app.capture.044 — Export an irreversible redacted derivative

- Tags: #feature #security #ui #video #image
- Evidence: opaque forms, blur and pixelation are editable. An editable SCC with companion media
  can retain original pixels or recorded audio even when the preview obscures them.
  [ShareX](https://github.com/ShareX/ShareX#built-in-image-editor)
  provides redaction within the capture workflow.
- Next: add a local redacted export for selected image regions using opaque replacement and an
  explicit metadata policy. Add visual and sound ranges for timed recordings once source-safe
  export can render every affected interval.
- Done when: the derivative contains neither the hidden source samples nor recoverable layers,
  original thumbnails or selected private metadata. The preview shows the exact exported region,
  endpoints are tested, and the editable original stays separate.
- Related: app.capture.014, app.capture.037

### app.capture.045 — Mark recording moments and carry them through edits

- Tags: #feature #ui #audio #video
- Evidence: `CaptureTimeline` persists duration and in/out only. Timed annotations have ranges
  but there is no lightweight transport bookmark or recording-time marker command.
  [OBS Studio](https://github.com/obsproject/obs-studio/blob/master/frontend/data/locale/en-US.ini)
  has an Add Chapter Marker command for hybrid MP4/MOV recording.
- Next: persist named source-time points and add a recording shortcut to create them. Map them
  through trim and cuts before emitting chapters to compatible files or a local sidecar.
- Done when: markers can be edited, listed and jumped to after reopen, kept markers land on the
  correct output times, and removed or unsupported markers are reported during export.
- Related: app.capture.014, app.scope.video.004, std.video.016

### app.capture.046 — Monitor and route independent audio sources

- Tags: #feature #ui #audio
- Evidence: the recording HUD toggles the microphone and system source; the native recorder
  writes independent tracks. Capture cannot audition an individual source, choose track gain,
  or add an explicit compatibility mix. [OBS Studio](https://github.com/obsproject/obs-studio/blob/master/frontend/data/locale/en-US.ini)
  provides audio monitoring and mixer controls.
- Next: label source tracks in the timeline and add solo/mute audition with a pre-export meter.
  Offer original tracks, selected tracks and a named mix as explicit export products.
- Done when: distinct test tones remain separate in the master, a mixed export has a documented
  level and clipping policy, and track selection and gain choices remain visible and reversible.
- Related: app.capture.013, app.capture.037, app.capture.043

### app.capture.047 — Save the last interval from an explicitly armed replay buffer

- Tags: #feature #memory #ui #audio #video
- Evidence: the recorder starts from the recording command and the editor can keep a selected
  span after stopping. There is no bounded pre-roll source. [OBS Studio](https://github.com/obsproject/obs-studio/blob/master/frontend/data/locale/en-US.ini)
  provides a replay buffer with a separate save command.
- Next: reuse the fragment writer for one explicitly armed local session with time and size
  caps, then commit a selected recent interval when the user asks.
- Done when: the HUD always shows that pre-roll is active, expiration stays within the caps,
  saving a recent interval preserves A/V timing, and disarming discards unused transient data.
- Related: app.capture.011, app.capture.014, std.video.016

### app.capture.048 — Review extracted text in its capture context

- Tags: #feature #ui #i18n #image #font
- Evidence: the editor already has pixel selections, but no text extraction or selectable OCR
  result surface. [ShareX](https://github.com/ShareX/ShareX#screenshot-and-screen-recording-features) can extract text
  during the screenshot workflow.
- Next: after platform.portability.069 provides recognition, add a lens command for a selected
  region and show recognized text beside source boxes and the selected language.
- Done when: readers can copy the recognized text in reading order, return to its source region,
  and cancel an extraction. Missing providers and uncertain or empty results have distinct states.
- Related: platform.portability.069

### app.capture.049 — Test the ranking by similarity without a race against its worker

- Tags: #test #ui
- Evidence: the test at `library.similarity.swg:137` changes the order of a large library, then requires the former order while the worker
  ranks. It failed once in four runs of the module on a loaded machine. With a pause of three seconds before the search `shade-7`, it fails each time
  at line 164: `LibraryView.sortSimilar`, which the search runs, finds the worker done and applies the new order. The application is right, and
  the test needs the worker to be still running. Its last loop already accepts both cases.
- Next: hold the worker at its start until the test has read the former order, through something that the test controls, such as a flag that
  `computeRanks` waits for in a test build. Do not remove the checks of the former order.
- Done when: the test gives the same result with a pause at each step.

### app.capture.051 — Capture and record without releasing windows inside a command

- Tags: #bug #robustness #ui
- Evidence: `waitForCapture` in `screenshot.swg` and the three loops of `recorder.swg` call `Application.runFrame` from a command, outside of any
  modal loop. Each frame releases the windows that closed, although the command, and what called it, can still hold one of them.
- Next: run these loops as a modal loop of `gui` does, with frames that release nothing. The recorder can last for hours:
  see std.gui.078 first.
- Done when: a window that closes during a capture or a recording is still in memory when the command returns, and a test shows it.
- Related: std.gui.078
