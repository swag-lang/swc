# Video Backlog

Open work on video codecs, container support, recording throughput, and bounded audio-window
lifetimes. `Video.IDecoder` and `Video.IEncoder` define the module's stream interfaces.

### std.video.044 — Reduce the remaining cost of VP8 inter prediction and reconstruction

- Evidence: one-worker 720p rotation with packed output takes 1.577 ms CPU per version 0 picture
  in Swag and 0.995 ms in FFmpeg 9.1. Use the static and rotating controls plus the hidden
  alternate-reference WebM fixture. The latter builds its index from memory because it lacks Cues.
- Next: profile vertical filtering and picture preparation on camera and rotation. Inlining the
  vertical filter, capturing plane pointers once per macroblock, and packing right-border copies
  showed no repeatable gain against identical-binary controls.
- Done when: end-to-end version 0 decode narrows the gap with byte-exact static, rotating, and
  alternate-reference controls.

### std.video.045 — Extend AVIF beyond palette-based still images

- Evidence: `Video.Avif` exposes AVIF reading and writing, while Pixel registers the still-image
  reader as a raster format. The current AV1 subset reads Gray8/10/12 and RGB8 identity palette
  frames and writes Gray8 and RGB8 identity palettes. It does not decode ordinary transform-coded
  AV1 pictures, chroma-subsampled color or alpha. On photo fixtures at 35.33 and 39.00 dB, compact
  Swag output is 59,261 and 120,979 bytes versus 25,300 and 48,200 bytes from libaom.
- Next: scope a general AV1 still-keyframe decoder before extending the palette-only subset.
  Ordinary YUV 4:2:0 photos require block syntax, transform coefficients, inverse transforms,
  reconstruction filters, and color conversion; no reusable general AV1 decoder exists in
  `std.video` today. Start with independently produced 8-bit Main-profile key frames and fixtures
  from both libaom and dav1d, then add RGB photo and alpha comparisons.
- Done when: ordinary 8-bit color AVIF key frames decode across independent producers, RGB and
  RGBA photo fixtures round-trip within codec tolerance, malformed inputs respect resource limits,
  and unsupported HDR or sequence features are reported explicitly.
- Related: std.video.011, std.pixel.image.036, app.scope.viewers.009

### std.video.041 — Reduce file-backed Y4M conversion cost and verify odd chroma siting

- Evidence: with one worker, file-backed camera 4K takes 7.39 ms per picture in Swag and 5.40 ms
  in FFmpeg 9.1. Both reading memory with reusable RGB24 take 4.67 and 5.77 ms. On 9 × 7,
  FFmpeg moves Cb one pixel earlier for MPEG-2 and PAL-DV, and Cr one row earlier for PAL-DV.
- Next: profile file input and packed RGB stores separately. Decide how odd-sized chroma siting
  should carry through to RGB, using the reference shift as a comparison.
- Done when: 4:2:0 and 4:2:2 conversion narrows the measured file-backed gap, and existing RGB
  output is byte-exact or each changed fixture follows the documented siting policy.

### std.video.042 — Narrow the Motion JPEG decoding gap on textured 4:2:2

- Evidence: the RGB comparison measures the retained reader at 2.58 ms per textured 720p picture, against 2.80 ms
  for FFmpeg 9.1 and 2.60 ms for libjpeg-turbo 3.2.1. Swag leads both on 4:2:0 and 4:4:4.
- Experiment: packing each JPEG quantization value with its transposed IDCT
  destination preserves exact RGB on 4:2:2, 4:2:0 and 4:4:4 controls. Seven
  pinned 4:2:2 A/B/A triplets give baseline/candidate reader medians of 2.555
  and 2.602 ms per frame; the paired wall median is 0.58% faster but process
  CPU is unchanged. Median A/A wall change is 0.31%, with -9.39% to +3.91%
  individual drift. Reject this candidate as indistinguishable from noise.
- Next: profile the AC coefficient loop and inverse transform on the same 4:2:2
  packets, using the same chroma sampling mode with libjpeg-turbo.
- Done when: the measured gap shrinks with identical RGB relative to the current Swag decoder
  across 4:2:0, 4:2:2 and 4:4:4 in the video readers.

### std.video.001 — Reduce the remaining serial cost of H.264 decoding

- Evidence: a one-worker, packed-output comparison of 240 exact 1080p pictures gives Swag/FFmpeg
  9.1 CPU times of 4.48/2.11 ms on Baseline and 8.05/4.72 ms on High. Baseline motion compensation
  and High CABAC still need profiling outside the IDCT.
- Next: profile a different CABAC stage and the remaining Baseline motion work. A sparse scan-0–3
  IDCT is 27% faster in isolation but its dispatch makes whole decode 3.6% slower. Whole-sample
  copy specialization also regressed Baseline. Keep residual buffers initialized on parse errors
  and resolution reuse; intra can read blocks that bypass entropy parsing.
- Measurement: use one VCL slice per picture, one AVC lane, warm references, forward decode and
  interleaved identical inputs. Measure the decoding thread and caller. On hosts without counters,
  compare Callgrind instruction counts and confirm time over at least five interleaved runs.
- Done when: serial decode is at most four-thirds of single-threaded FFmpeg on the same fixtures,
  with exact Baseline, Main, High and 4:4:4 planes and unchanged truncated-input handling.
- Related: std.video.013, compiler.codegen.005, std.video.018.

### std.video.005 — Reduce the remaining serial cost of H.265 decoding

- Evidence: a one-worker comparison with equal packed output gives Swag/FFmpeg 9.1 CPU times
  of 40.29/31.43 ms for camera Main10 4K and 48.49/28.45 ms for synthetic 3840 × 2076.
  Significance contexts, 16-bit plane traffic and per-block entry overhead remain candidates.
- Next: measure significance context selection on motion, all-intra and WPP clips. Out-of-line
  significance runs used fewer instructions but took more time. Waiting for references on first
  use regressed the four-lane fixture. Keep interpolation at 128 bits unless a wider version
  beats the observed pack, unpack and shuffle bottleneck.
- Measurement: warm and decode forward, verify which threads carry decoding, and alternate stage
  implementations in one process on the same blocks.
- Done when: serial Main10 decode costs at most four-thirds of FFmpeg on identical output and
  fixtures, with exact conformance and reference planes.
- Related: std.video.001, std.video.009, compiler.codegen.005, compiler.codegen.019

### std.video.039 — Reduce MPEG-4 Part 2 decode cost and isolate QPEL differences

- Evidence: five fixtures still take 1.89 to 2.37 times single-worker FFmpeg 9.1. On the first
  QPEL P picture, macroblock `(0,2)` matches motion vectors and pre-residual prediction within
  one sample, but inferred residuals differ by up to 32. Block 0 dequantized coefficients match;
  an independent IDCT matches Swag. FFmpeg post-IDCT samples are still needed to locate the gap.
- Next: profile coefficient and inverse-transform work on textured intra and predicted streams.
  Capture FFmpeg's actual post-IDCT QPEL samples before changing motion compensation, and add
  a B-picture QPEL fixture.
- Done when: the same inputs approach single-worker FFmpeg while maintaining conformance and
  measured sample-error bounds, and the QPEL difference has a reproducible explanation.

### std.video.040 — Reduce the remaining RealVideo filter cost

- Evidence: the long-stream reference comparison still has a substantial gap: one set measured
  0.135 ms per picture for Swag and 0.038 ms for FFmpeg 9.1 over 720 pictures. Remeasure after
  the latest entropy changes before attributing the remainder to filtering.
- Next: measure packed deblocking across independent edge samples on the extended I/P/B stream
  and original short clips using interleaved single-worker runs.
- Done when: the benchmarks show a repeatable reduction and reference planes and timestamps
  stay exact, including motion vectors outside the visible picture.

### std.video.009 — Extend H.265 range extensions beyond jointly coded planes

- Evidence: existing progressive fixtures cover jointly coded 8-, 10- and 12-bit YCbCr and
  monochrome video. Unequal depths, separate colour planes, GBR, implicit RDPCM, persistent Rice
  adaptation, CABAC bypass alignment, cross-component prediction, and per-unit chroma offsets
  remain outside the coverage described by these fixtures. HEIF monochrome SPS acceptance ends
  at 10 bits.
- Next: choose independent separate-plane and additional range-extension fixtures before
  expanding the decoder, and verify remaining HEIF depth coverage separately.
- Done when: redistributable fixtures match reference planes across newly supported profiles
  and malformed input stays within configured limits.
- Related: std.video.005

### std.video.013 — Reduce H.264 multi-slice scheduling waits

- Evidence: the six-slice 4K High CABAC camera fixture contains 48 pictures and two GOPs of 24.
  Score 42 pictures after six warm-up pictures with identical packed output and CPU affinity.
  Earlier banded parsing/reconstruction spent about half of both workers' samples waiting;
  one-slice timings cannot establish progress on this shape.
- Next: measure waits and cache misses across frame lanes. Publishing rows from serial raster
  reconstruction left the 4K median unchanged; profile current waits before reconsidering it.
- Done when: the same fixture shows lower scheduling overhead with exact output, bounded queues
  and forward progress, with one-slice performance preserved.
- Related: std.video.001, language.parallelism.001

### std.video.014 — Decode multiple slices and B pictures in separate H.264 colour planes

- Evidence: JM 19.0 provides independent one-slice IDR/P plane references; FFmpeg rejects these
  separate-plane SPSs. Multi-slice assembly and B-picture reference behavior still need coverage.
- Next: track multiple slice starts per plane and generate a four- to six-picture JM 19.0
  IDR/P/B stream. Compare against `ldecod`, including reference-list modification, temporal-direct
  state per plane, nonmonotone seeks, and incomplete plane sets.
- Done when: the new slice forms match reference planes, incomplete sets fail before publishing,
  and common-mode pictures remain exact.

### std.video.010 — Finish VP9 inter-picture decoding and container playback

- Evidence: the internal decoder exercises a subset of key, intra-only, and inter pictures. The
  public Matroska reader advertises WebM for existing codecs; VP9 dispatch remains open.
  Coefficient reading accounted for about 52% on the 1080p key-picture profile.
- Next: adapt coefficients in nonparallel refreshing lossless inter pictures and retain
  segmentation across inter pictures. Complete inter syntax and reference slots, then connect
  the decoder to the existing picture, plane, and seek contract. Keep unsupported intra-only
  paths explicitly rejected and retain Opus/Vorbis synchronization.
- Done when: redistributable VP9 Matroska/WebM fixtures decode and seek against reference planes,
  malformed input respects limits, and Scope discovers the playback support independently of
  its binary structure viewer.
- Related: std.video.011, app.scope.binary.011

### std.video.011 — Decode AV1 pictures in Matroska and WebM

- Evidence: the Matroska demuxer already accepts the `webm` document type and retains packet
  timestamps, seek points and lacing, but has no AV1 picture decoder. Its advertised extension
  is `.mkv`. Swag Scope builds its playback selectors from `Reader.decodableFormats()`, so the
  missing implementation belongs to the video module.
- Next: integrate a bounded AV1 decoder through the existing picture/plane and seek contract,
  advertise WebM when supported, and retain the existing Opus/Vorbis audio integration.
- Done when: redistributable AV1 fixtures decode and seek with reference plane comparisons,
  malformed input respects decoder limits, audio remains synchronized, and Scope discovers the
  supported format automatically while keeping its separate binary structure viewer.
- Related: std.video.010, app.scope.binary.011

### std.video.006 — Interlaced H.264 is not decoded

- Evidence: `decode/h264/sets.swg` refuses a sequence set without `frame_mbs_only_flag`
  ("video decoder does not support interlaced H.264 streams"). A survey of one personal
  library found one such film (telecined to fields) and no interlaced H.265 or MPEG-4 Part 2.
- Next: implement field coding — `field_pic_flag`, pictures built from two fields with their
  own reference lists and picture order counts, and field deblocking and prediction rules —
  starting from a redistributable interlaced fixture.
- Done when: an interlaced fixture decodes byte-exact against FFmpeg and progressive fixtures
  keep their output.

### std.video.002 — Refreshing a bounded sound window interrupts playback

- Evidence: every Matroska sound-window rebuild publishes a new `SoundFile`
  (`publishSeekSound`), so the player replaces its voice and the listener hears the seam.
  `Audio.SoundFile.openPacketStream` copies its packet table and a voice reads it without a
  lock.
- Next: define an ownership and synchronization contract that lets a playing packet stream
  observe appended packets, then grow or hand off the window without replacing the voice.
- Done when: a long network-share playback crosses several refresh boundaries without an
  audio interruption.
- Related: std.video.003

### std.video.003 — Retired sound windows remain alive until the video closes

- Evidence: `FileIndex.seekSounds` keeps every published `PublishedSound` until `opDrop`.
- Next: make the last consumer of a window observable (player voice and decoder) and release a
  superseded window when it is gone.
- Done when: several refreshes keep only the active and genuinely referenced windows, and a
  seek cannot read freed packet storage.
- Related: std.video.002

### std.video.015 — Improve H.264 bit allocation and 1080p60/4K60 capture throughput

- Evidence: `Mp4.SoftwareRecording` still needs scene-cut detection and a packet bound for
  PCM fallback at QP 51. On the scene transition, Swag measures 43.34 dB luma
  PSNR at 1.502 Mbit/s and x264 44.52 dB at 1.421 Mbit/s. A codec-only slice benchmark favored
  eight slices, while a live two-screen run lost more slots under a different capture load.
- Next: profile region estimation, motion search, and intra scoring on the same mixed 1080p input.
  Compare slice waves with estimation before writing, remaining packed estimator/forward 4×4 work,
  8×8/16×8 partitions, and trellis or adaptive dead-zone choices. Reuse motion search for exact QP 0.
  Zero-residual guards stayed in control noise and scalar unrolling spilled. If CABAC is selected,
  plan Main-profile support. Add scene-cut input to rate control and preserve target-rate accuracy.
- Next: choose the slice count after measuring concurrent capture and readback at 1080p60 and
  4K60. Expose per-frame encode latency and dropped-slot counters.
- Done when: both capture rates produce playable files at useful bitrates in the native decoder
  and a reference player, with measurable rate, latency and dropped frames. Consider a platform
  encoder only if the software path cannot meet the required profile.
- Related: app.capture.011, std.video.016, platform.portability.099

### std.video.016 — Add timed MP4 metadata, indexed opening, and portable AAC end edits

- Evidence: `Video.Reader` scans fragments on opening and has no timed metadata track. For an
  89-picture tail, native AAC output is exactly 142,400 samples, while the reference player
  returns 142,976 after a packet-copy trim and 143,360 after full software conversion.
- Next: add interleaved metadata tracks and expose them in `Video.Reader`. Compare finalized
  indexing or packet discard metadata for AAC end boundaries without changing the selected
  picture range. Seek from the final keyframe index without scanning the full file.
- Done when: video, two sound tracks and metadata play in the module and reference players,
  fragment-boundary prefixes still open, compressed interiors stay byte-identical, and a
  synthetic four-hour multi-gigabyte stream seeks from the index with bounded muxer memory,
  64-bit offsets, and no cumulative rounding.
- Related: std.video.015, std.video.017, std.audio.015, app.capture.011, app.capture.013,
  app.capture.034

### std.video.017 — Make multi-range MP4 joins sample-exact for AAC

- Evidence: multi-range joins still round to whole AAC packets, while the single-range native
  trim can use sample-exact presentation edits and preserve preroll across repeated cuts.
- Next: apply exact audible edits to multi-range joins without exposing retained preroll or
  accumulating rounding. Carry timed metadata once std.video.016 exposes it.
- Done when: kept ranges retain byte-identical compressed interiors, continuous timestamps and
  sample-exact audible joins while keeping bounded memory and publishing only complete output.
- Related: std.video.016, app.capture.037

### std.video.018 — H.264 strong chroma deblocking remains scalar vertically

- Evidence: weak luma/chroma in both orientations, strong luma in both orientations and
  strong horizontal chroma are packed in `h264/deblock.swg`. `filterChromaStrongVertical`
  still filters two-line scalar segments through `filterChroma`. A transposed-tile
  vertical strong-chroma kernel, built the way `filterLumaVertical` is, was slower than
  the scalar segments on the Release microkernel. A later direct two-row SIMD prototype
  avoided the tile but added unconditional stack traffic and saved-register work on weak
  and zero-strength segments; isolating the helper still spilled values across its call.
- Next: find a vertical strong-chroma layout cheaper than the rejected transpose and scalar
  `bs=4` specialization. The scalar specialization matches the generic filter and FFmpeg but
  five 4K A/B/A triplets do not show a reliable gain. Confirm retained packed deblocking kernels
  in a complete 1080p decode profile.
- Done when: decoded frames remain byte-exact, a profitable strong vertical chroma kernel is
  retained or ruled out with an end-to-end profile, and the 1080p profile confirms the
  other gains.
- Related: compiler.codegen.022, std.video.001.

### std.video.019 — Irregular H.264 directional intra prediction still needs a measured packed strategy

- Evidence: `intra.swg` already packs the 16x16 simple stores and plane predictor, selected
  8x8 directional rows, and several chroma stores. Irregular 4x4/8x8 predictors and chroma-plane
  arithmetic retain scalar paths; earlier gather/table and narrow-store prototypes were neutral
  or slower and must be remeasured against the current inlined wrappers.
- Next: profile the remaining directional modes, reduce representative edge layouts, and retain
  packing only when it improves their share of complete decoding.
- Done when: conformance streams remain byte-exact and the remaining directional modes each
  have a measured decision, with a retained packed kernel improving the staged reconstruction
  profile.
- Related: std.core.043, std.video.001.

### std.video.020 — Keep remaining H.264 pixel kernels in profitable lane widths

- Evidence: the packed horizontal six-tap path is in place. The one-worker camera comparison
  still gave 35.55/21.36 ms per picture for Swag/FFmpeg 9.1. Use the same High, camera and fractal
  fixtures to tell end-to-end improvements from narrow kernel gains.
- Next: profile residual widths and vertical interpolation; compare narrower lanes only where
  widening, register pressure or spills dominate the retained kernel.
- Done when: remaining prediction, residual, reconstruction and deblocking choices are
  measured, byte-exact, and fit the maintained pixel budget. Close if none is profitable.

### std.video.035 — Matroska signed discard padding is not trimmed per packet

- Evidence: negative `DiscardPadding` is ignored, and positive padding is subtracted only from the last lace even when it spans earlier audio packets. The audio packet contract exposes only stream-edge trims, so the current video module cannot skip decoded samples at an arbitrary packet edge.
- Next: add leading and trailing decoded-frame trims to the packetized audio contract, apply them in the Matroska packet table, and verify positive and negative padding across laced and later blocks against decoded PCM references.
- Done when: signed padding removes the stated samples from each affected block without changing the timeline of surrounding audio.

### std.video.038 — Index additional Annex B parameter changes across seeks

- Evidence: replacement PPS and existing reset/access-point fixtures provide a reference for
  extending indexing to other parameter changes beyond the stable SPS/VPS configurations.
- Next: add a parameter-change fixture that requires different setup on opposite sides of the
  boundary. Extend the index and verify fresh and nonmonotone seeks on both sides, preserving
  the tested IDR/CRA/BLA, EOS, output-suppression and AVC POC reset behavior.
- Done when: new configuration changes preserve stable display numbering and bounded reference
  fixtures decode and seek exactly.
