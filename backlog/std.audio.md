# Audio Backlog

This backlog covers `std/audio`, measured against the embeddable audio libraries it
competes with: miniaudio, SoLoud, OpenAL Soft, and the commercial tier of FMOD and Wwise.

Compiler issues belong in [compiler.frontend.md](compiler.frontend.md), [compiler.build.md](compiler.build.md),
[compiler.codegen.md](compiler.codegen.md), or [compiler.optimization.md](compiler.optimization.md). Language changes belong in
[language.design.md](language.design.md). This file keeps the evidence, investigations, and intended outcomes
owned by `bin/std/modules/audio` together. [README.md](README.md) has the whole layout.


## Entries

### std.audio.001 — DTS Core advanced coding tools remain unsupported

- Evidence: the decoder accepts scalar-coded 14- and 16-bit Core streams, reconstructs four-tap
  ADPCM prediction across frame boundaries, and consumes VQ-bearing frames while omitting those
  high-frequency bands, whose vectors are in a table of ETSI TS 102 114. Joint intensity decodes.
  DTS-HD packets are accepted through their backward-compatible Core prefix;
  extension substreams are not decoded. Prediction and VQ omission are validated against
  DTS-HD Core packets from a real-world Matroska stream; the reproducible `dcaenc` fixture
  exercises none of the remaining tools.
- Next: obtain a permissively redistributable stream that exercises the common Core tool set, or
  a reproducible encoder for one, then implement and validate each tool against that corpus.
- Done when: representative Core streams using those tools decode with validated channel order
  and bounded reference error.
- Related: std.audio.024

### std.audio.003 — Gain changes have no sample-based ramp

- Evidence: `Voice.setVolumeDb` and `Bus.setVolume` write the gain straight to the backend,
  with no ramp owned by this module. A caller cannot request a timed fade or ducking envelope,
  and an abrupt gain change on a nonzero sample can introduce a discontinuity. Miniaudio exposes
  frame-count fades. [Miniaudio engine API](https://github.com/mackron/miniaudio/blob/master/miniaudio.h)
- Next: add a ramp duration to the gain setters and `fadeIn`/`fadeOut` on `Voice` and `Bus`,
  defining the ramp's interaction with batches, pause, seek, and bus routing.
- Done when: gain changes interpolate over a requested frame count, verified sample by sample
  with a deterministic mixer.
- Related: std.audio.018

### std.audio.004 — No output-device enumeration

- Evidence: `createEngine` takes a backend kind and exposes no device descriptor; miniaudio's
  context enumerates playback and capture devices with IDs and format capabilities.
  [Miniaudio device API](https://github.com/mackron/miniaudio/blob/master/miniaudio.h)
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

- Evidence: the XAudio2 binding exposes engine callbacks, and the backend does not register one.
  Miniaudio exposes device-stop, reroute and interruption notifications.
  [Miniaudio device API](https://github.com/mackron/miniaudio/blob/master/miniaudio.h)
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

### std.audio.010 — Engine creation cost on the startup path

- Evidence: `XAudio2DriverNative.createXAudio2` (`src/driver/xaudio2.swg`) does COM
  initialization, `XAudio2Create`, and mastering-voice creation on the calling thread.
  The Flappy, Invaders and Pacman scripts exercise that startup path.
- Next: measure engine creation in one of those scripts, then move device bring-up off the
  calling thread so the first frame can draw while the engine comes up; this is backend-neutral.
- Done when: engine creation no longer delays the first frame of those scripts, with the
  measured cost recorded in the commit.
- Related: platform.portability.065

### std.audio.011 — Audio capture input needs device lifecycle validation

- Evidence: the WASAPI microphone source opens the default endpoint. Physical capture-device
  selection and loss/recovery remain unverified.
- Next: add capture-device enumeration and validate capture on Windows hardware. Verify that
  Swag Capture's reopen path survives a headset unplug/replug during a long recording.
- Done when: the public API can select a device and unplug/replug produces a reported gap
  followed by resumed timestamped samples.
- Related: std.audio.012, std.audio.013, std.audio.016, app.capture.013,
  platform.portability.101

### std.audio.012 — No full-duplex audio session

- Next: allow synchronized input and output in one engine session.
- Done when: one session captures and plays with a shared clock suitable for voice
  communication and live processing.
- Related: std.audio.011

### std.audio.013 — System loopback needs per-process capture and device validation

- Evidence: the WASAPI source exposes the endpoint mix. It cannot isolate one recording target's
  process tree.
- Next: validate the default endpoint on Windows hardware, then expose WASAPI process loopback on
  supported systems. Verify that other applications are excluded from a targeted recording.
- Done when: native tests cover the mix and a process-tree recording, and unsupported backends
  report availability separately for the two operations.
- Related: std.audio.011, app.capture.013, platform.portability.101

### std.audio.014 — Effects graph

- Evidence: buses route and scale gain but do not process; FMOD, Wwise, SoLoud and miniaudio
  expose a DSP or node graph where an effect can be inserted on a bus.
  [Miniaudio node graph](https://github.com/mackron/miniaudio/blob/master/miniaudio.h)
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

- Evidence: simulated clock drift is covered, including a four-hour phase-only test. Sustained
  filtering and A/V alignment still need measured validation against device clocks.
- Next: measure real Windows input and output drift on representative long recordings, isolating
  filter throughput and clock correction from capture and encoder queues.
- Done when: real-device runs report passband and alias behavior and confirm whether the end-to-end
  path meets the existing one-millisecond target over four hours at 100 ppm.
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

### std.audio.018 — Render engine mixes into an offline PCM destination

- Evidence: `DriverKind.NoSound` advances voice state without producing samples. Miniaudio can
  run the same engine graph without a device and pull explicitly sized PCM blocks.
  [Miniaudio engine API](https://github.com/mackron/miniaudio/blob/master/miniaudio.h)
- Next: define an offline mix clock and caller-owned PCM destination, then render the existing
  voice, pan and bus routes through it at a fixed sample rate and channel layout.
- Done when: equal schedules render equal samples across block sizes, nested routing matches the
  asserted signal, and headless tests can inspect sample-level gain changes and playback boundaries.
- Related: std.audio.003, std.audio.014

### std.audio.019 — Schedule playback and bounded loops by sample frame

- Evidence: `Voice.play` starts immediately and its loop flag repeats the complete source.
  Miniaudio supports scheduled start and stop times and per-source loop points in PCM frames.
  [Miniaudio engine and data source API](https://github.com/mackron/miniaudio/blob/master/miniaudio.h)
- Next: define a shared engine-frame clock and validated loop endpoints, with progress and seek
  semantics across a loop for contiguous PCM and independently indexed packets.
- Done when: two voices can start on the same scheduled frame and a nonzero loop range repeats
  without an extra or skipped sample across buffer boundaries; seek, pause and stop are deterministic.
- Related: std.audio.003, std.audio.018

### std.audio.022 — Decode the low-delay and xHE-AAC profiles

- Evidence: `Audio.Aac` decodes AAC-LC and HE-AAC, versions 1 and 2, but refuses the error-resilient
  low-delay profiles (LD, ELD) and xHE-AAC (USAC). It also refuses pulse data, 960-sample frames and
  channel configuration 0, which describes its channels in a program element. The `aac` folder of the
  FATE suite holds reference streams for all of them.
  [FFmpeg AAC decoder](https://github.com/FFmpeg/FFmpeg/blob/master/libavcodec/aac/aacdec.c)
- Next: read the program configuration element and pulse data, which files of the profiles already
  supported can carry, then add the ELD filterbank.
- Done when: the FATE streams of each added profile decode at the correct output rate and channel
  count, within a declared tolerance of the reference.

### std.audio.024 — Decode DTS-HD extensions beyond the Core and XCh

- Evidence: `SoundFile` plays the Core of `.dts` and `.dtshd` files, with the XCh center surround channel, and skips
  the extension substreams between the frames (`src/file/dts/dts.swg`). XXCh and X96 in a Core frame, and XBR and
  XLL in a substream, are not decoded: `master_audio_7.1_24bit.dts` gives 5.1 where FFmpeg gives 7.1. A
  stream without a Core, such as `xll_51_24_48_none.dtshd` of the FATE `dcadec-suite`, is refused.
  The tables that XLL, X96 and high-frequency VQ need are in ETSI TS 102 114, which the machines that did
  this work could not reach. FFmpeg and dcadec have them too, but under the LGPL.
- Next: take the prediction and downmix tables from the ETSI text, parse the asset descriptors, and decode the XLL
  channel sets. The Core has to give the 24-bit integers of the reference decoder for a lossless result.
- Done when: a supported XLL stream reconstructs reference PCM with its channel order and bit
  depth intact, and Core-only or unsupported streams report the actual decoded capability.
- Related: std.audio.001

### std.audio.025 — Open audio-only MP4 files through `SoundFile`

- Evidence: the MP4 reader of `std/video` offers ALAC tracks beside AAC, AC-3 and MPEG layers, and Scope plays them
  through it. `SoundFile.load` still refuses `.m4a` and `.m4b`, because the box and sample-table parser is in
  `std/video`, which depends on this module.
- Next: move the parser of ISO BMFF sound tracks here, as the Matroska one, and let `std/video` call it.
- Done when: AAC-LC and ALAC `.m4a` files open through the sound entry point with bounded indexed
  reads, and seek respects the container edits.
- Related: app.scope.audio.008, std.video.059

### std.audio.026 — Show and use the markers and loops of a sound

- Evidence: `SoundMarkers.read` gives the cue points, labels and `smpl` loops of WAVE files, the `MARK` points
  and `INST` loops of AIFF files, and the `mark`, `regn` and `strg` chunks of CAF files (`src/file/markers.swg`).
  The CAF ones follow Apple's specification and synthetic files: no sample and no other reader was at hand.
  Nothing uses the markers: Scope does not show them, a voice cannot loop over a range, and the writers do not
  keep them.
- Next: compare a CAF file that Apple's tools wrote with markers and regions.
- Decision: whether Scope shows the markers and plays the loops (app.scope.audio.004, app.scope.audio.008).
- Done when: the markers of the three formats agree with reference readers, and the applications show them.
- Related: std.audio.019, app.scope.audio.004, app.scope.audio.008

### std.audio.027 — Read the remaining codecs of Apple Core Audio Format

- Evidence: `SoundFile` reads PCM, G.711, AAC through 7.1, ALAC, FLAC, IMA ADPCM, Opus, AC-3, E-AC-3 and MPEG
  layers in CAF (`src/file/caf/caf.swg`), and refuses the rest by name. iLBC, USAC and AAC-ELD need a
  decoder. Opus with more than two channels plays when each packet holds one mono stream for each channel, as
  in the FATE file; one that codes the channels of a surround sound together is refused, without a sample.
  FLAC was tested with files that FFmpeg opens, and not with one of Apple's tools.
- Next: check FLAC and 5.1 Opus with files made by Apple's tools.
- Done when: every CAF file of the FATE suite plays, or is refused with a codec the module has not.
- Related: std.audio.025, std.audio.026

### std.audio.028 — Open GarageBand AIFF takes with unpadded odd-length sound chunks

- Evidence: Scope rejects Takahiro Horikawa's published `Big Brute Blues#26.aif` with “AIFF
  chunk exceeds the form”. The odd-length `SSND` payload contains all 398,493 mono PCM24 frames.
  The 48-byte `MARK` payload follows immediately after `SSND` without the expected pad byte.
  Audacity reads the complete 9.036-second take, and FFmpeg matches every original PCM byte.
  [Published take](https://raw.githubusercontent.com/thorikawa/futatsuno_sekai-music/34db78cc43e494329c4d21c99e6ba89df3f32e87/2worlds.band/Media/Audio%20Files/Big%20Brute%20Blues%2326.aif)
  · [GarageBand project and license](https://github.com/thorikawa/futatsuno_sekai-music/blob/34db78cc43e494329c4d21c99e6ba89df3f32e87/README.md)
- Next: allow the demonstrated missing-pad case after a complete odd `SSND` when the ordinary
  aligned interpretation fails and the unpadded candidate has valid bounded chunk extents.
  Preserve predictable diagnostics for ambiguous or truncated files.
- Done when: the published take opens and seeks like the reference and all samples match; valid
  files with padding still open and invalid offsets or incomplete audio are rejected.
- Related: std.audio.026

### std.audio.029 — Restore the MP3 bit reservoir after a playback seek

- Evidence: a voice seeks by decoding one packet before its target. In `mp3-stereo-44100.mp3` the
  first packet played after a seek to frame 5,000 differs from uninterrupted decoding by up to 12,244,
  because its main data starts in earlier packets. `SoundFile.decodePcm16` gives the exact samples.
- Next: read back from the target until the main data every played packet borrows is held, and feed
  those packets to the decoder without playing them.
- Done when: playback after random seeks in MP3 files with a full reservoir matches uninterrupted
  decoding sample for sample.

### std.audio.030 — Decode the last E-AC-3 tools: enhanced coupling, pre-noise, more than eight channels

- Evidence: enhanced coupling is refused by `SoundFile.load` with its name. FFmpeg does not decode it either,
  and no public sample is known. Transient pre-noise data is skipped, as FFmpeg does, which leaves the
  pre-echo it would hide. Dependent substreams play through eight channels. One that would add more, or
  whose channel map names a position that WAVE lacks (wide, direct or top surround), is left out
  (`src/codec/eac3/layered.swg`), and the sound of the others plays.
- Next: take each tool only with a stream that uses it.
- Done when: a public stream of each tool matches a reference decoder within tolerance.

### std.audio.034 — Audio formats the module leaves out

- Evidence: `SoundFile` refuses by their extension the other formats of the FATE suite: TTA, TAK, Shorten,
  MPEG-4 ALS, MLP and TrueHD, Musepack, Windows Media Audio, QOA and Wave64 (`.w64`). It refuses by their
  names DSD sound in WavPack files, and Monkey's Audio files older than version 3.99, with more than two
  channels, or with 32-bit or floating-point samples. A hybrid WavPack file plays its lossy sound: the
  correction file `.wvc` beside it is not read.
- Decision: the module reads WavPack, Monkey's Audio and Matroska audio (`.mka`), and leaves the other formats
  of the suite out.
- Next: read correction files or older Monkey's Audio versions only when files that need them turn up.
- Done when: the decision changes.
- Related: std.audio.025, std.video.048

### std.audio.036 — Restore the stripped headers of Matroska sound packets

- Evidence: a Matroska track can take the first bytes that all its packets share out of them (content
  compression 3), as mkvmerge once did by default for AC-3, DTS and MPEG audio. `Matroska.Track` reads these
  bytes into `headerStrip`, and pictures get them back, but a sound track is opened as if its packets were
  whole: an AC-3 track with `0B 77` stripped fails with "AC-3 packet has no sync word", in `SoundFile` and in
  `Video.Reader`. FFmpeg plays it.
- Next: let a packet stream state bytes to put before every payload, and pass them from `Track.openSound`.
- Done when: an AC-3 track with stripped headers plays the samples of the same track without.
