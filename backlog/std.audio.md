# Audio Backlog

This backlog covers `std/audio`, measured against the embeddable audio libraries it
competes with: miniaudio, SoLoud, OpenAL Soft, and the commercial tier of FMOD and Wwise.

Compiler issues belong in [compiler.frontend.md](compiler.frontend.md), [compiler.build.md](compiler.build.md),
[compiler.codegen.md](compiler.codegen.md), or [compiler.optimization.md](compiler.optimization.md). Language changes belong in
[language.design.md](language.design.md). This file keeps the evidence, investigations, and intended outcomes
owned by `bin/std/modules/audio` together. [README.md](README.md) has the whole layout.


## Entries

### std.audio.010 — Engine creation cost on the startup path

- Evidence: `XAudio2DriverNative.createXAudio2` (`src/driver/xaudio2.swg`) does COM
  initialization, `XAudio2Create`, mastering-voice creation, channel-mask query and
  `X3DAudioInitialize` on the calling thread; it dominates the startup of
  `bin/examples/scripts/flappy.swgs`, `invaders.swgs` and `pacman.swgs`. The X3DAudio
  initialization it pays for is never used (platform.portability.063).
- Next: measure engine creation in one of those scripts, then move device bring-up off the
  calling thread so the first frame can draw while the engine comes up; this is backend-neutral.
- Done when: engine creation no longer delays the first frame of those scripts, with the
  measured cost recorded in the commit.
- Related: platform.portability.063, platform.portability.065

### std.audio.001 — DTS Core advanced coding tools remain unsupported

- Evidence: the decoder accepts scalar-coded 14- and 16-bit Core streams, reconstructs four-tap
  ADPCM prediction across frame boundaries, and consumes VQ-bearing frames while omitting those
  high-frequency bands. It still rejects joint intensity. DTS-HD packets are accepted through
  their backward-compatible Core prefix;
  extension substreams are not decoded. Prediction and VQ omission are validated against
  DTS-HD Core packets from a real-world Matroska stream; the reproducible `dcaenc` fixture
  exercises none of the remaining tools.
- Next: obtain a permissively redistributable stream that exercises the common Core tool set, or
  a reproducible encoder for one, then implement and validate each tool against that corpus.
- Done when: representative Core streams using those tools decode with validated channel order
  and bounded reference error, while unsupported extension substreams remain explicit.

### std.audio.003 — Gain changes have no sample-based ramp

- Evidence: `Voice.setVolumeDb` and `Bus.setVolume` write the gain straight to the backend,
  with no ramp owned by this module. A caller cannot request a timed fade or ducking envelope,
  and an abrupt change on a nonzero sample can produce a discontinuity; this is a risk, not
  evidence that every gain change audibly clicks.
- Next: add a ramp duration to the gain setters and `fadeIn`/`fadeOut` on `Voice` and `Bus`,
  defining the ramp's interaction with batches, pause, seek, and bus routing.
- Done when: gain changes interpolate over a requested frame count, verified sample by sample
  with the no-sound backend.

### std.audio.004 — No output-device enumeration

- Next: enumerate output devices with stable session identifiers and enough capabilities for a
  caller to present a choice.
- Done when: The public API enumerates output devices with stable session identifiers and enough
  capability information to present a choice.
- Related: std.audio.005, std.audio.006

### std.audio.005 — The engine cannot select an output device

- Next: allow `createEngine` or a dedicated switch operation to target one identifier returned
  by std.audio.004, with a defined fallback when that device is unavailable.
- Done when: playback can be started on a chosen device, and an unavailable choice follows the
  documented fallback.
- Related: std.audio.004, std.audio.006

### std.audio.006 — Output-device loss is not reported or recovered

- Next: handle the backend's critical-error signal, report the loss, and rebuild or fail over
  according to an explicit policy.
- Done when: unplugging headphones or USB audio, or changing the default device, is reported
  and playback recovers or stops according to that policy.
- Related: std.audio.004, std.audio.005

### std.audio.008 — No reverb effect

- Next: expose a reverb effect independently of the basic voice filters and of a general
  effects graph.
- Done when: a voice or bus can enable and parameterize reverb through the public API.
- Related: platform.portability.064, std.audio.014

### std.audio.009 — No echo effect

- Next: expose an echo/delay effect independently of reverb and the general effects graph.
- Done when: a voice or bus can enable and parameterize echo through the public API.
- Related: platform.portability.064, std.audio.014

### std.audio.011 — Audio capture input needs device lifecycle validation

- Evidence: a recorder, a voice-chat path, a level meter, and Swag Capture recording with
  sound ([app.capture.011](app.capture.md#appcapture011--no-video-recording)) all need input.
  `Audio.CaptureQueue` now transfers timestamped PCM16 blocks from a producer to a recorder
  with bounded storage, reports gaps, overflow and device loss, and resumes on the same sample
  timeline. Simulated concurrent producer, four-hour outage, WAV and AAC tests pass. Native
  event-driven shared-mode WASAPI capture is implemented through `CaptureMicrophone.openDefault`,
  with 100 ns performance-counter timestamps, PCM16/float32 conversion, resampling and
  simulated loss/recovery tests. Windows semantic validation passes, but no physical microphone
  has been exercised on this host.
- Next: add capture-device enumeration, validate on Windows hardware, and connect automatic
  device close/reopen to the app's recording worker so a recording of several hours outlives an
  unplugged headset.
- Done when: a caller can open a capture device and receive its samples, with timestamps, through
  the public API, and removing then restoring the device yields a reported gap and resumed samples
  instead of a dead stream.
- Related: std.audio.012, std.audio.013, std.audio.016, app.capture.013,
  platform.portability.101

### std.audio.012 — No full-duplex audio session

- Next: allow synchronized input and output in one engine session.
- Done when: one session captures and plays with a shared clock suitable for voice
  communication and live processing.
- Related: std.audio.011

### std.audio.013 — System loopback needs per-process capture and device validation

- Evidence: `CaptureOutputLoopback.openDefault` uses the native WASAPI render-endpoint loopback
  and preserves idle periods as timed silence; Windows semantic and simulated tests pass.
  It has not been exercised on a Windows output device.
- Next: validate system loopback on Windows hardware, then expose the output of one process tree
  (WASAPI process loopback, Windows 10 2004 and later) so a window recording can keep only that
  application's sound.
- Done when: a caller can record the system output mix and one application's output, and
  unsupported backends report each explicitly.
- Related: std.audio.011, app.capture.013, platform.portability.101

### std.audio.014 — Effects graph

- Evidence: buses route and scale gain but do not process; FMOD, Wwise, SoLoud and miniaudio
  all expose a DSP or node graph where an effect can be inserted on a bus.
- Next: sequence this after platform.portability.064: a per-voice filter answers most of the
  need, and an effects graph is a much larger commitment. Do not build the graph to get the
  filter.
- Done when: Effects can be inserted on a bus through a stated DSP or node-graph contract sequenced
  after the per-voice filter boundary.
- Related: platform.portability.064, std.audio.008, std.audio.009

### std.audio.015 — Improve capped AAC allocation and portable recording end edits

- Evidence: FDK leads FileSamples waveform SNR by about 1.90 dB at 126 kb/s. The native reader
  honors the exact audible final frame count; FFmpeg can expose up to 1,023 AAC padding frames
  on fragmented MP4 despite the presentation edit.
- Next: refine capped rate–distortion and mixed-signal pre-attack handling. Check sample-accurate
  final trims in more reference players while preserving fragment-prefix playback and native codecs.
- Done when: a captured non-silent recording stays within one video frame of alignment in the
  module and reference players through start, end, gaps, and long runs.
- Related: app.capture.013, std.video.016, platform.portability.099

### std.audio.016 — Capture resampler drift needs real-device validation

- Evidence: `Audio.Resampler` now converts interleaved floating-point PCM in bounded memory with
  a 96-tap windowed sinc filter, 44.1/48 kHz conversion tests, passband/alias checks, and live
  input-clock drift adjustments. A phase-accumulator stress test simulates four hours at 48 kHz
  with +100 and -100 ppm, checks against an independent rational clock with less than one
  millisecond of error, and keeps history/table capacities fixed. It isolates clock arithmetic;
  it does not run the filter on four hours of PCM. `CaptureResampledFeeder` now observes the
  source frame position and timestamp, applies its measured drift to the resampler, and feeds
  bounded PCM16 blocks to the capture queue. Simulated 96 kHz float source packets traverse
  this path into a 48 kHz AAC track and MP4 with no dropped queue frames.
- Next: validate drift control on a real Windows input/output device and measure sustained audio/video
  alignment and filter behavior on representative long recordings.
- Done when: rate conversions between 44.1 and 48 kHz meet a stated passband and alias bound, and
  a stream slaved to a clock drifting 100 ppm stays within one millisecond over four hours.
- Related: std.audio.011, app.capture.013

### std.audio.017 — Recheck remaining single-core audio decode gaps

- Evidence: DTS 5.1 still trailed FFmpeg by about 15.85% in the packed Huffman comparison.
  Earlier direct PCM destination results cover generated WAV fixtures, so remeasure the
  remaining FileSamples WAV and AAC shapes.
- Next: compare AAC and remaining WAV workloads against FFmpeg/libsndfile at matching PCM16
  output and expand compressed-layout coverage where Swag trails. Repeat the four-core comparison.
- Done when: the eight maintained compressed inputs open and materialize their PCM16 windows
  faster than single-core native FFmpeg with validation and PCM tolerances intact.
- Related: app.scope.viewers.009.

---
