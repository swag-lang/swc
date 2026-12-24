# Audio Backlog

This backlog covers `std/audio`, measured against the embeddable audio libraries it
competes with: miniaudio, SoLoud, OpenAL Soft, and the commercial tier of FMOD and Wwise.

Compiler issues belong in [compiler.frontend.md](../src/backlog/compiler.frontend.md), [compiler.build.md](../src/backlog/compiler.build.md),
[compiler.codegen.md](../src/backlog/compiler.codegen.md), or [compiler.optimization.md](../src/backlog/compiler.optimization.md). Language changes belong in
[language.design.md](language.design.md). This file keeps the evidence, investigations, and intended outcomes
owned by `bin/std/modules/audio` together. [README.md](README.md) has the whole layout.


## Entries

### std.audio.001 — DTS high-frequency vector bands are silent

- Evidence: the decoder consumes the ten-bit addresses of the bands that a Core codes with vectors, and leaves
  these bands silent, as ETSI TS 102 114 permits for a constrained decoder. The codebook, 1024 vectors of 32 values,
  is in no version of the document from 1.1.1 to 1.6.1, which only refers to it. The sound above about 15 to 20 kHz
  is lost at usual bit rates, and a lossless extension over such a Core is not exact in these bands.
- Decision: whether to take the codebook from FFmpeg under the LGPL with its notice, as for the ADPCM predictors.
- Next: add the table, fill the bands in `Dts.Codec.decodeChannels`, and compare with `$FATE/dts/dcadec-suite`.
- Done when: `xll_71_24_48_768_0.dtshd` decodes to the exact samples of its reference.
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

### std.audio.019 — Schedule playback by sample frame

- Evidence: `Voice.play` starts immediately. `Voice.setLoopRange` repeats a range by its frames, and
  always forward. Changing the range of a running voice restarts it from the frame it plays, which can
  be heard. Miniaudio supports scheduled start and stop times.
  [Miniaudio engine and data source API](https://github.com/mackron/miniaudio/blob/master/miniaudio.h)
- Next: define a shared engine-frame clock, and let a voice take or leave a range without restarting.
- Done when: two voices can start on the same scheduled frame, and a range starts and ends on the
  scheduled frame without an extra or skipped sample; seek, pause and stop are deterministic.
- Related: std.audio.003, std.audio.018

### std.audio.022 — Decode the low-delay and xHE-AAC profiles

- Evidence: `Audio.Aac` decodes AAC-LC, with 1,024 or 960 samples in a frame, and HE-AAC versions 1 and 2. It refuses:
  - AAC-LD and AAC-ELD. They need ISO/IEC 14496-3 subpart 4: the error-resilient syntax, the band tables of 480 and
    512 lines, the low-overlap window, and for ELD its long window and the low-delay band replication filters.
  - xHE-AAC. It needs ISO/IEC 23003-3 (USAC): the arithmetic coder contexts, the linear prediction modes with their
    codebooks, the enhanced band replication and MPEG Surround, and ISO/IEC 23003-4 for the loudness data.
  - HE-AAC with frames of 960 samples, as DAB+ sends it: `sbr.swg` and `ps.swg` count 16 time slots, and it has 15.
  - The Main and LTP profiles, explicit sample rates, and independent coupling channels in HE-AAC.
- Sources: ISO sells the standards. libxaac publishes a decoder of LD, ELD and USAC with its tables under the Apache 2.0
  license, and the `aac` folder of the FATE suite holds reference streams.
  [libxaac](https://github.com/ittiam-systems/libxaac)
- Decision: whether tables can come from libxaac, with its notice.
- Next: read the 15 time slots of HE-AAC, which need no other table, then add the ELD filterbank.
- Done when: the FATE streams of each added profile decode at the correct output rate and channel
  count, within a declared tolerance of the reference.

### std.audio.024 — Finish the lossless DTS-HD sound

- Evidence: XLL decodes with and without a Core, with all of its bits in `SoundFile.decodeFloat32`. It is
  bit-exact where the Core has no vector band (std.audio.001) and no low frequency channel. Two filters are missing from ETSI TS 102 114:
  - Sound above 96 kHz plays the first frequency band at 96 or 88.2 kHz. Clause 8.1 describes the
    filter that joins the bands, but the document does not print its coefficients.
  - The low frequency channel is a difference to what the filter of the encoder makes of the Core, which is
    wider than the ones in clause D.8. The channel is right, and not exact.
- Decision: whether the two filters can come from another source than the document.
- Next: add the filters to `src/codec/dts/lossless.swg` and `src/codec/dts/extended.swg`.
- Done when: a supported XLL stream reconstructs reference PCM exactly at every rate.
- Related: std.audio.001

### std.audio.026 — Compare the markers of Core Audio files and write markers

- Evidence: `SoundMarkers.read` gives the cue points, labels and `smpl` loops of WAVE files, the `MARK` points
  and `INST` loops of AIFF files, and the `mark`, `regn` and `strg` chunks of CAF files (`src/file/markers.swg`).
  The CAF ones follow Apple's specification and synthetic files: no sample and no other reader was at hand.
  Scope shows the markers and plays the loops. The writers do not keep them.
- Next: compare a CAF file that Apple's tools wrote with markers and regions.
- Done when: the markers of the three formats agree with reference readers.
- Related: app.scope.audio.004

### std.audio.027 — Read the remaining codecs of Apple Core Audio Format

- Evidence: `SoundFile` reads PCM, G.711, AAC through 7.1, ALAC, FLAC, IMA ADPCM, Opus, AC-3, E-AC-3 and MPEG
  layers in CAF (`src/file/caf/caf.swg`), and refuses the rest by name. iLBC, USAC and AAC-ELD need a
  decoder. Opus with more than two channels plays when each packet holds one mono stream for each channel, as
  in the FATE file; one that codes the channels of a surround sound together is refused, without a sample.
  FLAC was tested with files that FFmpeg opens, and not with one of Apple's tools.
- Next: check FLAC and 5.1 Opus with files made by Apple's tools.
- Done when: every CAF file of the FATE suite plays, or is refused with a codec the module has not.
- Related: std.audio.026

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
- Related: std.video.048

### std.audio.038 — Decode DTS Express (LBR) sound

- Evidence: a DTS-HD substream with the LBR coder and no Core fails when it opens, with "DTS low bit-rate sound is not
  supported". Clause 9 of ETSI TS 102 114 V1.6.1 describes the coder, but its pseudo-code contradicts itself: the
  second scale-factor grid covers subbands 4 to 9, 10 to 17 and 18 to 31 in clause 9.6.3.3.3, and 4 to 7, 8 to 15 and
  16 to 31 in clause 9.6.3.3.5, the third one has 26 and 28 bands, and the eight-level samples of table 9-32 are never
  read. No reference stream or encoder was at hand to settle these: the FATE suite has none.
- Next: obtain a stream of DTS Express with its decoded sound, then implement clause 9 against it.
- Done when: such a stream decodes within a declared tolerance of its reference.
- Related: std.audio.024

### std.audio.039 — Carry the Float32 precision past the decoders

- Evidence: `SoundFile.decodeFloat32` gives every codec its full precision, and voices play it. Float32 is the one
  output beside PCM16 because FAudio and XAudio2 mix in it, it holds every integer of 24 bits, and it keeps the
  peaks of lossy sound beyond full scale. What still works in 16 bits, or in one thread:
  - `decodeFloat32` decodes one packet after the other. FLAC, MP3, AAC and AC-3 share the work of
    `decodePcm16` between threads (`src/file/soundfile.decode.swg`).
  - Codecs other modules register, IMA and Microsoft ADPCM, and `ISampleSource` give PCM16, which is widened.
  - `Resampler`, `Flac.Writer`, `Aac.Encoder` and the capture queue take PCM16. `Wav.Writer` stores 24 bits.
  - Float32 rounds the lowest bits of integer samples of 25 to 32 bits (FLAC, WavPack, PCM).
- Next: measure a long FLAC file in both outputs, then give the batches of the four codecs a Float32 output.
- Done when: both outputs of these codecs decode in the same time within 20 percent, and a 24-bit recording can be
  resampled and written as FLAC without a loss.
- Related: std.audio.018, std.audio.017
