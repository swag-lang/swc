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
  high-frequency bands. It still rejects joint intensity. DTS-HD packets are accepted through
  their backward-compatible Core prefix;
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
  initialization, `XAudio2Create`, mastering-voice creation, channel-mask query and
  `X3DAudioInitialize` on the calling thread. The Flappy, Invaders and Pacman scripts exercise
  that startup path. The X3DAudio
  handle it initializes is unused (platform.portability.063).
- Next: measure engine creation in one of those scripts, then move device bring-up off the
  calling thread so the first frame can draw while the engine comes up; this is backend-neutral.
- Done when: engine creation no longer delays the first frame of those scripts, with the
  measured cost recorded in the commit.
- Related: platform.portability.063, platform.portability.065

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

### std.audio.020 — Read and write RF64 for long PCM recordings

- Evidence: the WAVE reader and writer declare RF64 unsupported, and the writer is limited to
  RIFF-size recordings. libsndfile supports RF64 as a distinct 64-bit WAVE format.
  [libsndfile format list](https://github.com/libsndfile/libsndfile/blob/master/docs/formats.md)
- Next: parse `ds64` sizes in the bounded PCM reader and prototype a writer that reserves the
  header space necessary to publish a valid RF64 prefix before crossing the RIFF size limit.
- Done when: an independently generated recording beyond 4 GiB opens and seeks without loading
  the media into memory; a native long recording reopens after a flush or interruption and its
  frame count and end samples agree with a reference reader.

### std.audio.021 — Extend AIFF and AIFF-C PCM sample widths

- Evidence: `SoundFile` opens 16- and 24-bit AIFF and uncompressed AIFF-C `NONE` and `sowt`.
  It also reads 16-bit big-endian AIFF-C `twos`, used in Keijiro's published audio for
  [Train](https://raw.githubusercontent.com/keijiro/music/98352836bf0fae121f05d013205793fe6427bd3e/Gigs/Train/Train.aiff)
  and [Geomelix](https://raw.githubusercontent.com/keijiro/music/98352836bf0fae121f05d013205793fe6427bd3e/Songs/Geomelix/Effects%20Project/Time%20Up.aiff).
  The door-opening sound from Rebecca Ann Heineman's published 3DO port of DOOM is a signed
  8-bit AIFF. Scope reports an unsupported PCM sample width and offers the binary viewer as a
  fallback. Audacity opens the mono waveform. FFmpeg and libsndfile agree on all 13,816 frames at
  11,025 Hz, including negative values.
  [Published AIFF](https://raw.githubusercontent.com/Olde-Skuul/doom3do/8a5cdae476e09f2bedd2cc4dcd105dae4b35d4af/sounds/doropn.aiff)
  The published [SuperCollider recording](https://raw.githubusercontent.com/supercollider/supercollider/51f74f0ee0f5f52a3646fa3631d19b709de3252c/sounds/a11wlk01-44_1.aiff)
  already opens as 16-bit, 44.1 kHz mono. [libsndfile's format list](https://github.com/libsndfile/libsndfile/blob/master/docs/formats.md)
  also includes signed PCM32 and floating-point variants unavailable in the AIFF reader.
- Next: add signed 8-bit AIFF on the fixed-width conversion and playback paths, preserving the
  unsigned PCM8 behavior of WAV. Then cover big-endian 32-bit integer and AIFF-C Float32 and
  Float64 samples. Keep marker and loop metadata in std.audio.026.
- Done when: each added encoding reports its source bit width, matches reference PCM16 after
  conversion, and supports direct seek in preloaded and streamed operation.
- Related: app.scope.audio.008, std.audio.026

### std.audio.022 — Decode HE-AAC spectral band replication and parametric stereo

- Evidence: `Audio.Aac` and the indexed packet source handle AAC-LC. FFmpeg resolves explicit
  and implicit spectral band replication and parametric stereo to the actual output rate and layout.
  [FFmpeg AAC decoder](https://github.com/FFmpeg/FFmpeg/blob/master/libavcodec/aac/aacdec.c)
  The `aac` folder of the FATE suite holds reference streams for both, and for the low-delay (ELD)
  and xHE-AAC (USAC) profiles, which are not decoded either.
- Next: preserve the MPEG-4 audio configuration through packet opening and add an HE-AAC v1
  reference fixture before implementing extension reconstruction and HE-AAC v2 stereo.
- Done when: ADTS and MP4 fixtures decode at the correct output rate and channel count, native
  playback and seek preserve priming and duration, and sample error stays within a declared tolerance.

### std.audio.023 — Assemble dependent E-AC-3 substreams

- Evidence: `parseEac3Bsi` accepts only independent substreams, and the decoder supports up to 5.1. FFmpeg joins the
  dependent substreams to the matching independent program and assigns their channels.
  [FFmpeg E-AC-3 decoder](https://github.com/FFmpeg/FFmpeg/blob/master/libavcodec/eac3dec.c)
- Next: group substreams into presentation units at the packet boundary, retaining program ID
  and channel-map information. Implement dependent channels for one redistributable 7.1 fixture.
- Done when: standalone and container playback produce the same declared channels and PCM as
  the reference within tolerance, and corrupt or missing dependent data has explicit behavior.

### std.audio.024 — Decode DTS-HD lossless extensions beyond the Core fallback

- Evidence: DTS-HD packets expose their backward-compatible Core but omit the XLL substream.
  FFmpeg reconstructs XLL channel sets and sample precision.
  [FFmpeg DTS-HD XLL decoder](https://github.com/FFmpeg/FFmpeg/blob/master/libavcodec/dca_xll.c)
  The XCh extension is dropped too: FATE's `dts_es.dts` gives six channels where FFmpeg gives seven.
  `SoundFile` does not claim `.dtshd`, the extension of every file of the FATE `dcadec-suite`, and
  refuses `.dts` packets without a Core, such as `master_audio_7.1_24bit.dts`.
- Next: identify whether an access unit carries a supported XLL asset and expose Core fallback
  separately from lossless capability. Add one independent XLL fixture and compare native output.
- Done when: a supported XLL stream reconstructs reference PCM with its channel order and bit
  depth intact, and Core-only or unsupported streams report the actual decoded capability.
- Related: std.audio.001

### std.audio.025 — Read ALAC in indexed audio-only MP4

- Evidence: the audio module decodes ALAC packets, but `SoundFile` cannot load `.m4a` files directly and
  the MP4 reader does not offer their tracks (std.video.059). The committed packets come from FFmpeg's
  encoder and match its decoder exactly at 16 and 24 bits. Files written by Apple encoders
  (`01snd09.mov`, `alac.mov` of the FATE suite) and the second-order predictor mode are untested.
- Next: agree on a shared audio-only ISO BMFF opening path for the existing AAC-LC and ALAC decoders.
- Done when: AAC-LC and ALAC `.m4a` files open through the sound entry point with bounded indexed
  reads, Apple-encoded ALAC is sample-exact, and seek respects the container edits.
- Related: app.scope.audio.008, std.video.059

### std.audio.026 — Expose cue markers and authored loop ranges

- Evidence: `SoundTags.read` exposes selected tags, artwork and Broadcast Wave fields, and WAVE
  `SoundFile` exposes the sample range. Neither publishes WAVE `cue ` points or `smpl` loops.
  StudioRack's harmonica sample carries a forward loop after its audio payload. It stores frames
  12,707 through 47,221 inclusive. libsndfile reports the half-open range [12,707, 47,222) and
  a repeat count of zero for continuous looping.
  [Published StudioRack WAV](https://raw.githubusercontent.com/studiorack/basic-harmonica/bf42d5bab7470cc201e3c4b6dee7925b19db6bff/samples/harmonica_1.wav)
  · [libsndfile API](https://github.com/libsndfile/libsndfile/blob/1.2.2/include/sndfile.h)
  In Takahiro Horikawa's published GarageBand take `Big Brute Blues#13.aif`, libsndfile reads
  two named `MARK` records at source frame zero. Their IDs and labels are distinct
  (`Tempo: 166.0` and `Timestamp: 9310578`). Scope opens the recording without exposing either.
  [Published AIFF](https://raw.githubusercontent.com/thorikawa/futatsuno_sekai-music/34db78cc43e494329c4d21c99e6ba89df3f32e87/2worlds.band/Media/Audio%20Files/Big%20Brute%20Blues%2313.aif)
- Next: expose bounded WAVE sample-frame loops with source mode and repeat count. Convert
  the stored inclusive endpoint once at the public boundary. Extend the contract to WAVE cues
  and labels and to AIFF markers, preserving the source ID and label when positions coincide.
- Done when: the published harmonica loop ends exactly at the sound's frame count, independent
  cues and loop modes agree with reference readers, co-located markers remain addressable by
  their IDs, invalid metadata is handled explicitly, and inspection skips the audio payload.
- Related: std.audio.019, std.audio.021, app.scope.audio.004, app.scope.audio.008

### std.audio.027 — Read fixed-width PCM in Apple Core Audio Format

- Evidence: `SoundFile` dispatch has no CAF reader. Scope opens the original CAF used for Signal
  iOS's end-of-call tone as unrecognized binary. Audacity opens it as mono audio. FFmpeg and
  libsndfile agree on all 52,920 little-endian signed PCM16 frames at 44,100 Hz, for 1.2 seconds.
  [Published CAF](https://raw.githubusercontent.com/signalapp/Signal-iOS/6303e7f2a1b82e98584639bcdddbf238344f0b73/Signal/Sounds/end_call_tone_cept.caf)
  · [Signal playback resource mapping](https://github.com/signalapp/Signal-iOS/blob/6303e7f2a1b82e98584639bcdddbf238344f0b73/SignalServiceKit/Util/Sounds.swift#L189-L193)
  · [FFmpeg CAF demuxer](https://github.com/FFmpeg/FFmpeg/blob/n7.1.5/libavformat/cafdec.c)
  The CAF files of the FATE suite also carry compressed packets, several of them in codecs the
  module already decodes, such as AAC-LC, IMA ADPCM and Opus.
- Next: recognize CAF version 1, parse bounded 64-bit chunk extents, and map fixed-width
  interleaved `lpcm` descriptions and data to the existing PCM read and seek path. Start with
  signed PCM16 and report unsupported payloads as CAF with the codec identified.
- Done when: the published tone opens with the correct rate, channel count and frames; preloaded
  and streamed reads match a reference decoder at the start, arbitrary seeks and the last frame;
  malformed chunk extents and unsupported encodings receive explicit diagnostics.
- Related: std.audio.025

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
- Related: std.audio.021, std.audio.026

### std.audio.029 — Restore the MP3 bit reservoir after a playback seek

- Evidence: a voice seeks by decoding one packet before its target. In `mp3-stereo-44100.mp3` the
  first packet played after a seek to frame 5,000 differs from uninterrupted decoding by up to 12,244,
  because its main data starts in earlier packets. `SoundFile.decodePcm16` gives the exact samples.
- Next: read back from the target until the main data every played packet borrows is held, and feed
  those packets to the decoder without playing them.
- Done when: playback after random seeks in MP3 files with a full reservoir matches uninterrupted
  decoding sample for sample.

### std.audio.030 — Decode the E-AC-3 coding tools that broadcast streams use

- Evidence: six of the FATE `eac3` streams are refused. `coupling_aht.ec3`,
  `csi_miami_5.1_256_spx_small.eac3`, `csi_miami_stereo_128_spx_small.eac3` and
  `serenity_english_5.1_1536_small.eac3` open, announce their duration, then fail on their first packet
  with "E-AC-3 mixing metadata is not supported". `csi_miami_stereo_128_spx.eac3` and
  `the_great_wall_7.1.eac3` stop at the index with "E-AC-3 packet has no sync word", although FFmpeg plays
  them. The decoder also states that the adaptive hybrid transform, spectral extension, enhanced
  coupling and transient processing are missing.
- Next: skip the mixing metadata in `parseEac3Bsi` (`src/codec/eac3/eac3.swg`), since it does not change a
  plain decode, and see which tool each stream needs next. Report at open what cannot be decoded.
- Done when: the independent streams of that folder match FFmpeg within tolerance, and a stream that
  needs a missing tool is refused by `SoundFile.load` with the name of the tool.
- Related: std.audio.023

### std.audio.031 — Play sound files that are cut short or slightly wrong

- Evidence: FFmpeg plays each of these files and `SoundFile` refuses the whole file.
  - Cut in the last page or frame: Ogg ("Ogg page runs past the end of the file", 19 files of the FATE
    `vorbis` folder), AC-3 (`monsters_inc_*_small.ac3`), MP3 (`compl.bit`) and WAV
    (`FLCL_Ending_My-short.wav`). Interrupted downloads and recordings look like this.
  - ID3 tags around ADTS: `id3v1.aac`, `id3v2.aac` and `id3v2_two_tags.aac` have "no sync word".
  - WAV headers: `divertimenti_2ch_96kHz_s24.wav` declares a RIFF size twelve bytes short, because its
    writer did not count the `fact` chunk, and is an "invalid wav". `wrong-avg-byterate.wav` is refused
    for a byte rate that PCM playback does not need.
- Decision: state once, for every format, that the complete packets before a cut are played and that the
  caller can learn the file is incomplete. Video containers already play up to the cut.
- Next: apply the rule to Ogg and WAV, whose readers know the last complete packet or frame.
- Done when: the files above play all their complete frames, and a file without one is still refused.
- Related: std.audio.028

### std.audio.032 — Play every link of a chained Ogg file

- Evidence: `ogg-vorbis/chained-meta.ogg`, `ogg-opus/chained-meta.ogg` and `ogg-flac/chained-meta.ogg` of the
  FATE suite hold two logical streams in sequence. `SoundFile` plays the first and reports its length
  as the whole file, without an error: 1,323 samples for 2,518, 4,800 for 9,600 and 8,820 for 17,640.
  Recorded internet radio is stored this way.
- Next: continue the index over the pages that follow the last page of a stream, starting with links
  of the same codec, rate and channel count. Expose the tags of each link.
- Done when: the three files give FFmpeg's sample counts, seeks work in both links, and a link that
  changes rate or channel count is reported to the caller.

### std.audio.033 — Open MP3 files whose LAME padding covers a whole frame

- Evidence: FATE's `gapless.mp3`, a complete file written by LAME, is refused with "sound padding consumes the
  final packet". Its tag declares 1,984 padding samples. The reader keeps 1,455 of them after the
  decoder delay, more than the 1,152 samples of the last frame, and `openPacketStream` rejects a
  trailing trim longer than the last packet.
- Next: in `src/file/mp3/mp3.swg`, drop the frames that the padding covers entirely and trim the rest from
  the frame before.
- Done when: `gapless.mp3` opens with FFmpeg's sample count, and a fixture covers a padding of more than one
  frame.

### std.audio.034 — Choose which remaining audio formats to read

- Evidence: `SoundFile` refuses these formats of the FATE suite by their extension: WavPack, Monkey's Audio,
  TTA, TAK, Shorten, MPEG-4 ALS, MLP and TrueHD, Musepack, Windows Media Audio, QOA, Matroska audio
  (`.mka`) and Wave64 (`.w64`). TrueHD also occurs in the transport streams of std.video.048.
- Decision: which of them the module reads. WavPack and Monkey's Audio are the lossless formats found
  in music collections, `.mka` needs only an entry point to the Matroska reader, and Wave64 is a WAVE
  file with 64-bit sizes, close to the RF64 work of std.audio.020.
- Next: decide the list, then give each chosen format its own entry with a FATE fixture.
- Done when: every format above has an entry, a reader, or a refusal that names it.
- Related: std.audio.020, std.audio.025, std.video.048
