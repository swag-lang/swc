# Video Backlog

Open work on video codecs, container support, recording throughput, and bounded audio-window
lifetimes. `Video.IDecoder` and `Video.IEncoder` define the module's stream interfaces.

### std.video.001 — Reduce the remaining serial cost of H.264 decoding

- Evidence: a one-worker, packed-output comparison of 240 exact 1080p pictures gives Swag/FFmpeg
  9.1 CPU times of 4.48/2.11 ms on Baseline and 8.05/4.72 ms on High. Baseline motion compensation
  and High CABAC still need profiling outside the IDCT. Callgrind's cache simulation of a
  13-picture 1080p extract counts 25.5 million first-level data misses, down from 31.5 million
  under a 1024-byte chrominance stride, with no change in time on a host whose first-level
  cache has twelve ways; `copyPlane` and chrominance interpolation hold the most read misses.
- Next: profile a different CABAC stage and the remaining Baseline motion work. Prioritize
  complete decode costs before sparse IDCT or specialized copies, which regressed end-to-end.
  Use one VCL slice per picture, one AVC lane, warm references and interleaved forward runs
  measuring the decoder thread and caller.
- Done when: serial decode is at most four-thirds of single-threaded FFmpeg on the same fixtures,
  with exact Baseline, Main, High and 4:4:4 planes and unchanged truncated-input handling.
- Related: std.video.013, compiler.codegen.005, std.video.018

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

### std.video.005 — Reduce the remaining serial cost of H.265 decoding

- Evidence: a one-worker comparison with equal packed output gives Swag/FFmpeg 9.1 CPU times
  of 40.29/31.43 ms for camera Main10 4K and 48.49/28.45 ms for synthetic 3840 × 2076.
  Significance contexts, 16-bit plane traffic and per-block entry overhead remain candidates.
  Callgrind's cache simulation of a 1080p extract decoded on one worker counts 53.6 million
  first-level data misses over 48 pictures, half of them writes, which is eleven passes over
  the 6.2 MB of 16-bit planes a picture: the offset pass that swaps each plane with a scratch
  one and rewrites it whole takes 10.6 million, reference reads 8.5, the reduction to eight bits
  for output 7.0, deblocking 6.2, and block and motion state 5.5, a third of it the clears
  that open a picture. Strides are an odd number of cache lines at 1280, 1920 and 3840 wide.
  Filtering row by row on a lone worker, as overlapped lanes do, gave the same pictures 5 percent
  slower over thirty runs, with 60.3 million misses and a simulated 2 MB second level barely
  relieved (38.8 against 39.8 million): the row copy to the scratch plane costs more than the
  whole-picture swap.
- Next: apply offsets in place from two rolling line copies, so the pass reads and writes each
  line once and needs no scratch plane; the kernels now take one source with a stride and would
  take three row pointers. Measure significance context selection on motion, all-intra and WPP
  clips. Out-of-line
  significance runs used fewer instructions but took more time. Keep interpolation at 128 bits
  unless a wider version beats the observed pack, unpack and shuffle bottleneck. Compare warmed
  forward runs and measure the threads doing decode work.
- Done when: serial Main10 decode costs at most four-thirds of FFmpeg on identical output and
  fixtures, with exact conformance and reference planes.
- Related: std.video.001, std.video.009, compiler.codegen.005

### std.video.006 — Interlaced H.264 is not decoded

- Evidence: `decode/h264/sets.swg` refuses a sequence set with a cleared `frame_mbs_only_flag`.
  Field-coded and MBAFF content need a separate reconstruction path.
  [FFmpeg H.264 picture decoder](https://github.com/FFmpeg/FFmpeg/blob/master/libavcodec/h264_slice.c)
- Next: implement field coding — `field_pic_flag`, pictures built from two fields with their
  own reference lists and picture order counts, and field deblocking and prediction rules —
  starting from a redistributable interlaced fixture.
- Done when: an interlaced fixture decodes byte-exact against FFmpeg and progressive fixtures
  keep their output.

### std.video.009 — Extend H.265 range extensions beyond jointly coded planes

- Evidence: existing progressive fixtures cover jointly coded 8-, 10- and 12-bit YCbCr and
  monochrome video. Unequal depths, separate colour planes, GBR, implicit RDPCM, persistent Rice
  adaptation, CABAC bypass alignment, cross-component prediction, and per-unit chroma offsets
  remain outside the coverage described by these fixtures. The HEIF path already decodes
  12-bit monochrome and reduces the reconstructed samples to eight bits for image output.
- Next: choose independent separate-plane and additional range-extension fixtures before
  expanding the decoder. Compare the native bit-depth output contract in std.video.046 before
  extending the public plane formats.
- Done when: redistributable fixtures match reference planes across newly supported profiles
  and malformed input stays within configured limits.
- Related: std.video.005, std.video.046

### std.video.010 — Decode the remaining VP9 profiles and track layouts

- Evidence: profile 0 matches libvpx on its conformance vectors and plays from Matroska, WebM and
  classic MP4. Profiles 1 through 3 are refused: other chroma samplings, RGB and 10 or 12 bits per
  sample. A displayed picture of another size than its track, a hidden picture after the displayed
  one in a superframe, and VP9 in fragmented MP4 are refused too. Reading coefficients takes about
  half of the instructions of a noisy 1080p clip.
  [FFmpeg VP9 decoder](https://github.com/FFmpeg/FFmpeg/blob/master/libavcodec/vp9.c)
- Next: generalize reconstruction and the loop filter over chroma sampling and sample depth,
  reusing the deep planes of H.264 and HEVC.
- Done when: the profile 1 through 3 libvpx vectors match, tracks that change size present each
  picture at its size, and fragmented VP9 MP4 seeks against reference planes.
- Related: std.video.011, std.video.046, app.scope.binary.011

### std.video.011 — Decode timed AV1 in Matroska, WebM and MP4

- Evidence: Matroska already advertises `.mkv` and `.webm` and retains timed laced packets.
  AV1 video needs a decoder beyond still-only palette reconstruction. FFmpeg integrates dav1d
  as one reference decoder for timed AV1.
  [FFmpeg dav1d adapter](https://github.com/FFmpeg/FFmpeg/blob/master/libavcodec/libdav1d.c)
- Next: integrate bounded temporal AV1 reconstruction through the existing picture, plane and seek
  contract, sharing still-frame reconstruction from std.video.045 where suitable. Carry the
  configuration through Matroska and ISO BMFF and preserve existing audio timing.
- Done when: independent AV1 WebM and MP4 fixtures decode and seek against reference planes,
  audio remains synchronized, and Scope discovers the playback support.
- Related: std.video.010, std.video.045, app.scope.binary.011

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
  Choose the slice count after measuring concurrent capture and readback at 1080p60 and
  4K60. Expose per-frame encode latency and dropped-slot counters.
- Done when: both capture rates produce playable files at useful bitrates in the native decoder
  and a reference player, with measurable rate, latency and dropped frames. Consider a platform
  encoder only if the software path cannot meet the required profile.
- Related: app.capture.011, std.video.016, platform.portability.099

### std.video.016 — Add timed MP4 metadata, indexed opening, and portable AAC end edits

- Evidence: `Video.Reader` scans fragment headers on opening, although the writer generates
  a final `mfra` index and `FragmentedIndex.open` reads it separately. The reader has no timed
  metadata track. For an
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
- Related: compiler.codegen.022, std.video.001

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
- Related: std.core.043, std.video.001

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

### std.video.039 — Reduce MPEG-4 Part 2 decode cost and isolate QPEL differences

- Evidence: `bench/video-benchmark` measures four noisy 1080p I/P/B streams, one
  thread, in milliseconds per picture, against FFmpeg 6.1 twice: the `ffmpeg` command, and a bare
  libavcodec loop that sends packets held in memory and discards the frames. The command spends
  0.3 to 1 ms per picture outside the decoder, so the loop is the stricter reference.

  | Stream | Swag | libavcodec loop | `ffmpeg` command |
  | --- | --- | --- | --- |
  | H.263 quantiser, dense | 6.65 | 5.83 (1.14) | 6.77 (0.98) |
  | H.263 quantiser, lighter | 2.44 | 2.09 (1.17) | 2.41 (1.01) |
  | MPEG quantiser, dense | 7.03 | 6.99 (1.01) | 7.40 (0.95) |
  | MPEG quantiser, lighter | 2.65 | 2.45 (1.08) | 2.76 (0.96) |

  Each figure is the lowest of eight interleaved passes, and the host still moved by ten percent
  between series: other series put the H.263 streams at 1.09 to 1.26 times the loop. The MPEG
  quantiser now scales intra and predicted blocks in the 16-bit pairs, which took 12.6 percent
  of the instructions off such a stream. The H.263 streams decode sample-exact against
  `ffmpeg -flags +bitexact -idct simple`, and the MPEG-quantiser streams against
  `ffmpeg -cpuflags 0 -idct simple`. FFmpeg's x86 transform differs from its portable one by a
  rare single level (30 samples of 280 million on the lighter MPEG-quantiser stream), which
  bounds how far the stream tolerances can tighten. `+bitexact` also makes FFmpeg repair the
  parity of intra blocks, which no default decode does, so that flag is not a reference for the
  MPEG quantiser. The table predates the last two passes, which the host was too unsteady to
  time on whole streams: they are measured by callgrind, with its cache and branch simulation,
  on a 13-picture extract of the dense H.263 stream decoded twice.

  | | Before | Now | libavcodec loop |
  | --- | --- | --- | --- |
  | Instructions, millions | 3052 | 2640 | 2272 |
  | First-level data cache misses, millions | 22.7 | 15.1 | 11.4 |
  | Mispredicted branches, millions | 17.3 | 13.6 | 10.4 |

  Of Swag's misses 4.9 million belong to the benchmark's copy of every picture into caller
  planes, which the libavcodec loop does not make. Motion compensation took two thirds of the
  read misses while the chrominance stride of a 1920 wide picture was 1024 bytes: a stride of an
  odd number of cache lines removed 7.6 million. The same stride change alone left H.264 time
  unchanged on this host, so its share of what follows is not established. The lowest of forty short runs puts the last
  pass at 0.93 times the one before on the H.263 extract and 0.97 on the MPEG-quantiser one.
  What remains over libavcodec, in millions of instructions: coefficients 610 against 520 and
  prediction samples 370 against 190, where each line costs 20 instructions against 13; the two
  decoders level on the transform and on intra blocks. Against the
  libavcodec loop the fixtures run at 0.71 (`ffmpeg-mpeg4-packed`), 0.73
  (`ffmpeg-mpeg4-simple`), 0.77 (`ffmpeg-mpeg4-b-packets`), 0.85 (`ffmpeg-libxvid-packed`), 0.88
  (`ffmpeg-mpeg4-motion-4k`), 0.91 (`ffmpeg-mpeg4-bvop`) and 1.07 (`ffmpeg-mpeg4-custom-matrix`)
  times its cost, measured before the MPEG quantiser moved to pairs, after which the last two
  run at 0.75 and 0.97; the two 32 by 32 fixtures run at a quarter of it, where fixed cost per
  picture dominates. On the first QPEL P picture, macroblock `(0,2)` matches motion vectors and
  pre-residual prediction within one sample, but inferred residuals differ by up to 32. Block 0
  dequantized coefficients match; an independent IDCT matches Swag. FFmpeg post-IDCT samples are
  still needed to locate the gap.
- Next: time the last two passes on whole streams on a quiet host. A predicted block that codes
  nothing still pays a call that saves five registers. Storing two reconstructed rows at a time
  needs a store of the high half of a 128-bit vector and was estimated at one percent. Measure
  the fixtures' actual error against FFmpeg and tighten the stream test tolerances to it.
  Capture FFmpeg's actual post-IDCT QPEL samples before changing motion compensation, and add a
  B-picture QPEL fixture.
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

### std.video.041 — Reduce file-backed Y4M conversion cost and verify odd chroma siting

- Evidence: with one worker, file-backed camera 4K takes 7.39 ms per picture in Swag and 5.40 ms
  in FFmpeg 9.1. Both reading memory with reusable RGB24 take 4.67 and 5.77 ms. On 9 × 7,
  FFmpeg moves Cb one pixel earlier for MPEG-2 and PAL-DV, and Cr one row earlier for PAL-DV.
- Next: profile file input and packed RGB stores separately. Decide how odd-sized chroma siting
  should carry through to RGB, using the reference shift as a comparison.
- Done when: 4:2:0 and 4:2:2 conversion narrows the measured file-backed gap, and existing RGB
  output is byte-exact or each changed fixture follows the documented siting policy.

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

- Evidence: the AVIF registry reads and writes monochrome 8-, 10- and 12-bit palette stills
  and 8-bit RGB identity palettes. Ordinary transform-coded photos, chroma-subsampled color,
  alpha and sequences remain unavailable. On two matched-fidelity photos, compact Swag output
  was about 2.3–2.5 times the size of libaom output.
  [libavif converter and codec support](https://github.com/AOMediaCodec/libavif/blob/main/README.md)
- Evidence: FFmpeg 7.1.5 decodes Save In's 3200 × 2133 product photograph. Its AV1 header
  declares an 8-bit High still, 128-pixel superblocks, full-range YUV 4:4:4, BT.709 primaries,
  sRGB transfer and SMPTE 170M matrix coefficients. The frame uses base quantizer 64, selectable
  transform sizes and deblocking on all planes. Scope first rejects the superblock size.
  Decoding this file also requires quantized transform reconstruction and YUV-to-RGB conversion.
  The traced input has SHA-256
  `eb07201440174dd07c6b99cd72d8880ca7ceda2bc41555ca0d270b33d5c13eac`.
  [Save In demo AVIF](https://github.com/gyng/save-in/blob/cb9b8a3a4e59b7f88bc24e735dc945481db1e4fd/docs/store/assets/demo-photo.avif)
- Next: reconstruct bounded AV1 still keyframes using transform coefficients, inverse transforms
  and reconstruction filters. Start with libaom-produced 8-bit Main-profile fixtures and
  compare them against dav1d. Use the Save In photograph to verify the High-profile path and
  its YUV 4:4:4 color conversion.
- Done when: independently encoded 8-bit color AVIF keyframes decode, RGB and RGBA photo
  fixtures round-trip within codec tolerance, and unsupported HDR or sequence features are explicit.
- Related: std.video.011, std.video.046, std.pixel.image.036, app.scope.viewers.009

### std.video.046 — Preserve decoded precision and HDR color information

- Evidence: `PlanarFrame` stores 8-bit samples with a range and matrix. H.265 decodes higher
  precision internally and narrows it for the public frame. The HEIF path rejects PQ and HLG
  transfer characteristics on color items. The ISO-BMFF AVC reader exposes the initially declared
  range, primaries, transfer and matrix from the AVC sequence parameter set. FFmpeg publishes
  pixel format, primaries, transfer, matrix, range and coded side data in decoded frames.
  [FFmpeg frame contract](https://github.com/FFmpeg/FFmpeg/blob/master/libavutil/frame.h)
- Next: add a high-depth planar output alongside existing 8-bit decoded frames. Extend color
  declarations to each decoded frame and other codec/configuration sources. Carry chroma location,
  mastering and content-light metadata through MP4, Matroska and Annex B and define the conversion
  boundary with Pixel.
- Done when: 10-bit PQ and HLG clips retain reference samples and declared color metadata, and
  an SDR conversion matches a reference chart with documented defaults for unspecified values.
- Related: std.video.009, std.pixel.001, std.pixel.003, app.scope.video.007

### std.video.047 — Probe video containers and tracks before choosing a decoder

- Evidence: `Reader.findDecoder` selects by extension. The Matroska reader can probe track
  support and open playable sound when an enabled picture codec is unavailable. FFmpeg probes
  container headers and exposes stream information separately from opening a decoder.
  [FFmpeg demuxing API](https://github.com/FFmpeg/FFmpeg/blob/master/libavformat/avformat.h)
- Next: define a bounded probe that prefers strong signatures, uses extensions for ambiguous
  inputs and reports per-track codec and playback availability. Let callers open a supported
  audio track when the picture is unavailable, including audio-only ISO BMFF.
- Done when: an extensionless MP4 or Matroska is recognized, renamed data is classified
  consistently, and an unsupported picture track leaves supported sound playable with a
  clear reason for the picture limitation.
- Related: std.audio.025, app.scope.video.020

### std.video.048 — Complete MPEG transport stream sound and long-capture opening

- Evidence: the reader indexes one program in a single pass at open, which costs the reading time
  of the whole file before the first picture. MPEG Layer II and LATM sound have no decoder in the
  audio module, so broadcast programs often open silent. TrueHD tracks that interleave AC-3, AAC
  that FFmpeg stores as private data in `.m2ts`, and DVB or PGS subtitles are not offered. A
  program that changes its sequence parameters or picture track fails to open.
- Next: decode the first pictures from a bounded prefix and finish the index in the background, as
  the Matroska reader does. Add Layer II and LATM to the audio module, then their stream types here.
- Done when: a capture of several gigabytes shows its first picture without a full read, and a DVB
  broadcast with Layer II or LATM sound plays in sync.
- Related: std.video.038, std.video.049, std.video.053

### std.video.049 — Complete MPEG-2 program streams and DVD playback

- Evidence: MPEG-1 and MPEG-2 pictures decode from program and transport streams, elementary
  streams, Matroska and ISO-BMFF, checked against FFmpeg on generated streams only: no ISO/IEC 13818-4 conformance
  stream has been decoded. MPEG Layer II and the linear PCM of DVD video have no decoder in the
  audio module, so such programs open silent. Opening reads the whole file before the first
  picture. AVI does not accept its MPEG-2 FourCCs, and a stream that changes its picture
  dimensions fails. The interlaced frames state no field order to a consumer.
- Next: run the conformance streams, then add Layer II and DVD linear PCM to the audio module and
  offer them here. Publish the field order with the frame, and finish the index in the background.
- Done when: the conformance streams match their references, and a DVD title with Layer II or
  linear PCM sound plays in sync and shows its first picture without a full read.
- Related: std.video.048, std.video.006

### std.video.050 — Decode ProRes picture tracks in QuickTime files

- Evidence: the ISO BMFF reader advertises `.mov`. It handles JPEG, AVC and HEVC descriptions
  and has no ProRes picture decoder. FFmpeg recognizes ProRes FourCCs and decodes the picture
  precision and optional alpha.
  [FFmpeg ProRes decoder](https://github.com/FFmpeg/FFmpeg/blob/master/libavcodec/proresdec.c)
- Next: decode one independently encoded 10-bit ProRes 422 track, retaining frame boundaries
  and full precision. Add 4:4:4 and optional alpha once the plane representation can carry them.
- Done when: ProRes 422 and 4444 fixtures open and seek in `.mov` with matching planes and alpha
  when present, and unsupported ProRes variants report a codec limitation.
- Related: std.video.046, std.video.047

### std.video.051 — Expose chapters, track dispositions and container attachments

- Evidence: the decoder interface exposes playable audio and text tracks, with no chapter,
  edition, attachment or unified stream-descriptor API. FFmpeg's Matroska and MOV readers
  publish chapters and stream metadata through their demuxing interface.
  [FFmpeg Matroska demuxer](https://github.com/FFmpeg/FFmpeg/blob/master/libavformat/matroskadec.c)
- Next: publish bounded read-only descriptors for stable track identity, language and dispositions,
  chapter edits, and attachments as byte ranges. Begin with Matroska chapters and attachments,
  then map equivalent MP4 and MOV metadata.
- Done when: nested chapters and default or forced track flags retain original identity and times,
  and a caller can inspect an attachment's name, type and declared size before reading its bytes.
- Related: std.video.047, app.scope.video.004

### std.video.052 — Preserve timed-text source ranges, roles and authored presentation

- Evidence: standalone WebVTT cues retain authored identifiers and literal timing-line settings,
  alongside cue-level voice annotations. Opt-in source inspection keeps each decoded WebVTT cue
  block with its original line number and internal separators. Voice-to-transcript ranges, parsed
  layout values and diagnostics for discarded records remain open. Matroska and standalone ASS/SSA
  dialogue retain normalized text. libass renders ASS script styles and overrides.
  [libass](https://github.com/libass/libass/blob/master/README.md)
- Next: keep a source-order view and source ranges for discarded cues, annotate WebVTT voice spans,
  and derive supported layout values from retained timing settings. Capture ASS style and event fields
  and define an optional renderer-facing presentation while preserving the plain-text cue API.
- Done when: standalone and embedded cues expose preserved fields, a supported style and
  placement fixture matches reference layout, and unavailable syntax has a source-linked diagnostic.
- Related: app.scope.subtitle.002, app.scope.subtitle.005, app.scope.video.008

### std.video.053 — Read embedded MP4 subtitles and bitmap subtitle tracks

- Evidence: Matroska exposes SRT and ASS/SSA-family text. The MP4 reader exposes no subtitle
  track, and bitmap subtitles cannot use `Subtitle.Track`'s string payload.
  [FFmpeg MOV demuxer](https://github.com/FFmpeg/FFmpeg/blob/master/libavformat/mov.c), [FFmpeg Matroska demuxer](https://github.com/FFmpeg/FFmpeg/blob/master/libavformat/matroskadec.c)
- Next: connect MP4 timed text (`tx3g` and `wvtt`) to the subtitle timeline. Specify an optional
  bounded bitmap presentation and validate one Matroska PGS track before adding DVB subtitles.
- Done when: independent text and bitmap fixtures expose the correct track, overlay content and
  time range after linear playback and a random seek, without decoding unrelated attachments.
- Related: std.video.051, std.video.052, app.scope.video.008

### std.video.054 — Open video from caller-owned byte streams

- Evidence: `Reader` offers a path or a fully resident memory slice. File-backed sound reopens
  its own path and memory-backed readers expose no sound. FFmpeg custom AVIO accepts independent
  caller read and seek callbacks.
  [FFmpeg AVIO implementation](https://github.com/FFmpeg/FFmpeg/blob/master/libavformat/aviobuf.c)
- Next: expose a bounded reader source with a seekability contract and independent sound cursors.
  Start with seekable inputs for archive entries and virtual files and report if a decoder
  requires capabilities the source lacks.
- Done when: the same MP4 opens for metadata, pictures and sound through file, memory and a
  caller source with matched timestamps, predictable ownership and no full-file copy.
- Related: std.video.002, std.video.047

### std.video.055 — Read fractional HEIF apertures and transformed grid tiles

- Evidence: native HEIF reads HEVC stills, grid and overlay items with whole-pixel apertures.
  Fractional apertures and transformed grid tiles remain open.
  [libheif container and codec features](https://github.com/strukturag/libheif/blob/master/README.md)
- Next: compare fractional clean-aperture and per-tile transforms against independent readers,
  preserving edge placement when assembling adjacent grid tiles.
- Done when: transformed and fractionally cropped grid fixtures render with documented sampling,
  bounds and orientation; existing whole-pixel fixtures preserve their pixels.
- Related: std.video.046, app.scope.viewers.009

### std.video.056 — Write HEVC-coded HEIF still images

- Evidence: the native writer offers JPEG or uncompressed items inside HEIF. libheif also
  configures HEVC encoding for HEIC.
  [libheif write examples](https://github.com/strukturag/libheif/blob/master/README.md)
- Next: define an explicit HEVC encode option with quality, pixel format and color declarations.
  Write one coded image and its decoder configuration before adding derived and alpha items.
- Done when: independently maintained readers open the encoded HEIF still with the requested
  dimensions and color information, and native decode meets a declared quality and size target.
- Related: std.video.046, app.scope.viewers.009
