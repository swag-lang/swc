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
- Related: std.video.013, compiler.codegen.005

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
  Those times predate in-place sample offsets, row-by-row filtering on a lone worker, inline
  significance runs and packed small transforms, which together take 14.7 percent of the
  instructions off a 1080p extract. What remains is spread over luma and chroma interpolation,
  luma edge filtering and neighbour availability.
- Next: remeasure the camera and synthetic 4K streams on a quiet host. Measure significance
  context selection on motion, all-intra and WPP clips. Keep interpolation at 128 bits
  unless a wider version beats the observed pack, unpack and shuffle bottleneck. Compare warmed
  forward runs and measure the threads doing decode work.
- Done when: serial Main10 decode costs at most four-thirds of FFmpeg on identical output and
  fixtures, with exact conformance and reference planes.
- Related: std.video.001, std.video.009, compiler.codegen.005

### std.video.009 — Decode the H.265 formats left outside the common range extensions

- Evidence: every JCT-VC conformance stream up to twelve bits that FFmpeg decodes gives the same
  pictures here. Refused: luma and chroma of different depths (`TSUNEQBD_A`), separate colour
  planes, extended precision and sixteen-bit samples, field pictures, and the screen content
  extension.
- Next: unequal depths need a second depth through prediction, both filters and the planar export;
  a field needs its own display pairing, as H.264 fields have. Settle the output contract of
  std.video.046 before adding sixteen-bit planes.
- Done when: redistributable fixtures match reference planes for each format added.
- Related: std.video.005, std.video.046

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

### std.video.015 — Reach 1080p60/4K60 capture throughput and narrow the H.264 rate gap to x264

- Evidence: at equal luma PSNR over six generated sources, x264 (Constrained Baseline, medium, one
  reference) still needs about 6 percent fewer bits than `H264.Encoder`, 17 percent fewer on
  scrolling screen content. One 1080p picture takes about 150 million instructions on scrolling
  screen content and 670 million on moving camera content, a quarter more than before
  partitions on the latter. No capture rate was measured on idle hardware. A codec-only slice
  benchmark favored eight slices, while a live two-screen run lost more slots under a different
  capture load.
- Next: measure concurrent capture and readback at 1080p60 and 4K60 with
  `Mp4.SoftwareRecording.peakVideoEncodeLatency` and `droppedFrameCount`, then choose the slice
  count. Profile whole-block transformed distances, coefficient weighing and Intra_4x4 scoring,
  the largest costs left, and compare slice waves. Reuse the motion search for exact QP 0.
  Rate control still overshoots by about 13 percent on a two-second clip its key picture
  dominates.
  `Mp4.trimSoftwareRecording` copies packets beside newly encoded ones and requires the exact
  AVC configuration of the encoder. CABAC and the 8×8 transform need a Main or High configuration,
  so trimming must first accept both the old and the new one.
- Done when: both capture rates produce playable files at useful bitrates in the native decoder
  and a reference player, with measured rate, latency and dropped frames. Consider a platform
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

### std.video.038 — Index additional Annex B parameter changes across seeks

- Evidence: H.264 streams whose sets change decode and seek, resolution changes included. H.265
  streams still have to keep their SPS and VPS, and only replace their PPS at an access point.
- Next: extend the H.265 index the way `h264/annexb.swg` lists every definition of a set with the
  first picture it applies to, and verify fresh and nonmonotone seeks on both sides, preserving
  the tested IDR/CRA/BLA, EOS and output-suppression behavior.
- Done when: new configuration changes preserve stable display numbering and bounded reference
  fixtures decode and seek exactly.

### std.video.039 — Reduce MPEG-4 Part 2 decode cost and check Xvid drift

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
  picture dominates.
  Quarter-sample motion, fields and partitions cost the streams that use none of them about two
  percent more instructions on `ffmpeg-mpeg4-motion-4k`, and are not themselves timed. FFmpeg
  decodes streams signed by Xvid with Xvid's own inverse transform; Swag keeps one transform for
  every stream, so a long group of such pictures may drift from what Xvid shows.
- Next: time the last two passes on whole streams on a quiet host. A predicted block that codes
  nothing still pays a call that saves five registers. Measure the fixtures' actual error
  against FFmpeg and tighten the stream test tolerances to it.
  Time quarter-sample and global motion against the libavcodec loop, and measure the drift on a long
  Xvid group before deciding whether its transform is worth carrying.
- Done when: the same inputs approach single-worker FFmpeg while maintaining conformance and
  measured sample-error bounds.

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

### std.video.045 — Write transform-coded AVIF and read its sequences

- Evidence: AVIF stills of the three AV1 profiles decode, with grids, overlays and alpha. The writer
  still codes palettes only: on two matched-fidelity photos, its compact output was about 2.3–2.5 times
  the size of libaom output, and it writes no alpha. Image sequences and PQ or HLG stills are refused.
  [libavif converter and codec support](https://github.com/AOMediaCodec/libavif/blob/main/README.md)
- Next: give the writer quantized transforms with an alpha item, then open `avis` tracks through the
  timed AV1 decoder. Confirm the reader with a real 3200 × 2133 High 4:4:4 photograph of 128-pixel
  superblocks; only synthetic pictures of that shape were compared.
  [Save In demo AVIF](https://github.com/gyng/save-in/blob/cb9b8a3a4e59b7f88bc24e735dc945481db1e4fd/docs/store/assets/demo-photo.avif)
- Done when: RGB and RGBA photos round-trip through dav1d within codec tolerance at a size close to
  libaom, and an image sequence plays.
- Related: std.video.046, std.pixel.image.036, app.scope.viewers.009

### std.video.046 — Preserve decoded precision and HDR color information

- Evidence: `PlanarFrame` stores 8-bit samples with a range and matrix. H.264 and
  H.265 decode higher precision internally and narrow it for the public frame. ProRes does the same with its 10 bits in
  4:2:2 and 12 bits in 4:4:4. `PlanarFrame` has no alpha plane either: the alpha of ProRes 4444
  reaches `Reader.decodeFrame` as 8-bit RGBA, and a player that draws planes shows the picture opaque.
  The HEIF path rejects PQ and HLG transfer characteristics on color items. The ISO-BMFF AVC reader
  exposes the initially declared range, primaries, transfer and matrix from the AVC sequence
  parameter set. FFmpeg publishes pixel format, primaries, transfer, matrix, range and coded side
  data in decoded frames.
  [FFmpeg frame contract](https://github.com/FFmpeg/FFmpeg/blob/master/libavutil/frame.h)
- Next: add a high-depth planar output with optional alpha alongside existing 8-bit decoded frames.
  Extend color declarations to each decoded frame and other codec/configuration sources. Carry
  chroma location, mastering and content-light metadata through MP4, Matroska and Annex B and define
  the conversion boundary with Pixel.
- Done when: 10-bit PQ and HLG clips retain reference samples and declared color metadata, and
  an SDR conversion matches a reference chart with documented defaults for unspecified values.
- Related: std.video.009, std.pixel.001, std.pixel.003, app.scope.video.007

### std.video.047 — Describe the tracks of every container before opening it

- Evidence: `Reader.readTracks` lists the tracks of ISO BMFF and Matroska files and says which ones
  play, and both open with their sound when no picture codec is supported. AVI, transport and program
  streams do not describe their tracks. The probe judges the codec and the setup the container
  keeps: a profile that the setup headers alone rule out is reported as playable. An unplayable
  track gives no reason beyond its codec identifier, and MP4 Vorbis has the `mp4a` of AAC.
  Swag Scope shows the sound of such a Matroska file, and still refuses such an MP4.
  [FFmpeg demuxing API](https://github.com/FFmpeg/FFmpeg/blob/master/libavformat/avformat.h)
- Next: let Swag Scope choose its viewer with `readTracks` for both containers. Then describe the
  tracks of the program that a transport stream reader selects.
- Done when: an MP4 with unsupported pictures plays its sound in Swag Scope with the reason, and
  transport streams list their sound and subtitle tracks with codec and language.
- Related: std.audio.025, app.scope.video.020

### std.video.048 — Complete MPEG transport stream tracks and seeks in long captures

- Evidence: a long capture shows its first picture from its first 8 MiB, and a background pass indexes
  the rest. A seek past the part already read waits for that pass, which on a network share costs
  the reading time of everything before the target. HE-AAC sound plays its AAC-LC core when the
  stream signals the extension implicitly, and is left out when it does so explicitly. TrueHD tracks
  that interleave AC-3, and AAC that FFmpeg stores as private data in `.m2ts`, are not offered. The
  second MPEG audio track of `xdcam8mp2-1s_small.ts` and of the program stream `t.mpg` is missing too. A
  program that changes its sequence parameters or picture track plays up to the change in a long
  file, and fails to open in a short one.
- Next: decode a picture near a wanted time from the clock references around it, before its rank is
  known. Then start a new decoder where the sequence parameters change.
- Done when: a capture of several gigabytes shows a picture near its end without a full read, and a
  recording that changes its sequence parameters plays through.
- Related: std.video.038, std.video.049, std.video.053, std.audio.022

### std.video.049 — Complete MPEG-2 program streams and DVD playback

- Evidence: MPEG-1 and MPEG-2 pictures decode from program and transport streams, elementary
  streams, AVI, Matroska and ISO-BMFF, checked against FFmpeg. Two conformance streams,
  `tcela-6.bits` and `hhi_burst_422_short.bits`, match it too; the rest of ISO/IEC 13818-4 has not
  been decoded. A stream that changes its picture dimensions fails. The interlaced frames state no
  field order to a consumer.
- Next: run the other conformance streams, then publish the field order with the frame.
- Done when: the conformance streams match their references, and a consumer
  weaves or separates the fields of an interlaced frame in the stated order.
- Related: std.video.048

### std.video.050 — Check ProRes decoding against Apple-encoded material

- Evidence: the 422 and 4444 profiles decode from QuickTime and Matroska, checked bit for bit
  against FFmpeg on streams its own encoders and a random bitstream writer produced. The
  eight files of the FATE suite match FFmpeg as well; none is known to come from an Apple encoder. A field picture takes its macroblock rows from the rounded
  up half height, as FFmpeg does; for a bottom field that is one row too many when the height is one
  more than a multiple of 32, if an encoder counts the lines of that field alone.
- Next: decode redistributable Apple-encoded clips, progressive and interlaced, 4444 with alpha
  included. Read the field height rule in SMPTE RDD 36 before changing the row count.
- Done when: those clips match FFmpeg's planes, and an interlaced frame of height 33 follows RDD 36.
- Related: std.video.046, std.video.047

### std.video.051 — Play Matroska editions and find late container lists

- Evidence: readers publish track descriptions, chapters and attachments. Ordered editions are listed
  in file order and not played, and a chapter that names another segment is left out. A chapter or
  attachment list behind the first cluster is found only through a seek table.
  [FFmpeg Matroska demuxer](https://github.com/FFmpeg/FFmpeg/blob/master/libavformat/matroskadec.c)
- Next: publish whether an edition is ordered, then map its chapters onto one presentation timeline.
- Done when: an ordered edition plays in its stated order or is flagged to callers, and a list stored
  after the media without a seek table is found once the background index has walked the file.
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

### std.video.053 — Read the remaining embedded subtitles

- Evidence: Matroska exposes SRT and ASS/SSA-family text, and PGS, VobSub and DVB pictures; MP4
  exposes `tx3g` and `wvtt`; transport streams expose DVB and Blu-ray PGS pictures. Matroska
  `S_TEXT/WEBVTT`, MP4 `stpp` and MP4 VobSub (`mp4s`) tracks, the subpictures of DVD program streams,
  closed captions and teletext are left out. No application draws the picture tracks yet. MP4 text
  is read sample by sample at open, which costs one round trip per cue across a network share.
  [FFmpeg MOV demuxer](https://github.com/FFmpeg/FFmpeg/blob/master/libavformat/mov.c), [FFmpeg Matroska demuxer](https://github.com/FFmpeg/FFmpeg/blob/master/libavformat/matroskadec.c)
- Next: draw `Subtitle.PictureTrack` cues in Swag Scope, then read `S_TEXT/WEBVTT` through the
  WebVTT cue path MP4 uses.
- Done when: a player shows the picture cues of a Matroska film after a random seek, and WebVTT
  tracks give the same cues from Matroska and MP4.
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
  Fractional apertures and transformed grid tiles remain open. The conformance file `C007.heic` is
  refused because its item does not hold one independently coded picture.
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

### std.video.058 — Cover the rest of the H.264 Baseline and Extended tools

- Evidence: `sp1_bt_a` and `sp2_bt_b` of the JVT suite are refused for their SP slices. Slice groups
  and separate colour planes are refused in interlaced streams, and raw macroblocks inside data
  partitions. FFmpeg decodes SP slices as P slices and reads no slice groups, so neither can serve as
  a reference. No official pictures were at hand for `FM1_BT_B`, `FM1_FT_E`, `FM2_SVA_B` and
  `FM2_SVA_C`, which decode without errors.
- Next: compare those four streams with the pictures of the JVT archives or of JM. Add the second
  transform of SP and SI slices once the same archives can check it.
- Done when: the four streams match official pictures, and SP and SI slices match them or stay
  refused with a stated reason.

### std.video.059 — Play every decodable sound of MP4 and QuickTime files

- Evidence: `mp4.swg` offers AAC-LC, AC-3 and MPEG audio only. The audio module also decodes Opus, FLAC,
  E-AC-3, DTS core, Vorbis, ALAC, QuickTime IMA ADPCM, WAVE ADPCM, G.711 and PCM of both byte orders,
  and `SoundFile.openPcmPacketStream` takes all the fixed-width ones. PCM tables have one entry per
  sample frame, and the 1,048,576-entry limit refuses them. QuickTime version 2 entries are refused.
- Next: replace the `isAac`, `isAc3` and `isMpegAudio` flags of `Track` by one encoding, and move sound
  entries to their own file. Read `Opus`/`dOps`, `fLaC`/`dfLa`, `ec-3`, `dtsc`, `alac`, `.mp3`, `ms` tags and
  esds types 0xA9 and 0xDD. Index PCM (`sowt`, `twos`, `in24`, `in32`, `fl32`, `fl64`, `lpcm`, `raw `, `ulaw`,
  `alaw`, `ipcm`, `fpcm`, with `enda` and `pcmC`) and `ima4` by chunk; `stsc` counts sample frames when
  the only `stts` duration is one. Split an E-AC-3 sample into its frames. Cut PCM chunks at the edit
  list, and take the Opus pre-skip from the edit list once. Report `isPlayable` from the decoder
  configuration, and leave out sound that cannot be indexed when the film has pictures.
- Decision: a PCM channel layout outside WAVE order needs a channel remap that the PCM stream lacks.
- Done when: classic and fragmented files of each format match FFmpeg, exactly for PCM and lossless,
  including tracks of more than 1,048,576 frames, `opus-timescale*.mp4`, and the sound files of the
  FATE `mov` folder; fixtures and refusals of truncated entries are committed.
- Related: std.video.047, std.audio.025, app.scope.video.020

### std.video.060 — Open the last refused or incomplete files of the FATE suite

- Evidence: a sweep of the FATE containers against FFmpeg 6.1 leaves these differences. `loewe.ts` gives
  5 H.265 pictures for 17, and `pmtchange.ts` loses pictures at its program change. `dovi-p5.mp4` and
  `dovi-p81.mp4` keep their parameter sets in the stream only. `mp4-init-nonkeyframe.mp4`,
  `multi-stsd-edits.mov`, `frag_overlap.mp4` and `prores_zlib.mkv` are refused or incomplete, and so is
  `V_UNCOMPRESSED` in Matroska. `frame_num_gap_wrap` gives 38 H.264 pictures for 25 and
  `reference-b-reorder` 21 for 20. AVI has no VP8, VP9 or AV1 packets. RealMedia files have a video
  decoder and no container. Also refused: `extradata-reload-multi-stsd.mov` and `thezerotheorem-cut.mp4`
  (sample-to-chunk table), `twofields_packet.mp4` (pixel-aspect box of zero), `mp4-with-mov-in24-ver.mp4`
  and `clip43qt3-hi.mov` (sample count limit), `faststart-4gb-overflow.mov`,
  `extended_atom_size_probe`, `demo.m4v` (MPEG-4 marker bit) and `test7_cut.mkv` ("element size exceeds its
  parent"). `crop-to-container-dims-canon.mov` shows 1,088 rows for 1,080. `1242-small.mkv` (AAC) and
  `RRSF49-short.webm` (Vorbis) play without their sound.
- Next: start with the parameter sets in the stream and the transport streams, which real recordings
  use. Share the packet classification of `ivf.swg` with AVI.
- Done when: each file matches FFmpeg, or its refusal states why it cannot be played.
- Related: std.video.047, std.video.051

### std.video.061 — Cut the pictures that an MP4 edit list removes

- Evidence: `mp4.swg` applies the edit list of a picture track only to HEIF picture tracks. For a film it
  moves the first picture to zero and shows every coded picture, while sound and subtitles follow
  their edits. `mov_neg_first_pts_discard.mov` of the FATE suite shows 30 pictures for 15,
  `mov_ibi_elst_starts_b.mov` one picture too many at the start, and `mov-2elist-elist1-ends-bframe.mov` and
  `mov_stream_shorter_than_movie.mov` ignore their later edits. Phones and editors trim a clip without
  coding it again by writing such a list, so the removed part becomes visible.
- Next: give film tracks the edits that `applyPictureEdits` gives HEIF tracks: decode from the preceding
  key picture and present only the pictures inside an edit, at their edited times.
- Done when: the four files show FFmpeg's pictures at its times, a seek to the first edited picture is
  exact, and `empty_edit_5s.mp4` still starts after its empty edit.
- Related: std.video.016, std.video.017, std.video.060

### std.video.062 — Keep playing after a damaged or missing picture

- Evidence: a decoder stops at the first error, so everything after it is lost. FFmpeg shows the damaged
  picture as well as it can and continues. This refuses or stops the `er-*.h264` streams,
  `tile_row_order_damaged.hevc`, `attachment631-small.mp4` ("predicted slice has no reference picture") and
  `H264_might_overflow.mkv` ("reorders a reference picture that does not exist") of the FATE suite.
  H.264 streams that start at a recovery point instead of an IDR picture (`bbc2.sample.h264`,
  `intra_refresh.h264`) are refused, although broadcasts are always joined there.
- Decision: whether `Reader` conceals an error by itself or reports it and lets the caller continue at the
  next key picture. Capture and editing need the report.
- Next: accept a recovery point as the start of an H.264 stream and as a seek target. Then resume at
  the next key picture after an error, and publish which pictures are missing.
- Done when: each file above plays to its end with the same pictures as FFmpeg outside the damaged
  ranges, and the caller can tell a damaged picture from a correct one.
- Related: std.video.048, std.video.060

### std.video.063 — Play VP8, VP9, AV1 and HEVC streams that change size

- Evidence: `frame_size_change.webm` (VP8) is refused at its first picture, because its dimensions differ
  from those of the track. `vp90-2-05-resize.ivf`, `av1-1-b8-03-sizeup.ivf`, `av1-1-b8-03-sizedown.ivf` and
  `paramchange_yuv420p_yuv420p10.hevc` decode, with pictures of another size than the track declares.
  They were not compared with a reference, because the comparison needs one size. Video calls
  recorded from a browser change size this way. `vp90-2-16-intra-only.webm` fails because it
  starts with an intra-only picture ("picture seek has no preceding key picture").
- Next: state in `Reader` whether a consumer receives the size of each picture or pictures scaled to the
  track, and compare the four decoded streams with FFmpeg at the coded size of each picture.
- Done when: the six streams play and seek with reference pictures, and Swag Scope draws a size change
  without distortion.
- Related: std.video.038, std.video.048, std.video.049

### std.video.064 — Choose which remaining video containers to read

- Evidence: "no video decoder matches the stream" refuses FLV, Ogg video, ASF (`.wmv`, `.asf`), MXF, RealMedia
  and NUT files, and raw AV1 streams in OBU or Annex B form. Many of these files hold streams the
  module already decodes: H.264 with AAC in FLV, VP8 in Ogg, MPEG-2 and ProRes in MXF, RealVideo in
  RealMedia, AV1 in OBU files.
- Decision: which containers are worth a reader. FLV (stream recordings) and MXF (cameras and broadcast)
  need no new decoder for their common content.
- Next: read FLV with H.264 and AAC, then raw AV1 OBU streams through the demuxing of `ivf.swg`.
- Done when: each container above has its own entry, a reader, or a refusal that names it.
- Related: std.video.047, std.video.060, std.video.065

### std.video.065 — Choose which remaining video codecs to decode

- Evidence: FATE streams in these codecs are refused, and none has a decoder in the module.
  - Professional: DNxHD and DNxHR, CineForm, DV and DVCPRO HD, HAP, Ut Video, uncompressed `v210` and
    `r210`, APV.
  - Internet and disc: VC-1 and Windows Media Video, MS-MPEG-4, Theora and VP3, VP6.
  - Recent: H.266 (VVC) and EVC.
  - Old QuickTime and AVI: Cinepak, Animation (`rle `), RPZA, SMC, Sorenson Video 1 and 3, Microsoft RLE,
    8BPS, Fraps.
- Decision: which ones to decode. DNxHD, DV and uncompressed `v210` are intra-only and still come out of
  cameras and editing software. VC-1 is on many Blu-ray discs. The last group matters for
  archives only.
- Next: decide the list, then give each chosen codec its own entry with a FATE fixture.
- Done when: every codec above has an entry, a decoder, or a refusal that names it.
- Related: std.video.050, std.video.064
