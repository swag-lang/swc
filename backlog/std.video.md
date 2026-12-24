# Video Backlog

Open work on video codecs, container support, recording throughput, and bounded audio-window
lifetimes. `Video.IDecoder` and `Video.IEncoder` define the module's stream interfaces.

### std.video.001 — Reduce the remaining serial cost of H.264 decoding

- Evidence: one worker against single-threaded FFmpeg, in milliseconds of processor time a picture of
  one camera clip encoded with x264, planar output included here only: 1080p Baseline 5.0/3.6, Main
  8.8/5.8, High 8.3/6.1 and 4:4:4 13.8/8.7, and 4K High CABAC 35.3/27.0. Only 4K High is within
  the target. Its largest costs are `compensateChroma` 9 percent, `compensate` 8,
  `residualCabac` 11, the output copy 6.5, `copyPlane` 3.5, `deblockSamplesMb` 4 and `motionAt` 3.
  Callgrind's cache simulation of a
  13-picture 1080p extract counts 25.5 million first-level data misses, down from 31.5 million
  under a 1024-byte chrominance stride, with no change in time on a host whose first-level
  cache has twelve ways; `copyPlane` and chrominance interpolation hold the most read misses.
- Next: profile a different CABAC stage and the remaining Baseline motion work. Prioritize
  complete decode costs before sparse IDCT or specialized copies, which regressed end-to-end.
  Use one VCL slice per picture, one AVC lane, warm references and interleaved forward runs
  measuring the decoder thread and caller.
- Done when: serial decode is at most four-thirds of single-threaded FFmpeg on the same fixtures,
  with exact Baseline, Main, High and 4:4:4 planes and unchanged truncated-input handling.
- Related: std.video.013, std.compiler.012

### std.video.005 — Reduce the remaining serial cost of H.265 decoding

- Evidence: one worker against single-threaded FFmpeg, in milliseconds of processor time a picture,
  output copy included here only: camera Main10 4K 45.8/51.6, camera Main 4K 43.8/38.6, synthetic
  3840 × 2076 in Main10 70.8/76.4 and in Main 71.6/65.1. The camera clip has 28 Mbit/s at 60 pictures
  a second and no wavefronts. Four workers decode it in 12.3 ms a picture at real-time priority on a
  shared host with a load of 14, so 60 pictures a second hold for the decoder alone; perfect sharing
  gives 11. At normal priority the lanes run below other programs, and 22 to 26 ms were measured there.
  Remaining serial costs of the camera clip: copying the picture to `DeepFrame` 10 percent,
  `residualCoding` 11, whole-sample prediction in `interPredict` 10, reference prefetch 8, luma and
  chroma filters 10, `filterFlaggedEdge` 5.5, inverse transforms 4, block grids (`fillBlocks`,
  `storeMotion`, `markEdges`) 5. Vectors of 256 bits in the filters gained nothing measurable on 4K,
  where cache misses dominate. Prefetching 32 to 192 samples ahead gives the same time.
- Tried: eight lanes in place of six on four cores gain 1.5 to 4 percent of elapsed time at 4K for
  about 100 MB more. Huge pages for allocations of 4 MB or more, asked in `__hostPageCommit`, save
  2 percent. A non-temporal copy of a picture takes 3.4 ms against 4.4 for `rep movsb`, and Swag
  has no such store.
- Next: avoid the output copy, which the caller's thread pays: let `DeepFrame.hdrView` borrow the
  decoder's planes, whose padding needs an origin and a stride, until the picture is taken back.
  Then measure whole playback of a 60 to 100 Mbit/s HDR 4K film with the renderer on a quiet host,
  and significance contexts on motion, all-intra and wavefront clips.
- Done when: an HDR 4K film plays at 60 pictures a second on four cores, with exact conformance
  and reference planes.
- Related: std.video.001, std.video.009, std.compiler.012

### std.video.009 — Decode the H.265 screen content extension and separate colour planes

- Evidence: every JCT-VC stream of the common profiles and of the range extensions decodes, extended precision and
  sixteen-bit samples included. Prediction between pictures of thirteen bits or more has no known stream: its
  code was checked by forcing it on the eight to twelve-bit streams. Refused: the screen content extension
  (`Sps.read` and `Pps.read` of `hevc/sets.swg`), and separate colour planes, which neither HM nor FFmpeg decodes and no
  known stream uses. The 15 screen content streams are at
  `https://www.itu.int/wftp3/av-arch/jctvc-site/bitstream_exchange/draft_conformance/SCC/`, with the MD5 of their
  pictures in each archive: `Bipred_8by8_A_Qualcomm_2`, `Delta_QP_Chroma_QP_Offsets_A_Qualcomm_2`,
  `DPB_Loop_Filters_A_MediaTek_2`, `HT_A_SCC_Apple_2`, `HT_B_SCC_Apple_3`, `HT_C_SCC_Apple_3`,
  `IBF_Disabled_A_MediaTek_2`, `IBF_Disabled_B_MediaTek_2`, `MVRESIDC_A_MS_2`, `MVRESIDC_B_MS_2`, `MVRESIDC_C_MS_3`,
  `PPI_A_InterDigital_2`, `PPI_B_InterDigital_2`, `Slice_ACT_QP_Offsets_A_Qualcomm_2`,
  `Zero_and_One_Palette_Size_A_Canon_2`. The MD5 of `Slice_ACT` is that of an RGB file, and the one of `PPI_B` names
  the file `PPI_A`.
- Next: read the extension of both parameter sets and of the slice header, then add the parts one at a time. What each
  one meets in this decoder:
  - Palette (7.3.8.13, 8.4.4.2.7): the palette predictor is saved and restored with the contexts, for wavefront rows
    and for dependent segments (9.3.2.4), so `CabacState` of `picture.swg` has to carry it.
  - The current picture as a reference: it counts in `NumPicTotalCurr`, joins the lists as a long-term picture, and
    has no weight flags in the slice header. It is read before the loop filters, so `rowFiltering` must stay off, and
    `awaitReferencePictures` must not wait for it.
  - Adaptive colour transform (8.6.8): 4:4:4 only, one flag per transform unit, with its own quantizer offsets.
  - Integer motion vectors: `motion_vector_resolution_control_idc` and `use_integer_mv_flag`.
  - Any new array of the picture also goes in `prepareWavefrontWorker` and `detachWavefrontWorker`.
- Done when: the 15 streams match their digests, and a small one of each part is a fixture.
- Related: std.video.005

### std.video.013 — Reduce H.264 multi-slice scheduling waits

- Evidence: the six-slice 4K High CABAC camera fixture contains 48 pictures and two GOPs of 24.
  Score 42 pictures after six warm-up pictures with identical packed output and CPU affinity.
  Earlier banded parsing/reconstruction spent about half of both workers' samples waiting;
  one-slice timings cannot establish progress on this shape. A six-slice 4K High CABAC encoding of
  another camera clip, 48 pictures in two GOPs, now takes 9.9 ms a picture on four workers against
  10.3 for its one-slice encoding, and 32.4 ms of processor time against 32.7 with one worker, so no
  scheduling overhead shows there.
- Next: repeat the comparison on the original fixture, and close this entry if it agrees. Otherwise
  measure waits and cache misses across frame lanes. Publishing rows from serial raster
  reconstruction left the 4K median unchanged.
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

### std.video.039 — Narrow the MPEG-4 Part 2 gap to a bare libavcodec loop

- Evidence: five noisy 1080p I/P/B streams of 45 pictures, one thread, user time in milliseconds per
  picture, the lowest of many interleaved passes on a busy host. The loop sends packets held in memory to
  the libavcodec 63.24 of PyAV and discards the pictures; the command is FFmpeg 6.1.1.

  | Stream | Swag | libavcodec loop | `ffmpeg` command |
  | --- | --- | --- | --- |
  | H.263 quantiser, `-q:v 4` | 6.70 | 5.59 (1.20) | 7.31 (0.92) |
  | H.263 quantiser, `-q:v 12` | 2.37 | 1.55 (1.53) | 2.28 (1.04) |
  | MPEG quantiser, `-q:v 4` | 7.15 | 5.49 (1.30) | 8.07 (0.89) |
  | Quarter samples, `-q:v 6` | 3.76 | 2.86 (1.31) | 4.54 (0.83) |
  | Global motion, `-q:v 6` | 4.50 | 3.71 (1.21) | 4.83 (0.93) |

  The Swag time includes a copy of each picture into planes of the caller, which the loop does not make. It
  weighs most on the second stream, where copies take 16 percent of the samples and motion compensation 25.
- Next: hand a picture over without the copy, or show that it costs less than it seems, before touching the
  prediction again: its last pass took 8 percent of the instructions off the second stream and no time.
- Done when: the second stream is within 1.2 times the loop.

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

### std.video.045 — Write transform-coded AVIF

- Evidence: the AVIF writer codes palettes only: on two matched-fidelity photos, its compact output was
  about 2.3–2.5 times the size of libaom output, and it writes no alpha.
  [libavif converter and codec support](https://github.com/AOMediaCodec/libavif/blob/main/README.md)
- Known: the parts of the native decoder can serve an encoder that reconstructs what it codes:
  `predictIntra`, `addInverseTransform`, `addChromaFromLuma`, `FrameFilters`, `BlockGrid` and the default
  `SymbolTables` in `src/decode/av1/`. Those tables hold 32768 minus the cumulative frequency, the reverse of what
  `SymbolWriter` in `src/encode/avif/bits.swg` takes. Forward transforms, quantization, coefficient coding and the
  choice of blocks do not exist. The writer has one tile, 4096 samples a side and 8,912,896 pixels, so a picture of
  12 megapixels needs tiles and a higher level. `writeHeader` in `src/encode/heif/jpeg.swg` writes one item only:
  alpha needs a second one with `auxC` and an `auxl` reference.
- Next: write intra blocks with DCT and ADST, adaptive tables and a quality option, in 4:2:0 and 4:4:4, then choose
  partitions and modes by rate and distortion, then add tiles in parallel and the alpha item. Check every picture
  with libavif and dav1d, compare the size with libaom at equal PSNR, and time a photograph of 12 megapixels.
- Done when: RGB and RGBA photos round-trip through dav1d within codec tolerance at a size close to
  libaom.
- Related: std.pixel.image.036, app.scope.viewers.009

### std.video.049 — Complete MPEG-2 program streams and DVD playback

- Evidence: MPEG-1 and MPEG-2 pictures decode from program and transport streams, elementary
  streams, AVI, Matroska and ISO-BMFF, checked against FFmpeg. Two conformance streams,
  `tcela-6.bits` and `hhi_burst_422_short.bits`, match it too; the rest of ISO/IEC 13818-4 has not
  been decoded.
- Next: run the other conformance streams.
- Done when: the conformance streams match their references.

### std.video.050 — Check ProRes decoding against Apple-encoded material

- Evidence: the 422 and 4444 profiles decode from QuickTime and Matroska, checked bit for bit
  against FFmpeg on streams its own encoders and a random bitstream writer produced. The
  eight files of the FATE suite match FFmpeg as well; none is known to come from an Apple encoder. A field picture takes its macroblock rows from the rounded
  up half height, as FFmpeg does; for a bottom field that is one row too many when the height is one
  more than a multiple of 32, if an encoder counts the lines of that field alone.
- Next: decode redistributable Apple-encoded clips, progressive and interlaced, 4444 with alpha
  included. Read the field height rule in SMPTE RDD 36 before changing the row count.
- Done when: those clips match FFmpeg's planes, and an interlaced frame of height 33 follows RDD 36.

### std.video.051 — Find Matroska chapters stored behind the media without a seek table

- Evidence: a chapter list stored behind the media, which the seek table does not mention, is found by the
  background pass that indexes sound and text. A file with neither is not walked, so it lists no
  chapters, and an ordered edition of that kind plays in stored order.
  [FFmpeg Matroska demuxer](https://github.com/FFmpeg/FFmpeg/blob/master/libavformat/matroskadec.c)
- Next: walk the top-level elements behind the media in such a file too, on the background thread.
- Done when: a file with pictures alone and an unmentioned chapter list at its end lists its chapters.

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

- Evidence: the ruby placement and the images of TTML documents are left out, and so are Arabic and Hebrew
  teletext pages. The subpictures of a DVD program stream have
  the neutral palette of VobSub units, because their own lies in another file of the disc. MP4 subtitles
  are read sample by sample at open, which costs one round trip per cue across a network share.
  [FFmpeg MOV demuxer](https://github.com/FFmpeg/FFmpeg/blob/master/libavformat/mov.c), [FFmpeg Matroska demuxer](https://github.com/FFmpeg/FFmpeg/blob/master/libavformat/matroskadec.c)
- Next: read the samples of MP4 subtitles in blocks, then place ruby text and right-to-left pages.
- Done when: each kind above gives cues, or is described as a track without a decoder.
- Related: std.video.052, app.scope.video.008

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

### std.video.056 — Write HEVC-coded HEIF still images

- Evidence: the native writer offers JPEG or uncompressed items inside HEIF. libheif also
  configures HEVC encoding for HEIC.
  [libheif write examples](https://github.com/strukturag/libheif/blob/master/README.md)
- Next: define an explicit HEVC encode option with quality, pixel format and color declarations.
  Write one coded image and its decoder configuration before adding derived and alpha items.
- Known: the module has no HEVC encoder. The H.264 encoder codes another syntax, and nothing was tried yet. The
  scans, the CABAC contexts, the intra prediction and the inverse transforms are in `src/decode/hevc/`.
  Pillow with `pillow_heif` holds libheif with x265 and libde265, and FFmpeg reads the files too: compare size and
  PSNR with x265, and time a photograph of 12 megapixels.
- Done when: independently maintained readers open the encoded HEIF still with the requested
  dimensions and color information, and native decode meets a declared quality and size target.
- Related: app.scope.viewers.009

### std.video.058 — Decode the SI slices of the H.264 Extended profile

- Evidence: these slices are refused, and FFmpeg does not decode them. SP slices, primary and secondary, are decoded.
  The JVT archive is at `https://www.itu.int/wftp3/av-arch/jvt-site/draft_conformance/`. `AVCv1/SP1_BT_A.zip` and
  `AVCv1/sp2_bt_b.zip` hold P and SP slices with one I slice, and no SI slice. Neither has the first half of the
  archives of `AVCv1`, up to `CVMP_MOT_FRM_L31_B`, read for slice types 4 and 9. The archive has no folder of its own
  for the Extended profile.
- Next: read the slice types of the other archives of `AVCv1`. Without an SI slice there, one has to be written with
  JM. The Intra_4x4 prediction of an SI macroblock then goes through the transform of a secondary SP slice (section
  8.6.2).
- Done when: SI slices match official pictures.

### std.video.059 — Play every decodable sound of MP4 and QuickTime files

- Evidence: `std/audio` reads the boxes and the sound tracks (`src/file/mp4/`), for its own `.m4a` files too. Vorbis
  named `vorb` or `msVo` in a QuickTime entry has no known configuration and is refused, as are MACE and the other
  old QuickTime codecs. The `iTunSMPB` priming applies to sound files, not to films, and only without an edit list.
- Decision: uncompressed and ADPCM channels whose stated layout (`chan`, `chnl`, Core Audio `chan`) is outside WAVE
  order are put in WAVE order on every read (`src/file/reorderedframes.swg`). A layout that WAVE positions cannot
  express keeps its stored order, and `SoundFile.hasUnmappedLayout` reports it. An edit list is followed to the
  sample: FFmpeg starts HE-AAC 128 frames earlier for `sbr_edit_end.mp4`.
- Done when: a file with one of the refused codecs that people still have plays, or the codec is declined here.

### std.video.073 — Follow the sound groups that an MXF file states

- Evidence: `mxf/mxf.swg` joins the two mono tracks of a file that has exactly two, and lists every track apart in any
  other file. A file can state which tracks belong together: the multichannel audio labels of SMPTE ST 377-4 name the
  channels, and the soundfield groups they make. FATE `mxf/omneon_8.3.0.0_xdcam_startc_footer.mxf` has eight mono
  tracks without such labels.
- Next: read the audio channel and soundfield group label sets of the sound descriptors, and give the tracks of
  one group as one sound with its speaker mask, through `Audio.SoundFileEncoding.PcmPlanar`.
- Done when: a file whose labels group its mono tracks into stereo and 5.1 plays each group as one sound, and one
  without labels plays as today.
- Related: std.video.059

### std.video.074 — Open the last long recordings without indexing them whole

- Evidence: a file above 32 MiB opens on its first pictures (`src/decode/progressive.swg`), and a Flash Video or
  Material Exchange Format file that holds only sound opens on its beginning too. A transport or program stream that
  holds only sound is still indexed whole first: `holdsSoundAlone` of `mpegts/mpegts.swg` and `mpegps/mpegps.swg`
  answers false. While an MXF file is being indexed, `mxf/mxf.swg` reaches a time through the index tables only when
  each element holds one picture or one field. The others wait for the index: MPEG pictures wrapped as one clip or in
  pieces of any length, and simple and main profile VC-1 pictures of a clip.
- Next: let the program tables of a transport stream, and the streams found in the first window of a program stream,
  tell that no picture comes. Cut the clip-wrapped pictures of MXF with the offsets of the index table, as `splitClip`
  of `mxf/index.swg` does for VC-1.
- Done when: a long radio recording opens on its first window, and `decodeFrameNear` reaches the middle of a long
  clip-wrapped MXF file before its index is complete.

### std.video.075 — Play simple and main profile VC-1 clips of MXF without an index table

- Evidence: these pictures have no start codes, and SMPTE ST 2037 names nothing but the index table to find them in a
  clip (`splitClip` of `mxf/index.swg`). A clip without one is refused with that reason. The setup comes from
  `VC1InitializationMetadata`, which FFmpeg 6.1.1 does not read, and no recording of these profiles in MXF was at
  hand: the two fixtures `generated-mxf-wmv9` are synthetic.
- Next: find a recording by an independent writer, and compare its metadata and its index table with what is read.
- Done when: a recording by an independent writer plays, frame-wrapped or clip-wrapped, or no writer is found and the
  profiles are declared as covered by the standard alone.

### std.video.076 — Decode the H.264 conformance streams that no sweep had

- Evidence: `https://www.itu.int/wftp3/av-arch/jvt-site/draft_conformance/` serves streams that the FFmpeg test suite
  leaves out, some of them under another name only: about 9 in `AVCv1`, about 43 in `FRExt` (`alphaconformanceG`,
  `FREXT1_TANDBERG_A` to `FREXT3_TANDBERG_A`, `HCHP1_HHI_B` to `HCHP3_HHI_A`, `Hi422FR2` to `Hi422FR15`,
  `Hi422FREXT16` to `Hi422FREXT19`, `HVLCFI0`, `HVLCMFF0`, `HVLCPFF0`, `FREH10-1` and `FREH10-2` among them), and the
  folder `Professional_profiles`. None was decoded. An earlier comparison of `Hi422FR6_SONY_A` with its reference
  differed, and why is not known: its archive holds a stream of five 10-bit 4:2:2 intra pictures with CAVLC and a trace
  of 5 MB, `Hi422FR6_SONY_A.log`, but no pictures.
- Next: compare each stream with the `.yuv` of its archive. For `Hi422FR6_SONY_A`, find the first macroblock that
  leaves the trace. The server is slow: a download of the three folders takes hours.
- Done when: every stream matches its pictures, or its difference is explained here.
- Related: std.video.058
