# Video Backlog

The module reads and writes video as a stream: a codec registered against `Video.IDecoder` and
`Video.IEncoder`, selected by extension, reading a `Core.ByteSource` and writing a `Core.ByteSink`.
It reads YUV4MPEG2, raw Motion JPEG and Motion JPEG in AVI or ISO-BMFF, H.264 and H.265 in
Annex B, ISO-BMFF or Matroska, and MPEG-4 Part 2 in AVI or Matroska. AVI also reads uncompressed
RGB555 16-bit under BI_RGB or BI_BITFIELDS, RGB565 16-bit with BI_BITFIELDS masks, and RGB
24-/32-bit frames; it exposes integer PCM tracks. ISO-BMFF sample-table
tracks expose AAC-LC, AC-3, and Layer III, and Matroska exposes AAC-LC, AC-3, E-AC-3, DTS Core, FLAC,
Layer III, Vorbis, and Opus. Encoded payloads stay in their source; readers retain container indexes, codec
reference pictures, and bounded picture and audio buffers.

Uncompressed AVI memory input converts 4K bitmap row bands in parallel. In two passes
with two verified Swag workers, elapsed time falls 14.1–28.9% for BGR24,
12.0–23.2% for odd bottom-up BGRA32, and 13.2–17.0% for RGB555. All 18 camera
pictures match FFmpeg 9.1 RGB24, with both readers opening the same memory input.
Confirmation medians are 3.28/5.50 ms for Swag/FFmpeg on BGR24, 2.27/13.03 ms on
BGRA32, and 3.85/17.39 ms on RGB555. The FFmpeg raw path uses about one CPU core
within the two-worker budget. File-backed output also matches byte for byte.

The H.264 reader reconstructs 8-bit 4:2:0 progressive transform-bypass pictures at luma
QP zero. CABAC and CAVLC fixtures in Annex B and MP4 match FFmpeg 9.1 and the source
NV12 exactly. Directional predictions were checked at luma 4×4, 8×8 and 16×16 and chroma 8×8.
The same 8-bit High 4:4:4 Predictive transform bypass covers monochrome, 4:2:2,
and jointly coded 4:4:4. Six CABAC Annex B and CAVLC MP4 controls preserve all
189,440 visible source samples against FFmpeg 9.1. The reader also preserves
neutral monochrome chroma and decoded planes across nonmonotone seeks.

The H.264 reader also accepts progressive 8-bit monochrome with CAVLC and CABAC.
The 51 × 35 fixtures cover weighted prediction, reordering and seeks in MP4 and
Annex B. Planar output supplies neutral half-width, half-height chroma. The 48
camera pictures in 1080p match all 149,299,200 output samples against FFmpeg 9.1.
On seven one-worker pairs, Swag produces the packed output in 11.82 ms CPU per
picture, against 8.65 for FFmpeg. Four ordinary colour clips remain sample-exact.

The remaining work covers codec and container breadth, decoding cost, and the lifecycle of
bounded sound windows.

Motion JPEG decoding in AVI uses Pixel's JPEG decoder. Its generic minimum-coded-unit walker accepts
4:2:0, 4:2:2, and 4:4:4. The AVI and MP4 writers select these layouts through their shared JPEG
chroma option. The default 4:4:4 produced identical bytes on 384 controlled JPEG packets.
The 4:2:0 and 4:2:2 paths replicate odd edges and preserve the original frame size.
See std.pixel.image.054 for the matched-quality comparison.

Writing Y4M frames directly into the caller's memory buffer avoids copying all three
planes. Sixteen 1080p and camera 4K checks across 4:1:1, 4:2:0, 4:2:2, and 4:4:4
produce identical Swag streams. Paired elapsed time improves by 25.0–34.7% in
1080p and 23.0–43.1% in 4K at one worker. Camera 4K RGB 4:4:4 takes 15.12 ms CPU
per picture, compared with 33.41 for FFmpeg 9.1 libswscale. The maximum difference
is one sample level. Four 4K file-backed controls write identical bytes.

At 4K, row bands also parallelize 4:4:4 conversion. With two available workers,
two nine-pair passes reduce elapsed time by 43.8–50.0% on RGB and 27.2–46.7%
on BGRA across the synthetic and camera inputs. The 4K outputs and serial 1080p
controls match the previous writer byte for byte. Camera RGB 4:4:4 takes 7.90–9.05
ms elapsed. The single-worker FFmpeg 9.1 libswscale reference takes 28.32–29.18
ms with a maximum per-sample difference of one level.

### std.video.044 — Reduce the remaining cost of VP8 inter prediction and reconstruction

- Evidence: on the 720p rotation stream with packed output and one worker, version 0
  takes 1.577 ms CPU per picture in Swag and 0.995 ms in FFmpeg 9.1. On version 3
  the in-bounds integral copy confirmation takes 0.688 ms in Swag. FFmpeg measures
  0.551 ms in the initial triplets. The four 180-picture controls match every plane.
- Landed: packed signed tap pairs halve the multiply count in fractional prediction.
  The 788 comparison pictures match FFmpeg 9.1 on all planes and timestamps, including
  invisible key and alternate-reference controls. Across 34 paired runs the version 0
  rotation uses 5.82–7.75% less CPU than two identical baseline legs. Its medians are
  1.35–1.36 ms per picture for Swag and 0.96–1.02 ms for FFmpeg with equal packed output.
  Version 1 improves 5.39–8.04% across 17 pairs. Camera and version 3 vary between passes.
- Landed: the normal vertical filter skips the stores when no active lane can change
  after rounding. All 788 planes and timestamps agree with FFmpeg 9.1. Across 34 paired runs
  the 720p version 0 rotation uses 3.00–5.20% less CPU than two identical baseline legs.
  The static clip improves 1.90–2.98%. Camera results depend on the comparison leg.
  CPU medians in the first rotation are 1.34 ms CPU per picture
  for Swag and 1.08 for FFmpeg with equal packed output.
  Keeping the range state local between empty residual blocks reduces version 0 CPU time
  on the static and camera clips. The first 17 rotations measure reductions of 5.36–6.60%
  and 1.37–6.88% against the two stock legs. Across 13 balanced brackets, the reductions
  after control correction are 13.87% and 15.86%. Rotation is within 1% in that pass.
  All 788 planes and timestamps agree with FFmpeg 9.1. The native tests also check
  exhausted coefficient refills and recovery at the next key picture.
- Evidence: a packed-output replay with Release compiler `e5e32c3bae` matches
  all 180 pictures of the 720p rotation stream. The medians of seven one-worker
  pairs are 1.31 ms CPU per picture for Swag and 1.15 for FFmpeg 9.1.
- Evidence: the `00c6722625` Release compiler and `fc9696fb86` library give
  1.33 ms CPU per picture on the same rotation fixture, versus 0.95 for
  FFmpeg 9.1. All 180 packed pictures remain exact.
- Evidence: direct six-line source reads for strictly vertical interpolation preserve all
  774 comparison pictures and timestamps, including the version 1 and 3 controls.
  Restricting the path to version 0 and 16 × 16 luma blocks changes paired CPU
  time by -2.65% on rotation, -0.21% on the static clip and +3.08% on camera
  across nine pairs. The identical-baseline controls change by -1.42%, +0.84%
  and -1.50%. The direct-read path stays outside the decoder.
- Evidence: the VP8 WebM suite adds a 640 × 360, twelve-frame synthetic
  two-GOP stream with hidden alternate-reference pictures. Swag and FFmpeg 9.1
  produce the same 4,147,200 YUV420p bytes and per-plane hashes for all frames
  and six seeks. The 14 focused Video Release tests pass. The fixture lacks
  usable Cues, so exact pixel checks open it from memory and build the index.
- Experiment: inlining the vertical filter is pixel-exact on the 12-frame VP8
  stream and grows `pixel.so` text by 12,272 bytes (0.15%). Two A/B/A triplets
  give -0.49% and +1.44%, against roughly 10% A/A variation; the signal is too
  small to retain.
- Experiment: capturing the three plane pointers once per decoded macroblock
  preserves all 12 YUV420p frames against FFmpeg 7.1.5. Seven A/B/A triplets
  put the paired median at +0.99% slower, with two gains and 2.66% median
  absolute A/A variation; reject the candidate.
- Experiment: packed right-border propagation copies the same four samples and
  preserves all 1,440 YUV420p frames against FFmpeg 7.1.5. Seven one-worker
  A/B/A triplets put the paired median at +0.35% slower, with three gains;
  median absolute A/A variation is 2.49% and one baseline pair drifts 13.07%.
  Reject this candidate as indistinguishable from noise.
- Next: measure the remaining vertical filter and picture preparation cost on camera and rotation.
- Done when: an end-to-end optimization reduces the measured version 0 gap while keeping
  the static and rotating controls byte-exact.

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

### std.video.041 — Reduce the remaining Y4M subsampled RGB conversion cost

- Evidence: on two workers, row bands reduce paired decode time by 9.8% for
  limited 1080p 4:2:0 and 12.3% for 4K. The medians are 1.17 and 5.68 ms per
  picture for Swag versus 1.01 and 5.16 ms for FFmpeg 9.1. Odd 4:2:0 and 4:4:4
  improve by 7.8% and 22.6%. All 104 RGB pictures match the prior reader.
  A 720p 4:2:2 control stays on the serial path and also matches.
- Evidence: adding signed remainders before rounding puts limited 1080p 4:2:0 at
  1.48–1.55 ms per picture and 720p 4:2:2 at 0.75–0.77 ms, against 1.20–1.28 and
  0.55–0.56 ms for libswscale. All 216 Swag pictures match the previous decoder.
  The odd full-range 4:2:0 fixture exposes a chroma placement difference.
- Evidence: subtracting the limited-range black level in byte lanes before widening
  preserves all 152 RGB pictures. Paired CPU time falls by 5.7–5.8% on the short
  and long 4K clips. Confirmation also measures a 6.0% gain on odd 4:2:0 and
  4.1% on 720p 4:2:2. The long 4K run has separate medians of 7.03 ms before,
  7.10 ms after, and 5.06 ms for FFmpeg 9.1 on one core.
- Landed: RGB reads from a memory source convert row bands directly from the frame bytes.
  The 64 pictures match the previous RGB on memory and file sources. At one worker, the
  camera 4K memory run uses 4.19 ms CPU per picture, 17.08% less across thirteen pairs
  with a +0.07% identical baseline control. The synthetic 4K and odd 4:4:4 memory cases
  improve 14.60% and 18.49%. With both readers opening the camera clip from a file, Swag
  uses 7.39 ms per picture and FFmpeg 9.1 libswscale 5.40 ms, with a maximum RGB difference
  of three levels. A two-worker memory decode also matches the previous RGB.
  When both readers consume the same bytes from memory and produce reusable RGB24
  at one worker, seven pairs give CPU medians of 4.67 versus 5.77 ms on the 4K camera
  clip, 4.92 versus 5.01 ms on the 4K test pattern, and 1.02 versus 0.92 ms at 1080p
  for Swag and FFmpeg 9.1 respectively. The maximum RGB difference is three levels.
- Evidence: isolating Cb and Cr edges gives the same positions at 8 × 6 for 4:2:0 JPEG,
  MPEG-2 and PAL-DV. At 9 × 7, Swag and FFmpeg agree on JPEG. FFmpeg moves the Cb edge one
  pixel earlier on MPEG-2 and PAL-DV and the Cr edge one row earlier on PAL-DV.
- Next: profile packed RGB stores and file input separately, and decide how to preserve
  the explicit odd-sized chroma siting in RGB output.
- Done when: the 4:2:0 and 4:2:2 conversion narrows the measured gap and existing RGB pictures
  match byte for byte or an explicit chroma-siting decision explains every changed fixture.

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

- Evidence: one-slice 1080p Baseline takes 2.50× the time of native single-threaded FFmpeg
  9.1. High takes 1.67×. The Baseline profile attributes about a fifth of samples to CAVLC
  residuals and VLC lookup. A coefficient mask cuts paired time by 19.0% on the textured Baseline fixture, which still takes 2.28× the
  FFmpeg time. High's CABAC residual loop remains the largest sampled kernel.
- Evidence: a packed-output comparison with Release compiler `e5e32c3bae` keeps
  all 240 displayed pictures exact. Across seven one-worker pairs, Swag and
  FFmpeg 9.1 take 5.44 and 2.54 ms CPU per 1080p Baseline picture and 8.21 and
  5.07 ms per 1080p High picture.
- Experiment: a 64-bit significance map replaces the local CABAC coefficient
  index array. Seven exclusive one-worker triplets on six-slice H.264 High
  fractal 4K preserve all 36 packed frames exactly. Candidate CPU changes
  by −0.07% after triplet normalization, while the independent A/A control
  varies by −1.43%. The candidate has no distinct speed gain and stays out
  of production.
- Evidence: a Release replay of the current source on one worker matches
  FFmpeg 9.1 on 240 packed 1080p pictures. Seven pairs measure 4.48 and
  2.11 ms CPU per Baseline picture and 8.05 and 4.72 ms on High for
  Swag and FFmpeg.
- Experiment: caching the four neighbor-availability values in an H.264
  macroblock reconstruction helper preserves 84 camera and fractal pictures
  exactly against FFmpeg and the baseline. Seven isolated triplets show CPU
  slowdowns of 2.74% on the 4K camera and 6.71% on the fractal. Keep the
  candidate out of production.
- Experiment: an IDCT reassociation, a DC-only fast path and two deblocking
  bypasses preserve the 84-picture camera/fractal set but show no repeatable
  gain against A/A; continue with a different profiled kernel.
- Experiment: replacing the 32-bit leading-zero loop and batching CAVLC trailing
  signs preserve 120 Baseline and 120 High frames against FFmpeg 7.1.5. Seven
  one-worker triplets put their paired medians at -1.89% and -2.04%, with only
  four gains in seven for each; A/A variation is of the same size. A
  `run_before == 0` shortcut is also exact, but is 0.90% slower at the median
  and wins only three of seven triplets. Keep all three out of production.
- Experiment: a direct whole-sample copy path in H.264 motion compensation
  preserves all 120 Baseline and 120 High frames against Swag and FFmpeg 7.1.5.
  On seven Baseline A/B/A triplets the candidate is slower in every triplet,
  with +1.67% median and +2.67% geometric paired deltas against 2.02% median
  absolute A/A variation. Reject it.
- Experiment: packing range-LPS and MPS/LPS context transitions into one
  512-entry CABAC lookup preserves all 120 High pictures against Swag and
  FFmpeg 7.1.5. Seven one-worker triplets on Release compiler `4fc25b` put the
  candidate at +3.66% median CPU time, slower in six of seven; median absolute
  A/A variation is 4.39%. Reject the larger, slower table.
- Experiment: packing CABAC coefficient-level contexts and node transitions
  into one 8-entry table preserves 120 High pictures exactly against the
  baseline and FFmpeg 7.1.5. On Release compiler `ba10a24b`, seven one-worker
  A/B/A triplets give a -6.52% median candidate change, with six wins; however,
  median absolute A/A drift is 11.10% (range -17.3% to +25.9%). The apparent
  improvement is below the run noise, so reject this candidate.
- Experiment: packing the 8×8 CABAC significance and last-context indexes
  into one u16 per scan position preserves all 120 High pictures exactly
  against the baseline and FFmpeg 7.1.5. On Release compiler `ec60a15a`, seven
  one-worker A/B/A triplets put the candidate 0.28% slower at the median, with
  three wins; median absolute A/A drift is 9.13% (range -28.0% to +22.5%).
  Reject this candidate as indistinguishable from noise.
- Experiment: retaining CABAC `position` in a local during payload refill
  preserves all 120 High and Baseline pictures and the same truncated Annex-B
  failures as the baseline. Seven one-worker High A/B/A triplets show the
  candidate 1.37% faster at the median with five wins, but median absolute
  A/A drift is 2.95% and ranges up to 41.14%. Reject this candidate because
  its signal does not exceed run noise.
- Experiment: returning a CAVLC coefficient-position mask to skip block clears
  and nonzero scans preserves 120 Baseline and 120 High pictures exactly against
  Swag and FFmpeg 7.1.5. Seven one-worker triplets on Baseline texture verify
  all 21 packed outputs, but the candidate is 1.27% slower at the median with
  three wins; median absolute A/A drift is 11.57% (range −25.50% to +36.20%).
  Reject it as indistinguishable from noise.
- Experiment: computing bidirectional chroma motion geometry once for Cb and Cr
  preserves all 120 Baseline and 120 High pictures against the baseline and
  FFmpeg 7.1.5. The High path accounts for 2.9% of sampled time; seven long
  A/B/A triplets show a 2.25% median speedup with six wins, below 6.09% median
  absolute A/A drift. Keep it out of production.
- Evidence: a Release 1186 replay with identical packed 8-bit output puts Swag and
  FFmpeg 9.1 at 4.52 and 2.28 ms CPU per 1080p Baseline picture and 7.35 and 4.56 ms
  on 1080p High. The 960 × 540 textured Baseline uses 3.80 and 1.86 ms. Each uses
  one worker and 114 timed pictures after six warm-up pictures.
- Experiment: fusing narrow diagonal quarter-sample interpolation and moving blended
  chroma motion compensation out of the unweighted path preserve 368 pictures exactly
  against FFmpeg 9.1. Seven same-module brackets with three samples each put the chroma
  outline at +0.81%, −4.09%, and −2.82% CPU on 1080p Baseline, textured Baseline,
  and High, within median absolute A/A drift of 11.05%, 4.42%, and 8.94%.
  The diagonal candidate also stays within its controls. Keep both out of production.
- Experiment: initializing each H.264 entropy neighbor only once removes redundant
  stores while preserving 296 pictures against FFmpeg 9.1. Five brackets put the
  candidate at −2.35% CPU on 1080p Baseline and +2.56% on six-slice 4K camera,
  against 6.61% and 2.62% median absolute A/A drift. The gain is not repeatable.
- Experiment: skipping entropy neighbor slice ID loads in the slice that starts
  at macroblock zero preserves 296 FFmpeg-exact pictures and passes all 49 focused
  native Release cases. It grows `resolveNeighbors` from 632 to 716 bytes and
  uses 11.03% more CPU on 1080p Baseline against 5.71% median absolute control
  drift. Reject the extra branches.
- Experiment: rounded signed Q15 multiplication changes the eight-lane half-pel
  add and shift into one `vpmulhrsw` at nine sites, at the same function sizes.
  The 128-bit and 256-bit intrinsic prototypes pass native and language tests.
  With the same Release 1186 compiler and 110 timed frames per sample, the High
  branch is 1.84% faster across seven brackets and textured Baseline is 0.02%
  slower across five. Median absolute control variation is 2.70% and 3.21%.
  All 240 pictures match FFmpeg 9.1. The apparent High gain stays within repeat-run
  variation. The half-pel consumer remains experimental.
- Experiment: replacing the two CABAC refill byte reads with an endian-correct
  16-bit load preserves all 120 High pictures against the baseline and FFmpeg
  7.1.5. Seven one-worker A/B/A triplets put the candidate 0.07% slower at the
  median with three wins; median absolute A/A drift is 5.90%. Reject the change.
- Experiment: copying H.264 prediction rows in pairs preserves 120 Baseline and
  120 High pictures exactly against the baseline and FFmpeg 7.1.5. The High
  profile attributes 5.5% of samples to `copyPlane`; seven triplets put the
  candidate 8.32% slower at the median with two wins, while median absolute
  A/A drift is 33.62%. The larger generated loop body and noisy result do not
  justify retaining it.
- Landed: `Slice.prepareMb` relies on `Array.resize` to zero newly grown
  4:2:0 residual entries and skips their duplicate `Memory.clear`; reused
  scratch residuals are still cleared, and 4:2:2/4:4:4 paths are unchanged.
  The focused Release H.264 intra test passes, and all 84 camera/fractal 4K
  pictures match baseline and FFmpeg exactly. Thirteen one-worker pairs reduce
  paired CPU by 3.33% on camera and 2.06% on fractal; same-binary controls
  vary by +0.99% and −0.68%. Swag/FFmpeg medians are 49.07/25.94 ms per
  camera picture and 47.71/24.84 ms per fractal picture.
- Experiment: a packed CAVLC level lookup returns the signed level, bit count and next
  suffix width together. It preserves 376 pictures against FFmpeg 9.1 and passes the
  32 focused Release tests. The 11-bracket confirmation changes CPU time by −2.96%
  on Baseline 1080p, −0.14% on textured Baseline and +2.51% on High CABAC. Median
  absolute A/A drift is 3.70%, 1.79% and 3.05%. The initial gain on both Baseline clips
  does not reproduce, so the lookup stays out of production.
- Experiment: reusing chroma deblocking quantizers or avoiding neighbor reads above the
  low-QP threshold preserves 394 pictures against FFmpeg 9.1. The camera 4K control
  changes by +4.16% and +3.06% paired CPU with 6.90% A/A drift. The 1080p controls
  also stay within their drift. Keep the variants outside production.
- Landed: 4:2:0 and 4:2:2 chroma plane prediction generates eight samples at a
  time with signed word gradients and a saturating byte store. In five one-worker
  Release brackets, the two chroma-plane gradient controls use 11.03% and 17.98%
  less CPU against 1.12% and 3.84% A/A drift. Swag/FFmpeg 9.1 take 0.789/0.548 and
  0.912/0.807 ms per picture. Natural High 1080p, Baseline and the 4K camera stay
  within the repeat-run controls. All 490 packed pictures match FFmpeg, and the
  integrated native Release build passes 78 H.264 and VP9 tests.
- Landed: the CAVLC level reader consumes common prefixes and suffixes from
  one lookahead and advances the cursor once. The existing extended-code path
  handles the other prefixes. All 133,056 native level-state comparisons and
  388 packed FFmpeg 9.1 pictures agree, including truncated input, Baseline,
  High, and CAVLC 4:2:2 and 4:4:4. In seven one-worker Release brackets,
  Baseline 1080p uses 5.69% less CPU and 6.16% less elapsed time against 3.28%
  and 3.16% A/A drift. Swag and FFmpeg 9.1 use 3.802 and 2.043 ms CPU per
  picture. The two Baseline clips together use 2.99% less CPU against 1.90%
  A/A drift. The textured Baseline and High CABAC results stay within their
  individual controls.
- Landed: an explicit table that gives every reference its identity weight uses
  direct single-reference prediction. Two five-bracket High 1080p Release
  runs use 5.52% and 5.95% less CPU, with nine paired wins out of ten. A/A
  drift is 3.08% and 8.44%. The first run measures 6.486/4.530 ms CPU per
  picture for Swag/FFmpeg 9.1. The camera 4K and genuine mixed-chroma 4:2:2
  fade show no repeatable slowdown. All 830 packed pictures agree, with
  explicit and implicit bidirectional weighting and reused tables covered.
  The current integration uses 1.44% less CPU in seven High brackets,
  with six wins and 3.86% A/A drift. Swag and FFmpeg 9.1 take
  6.637 and 4.674 ms CPU per picture on this run.
- Landed: the CAVLC residual reader keeps its bit position in a local and writes it back once
  per block, reads the trailing-one signs from one lookahead, and `BitReader.ue` decodes a
  code of up to 49 bits from one word. On a 60-picture 1080p Baseline clip under callgrind
  with Release 1186 on Linux, instructions fall from 8.781 to 8.442 billion (3.9%) with the
  same planes; High CABAC is unchanged. One-core time is about 16 ms per picture against
  10.4 ms for FFmpeg 6.1, and the remaining profile is flat: CAVLC residuals 12%, edge
  strengths 5%, deblocking 4%, chroma interpolation 4%.
- Landed: a single-slice picture decoded beside other pictures publishes its metadata row
  by row and a B slice waits for the co-located row it reads, as multi-slice pictures did;
  the stream runs two frame lanes more than the job workers. Before, three lanes on four
  cores were busy half the time on a stream with three B pictures between P pictures,
  because each B picture waited for the whole P picture after it. On four cores with
  Release 1186 on Linux, 1080p High goes from 15.6 to about 6.0 ms per picture, Main CAVLC
  with B pictures from 12.5 to 5.5, Baseline from 8.3 to 4.6 and High without B pictures
  from 12.1 to 7.9, with the same planes. FFmpeg 6.1 with its default threads takes about
  5.3, 4.4, 3.7 and 6.6 ms on the same clips.
- Landed: a two-processor host, whose pool holds one job worker, runs four frame lanes for
  H.264 and H.265 instead of one. On two processors with Release 1186 on Linux, 1080p High
  goes from 16.4 to 8.8 ms per picture, Baseline from 14.9 to 8.3 and H.265 Main from 34.8
  to 20.0, with the same planes. A larger host capped to one job worker keeps one lane.
- Landed: a macroblock publishes how finely its motion regions cut it, and an inner edge
  whose two sides lie in one region takes its strengths from the coded flags alone; a
  partition four or two blocks wide stores its grid rows with packed writes. With Release
  1186 on Linux, one-lane instructions fall 5.6% on 1080p Baseline and 1.8% on High with
  the same planes; the strength pass falls from 715 to 306 million instructions.
- Measurement: this host has no hardware counters and its timings drift by 5 to 10%, so
  compare `valgrind --tool=callgrind --dump-instr=yes` instruction counts per function, and
  confirm with the minimum of five interleaved runs. The decoder runs near 10 instructions
  per nanosecond there, so a count that falls shows on the clock, except in CABAC.
- Next: profile Baseline motion compensation and a different High CABAC stage outside the IDCT.
  A sparse scan-0–3 IDCT covers 99.284% of 8×8 blocks and is 27% faster in isolation, but its
  bit-packed dispatch is 3.6% slower end to end. Do not retain it. A non-initializing residual
  append also needs a parse-error and resolution-reuse initialization contract before it is safe.
  Keep decoded planes byte-exact across the Baseline, Main, High and 4:4:4 corpus.
- Measurement: use one VCL slice per picture, one AVC lane, warm references, decode forward, and
  interleave identical input against single-threaded FFmpeg. Measure the decoding thread and caller;
  whole-process cycles include unrelated workers. Multi-slice scheduling belongs to std.video.013.
- Constraints: preserve truncated-input checks and clear residual blocks that intra
  reconstruction can read without entropy parsing. The strong vertical chroma vector path
  belongs to std.video.018.
- Done when: serial decode costs at most four-thirds of the selected single-threaded FFmpeg
  reference on the same fixture and machine, with unchanged decoded planes.
- Related: std.video.013, compiler.codegen.005, std.video.018.

### std.video.005 — Reduce the measured serial cost of H.265 decoding

- Evidence: on 3840×2076 Main10, bulk pixel-plane initialization lowers paired serial time
  by 5.1%. The medians are 52.60 ms per picture at one lane for Swag and 29.06 ms for
  FFmpeg 9.1. The previous four-lane run puts Swag at 3.09× FFmpeg time. Residual coding
  still accounts for about 21% of sampled time. The Main and Main10 conformance digests
  and container reference planes remain the correctness boundary.
  Precomputed significance contexts and the SIMD inverse 4 × 4 sine transform also reduce
  the cost of HEIF stills. On the iPhone 13 grid with 48 tiles, decoding to upright 4032 × 3024
  RGB8 takes 448 ms CPU for Swag and 512 ms for libheif 1.23.2 with libde265 1.1.3. The
  Linux Release test pins one core and uses bilinear chroma interpolation in both decoders.
  Swag preserves the RGB8 checksum on all five tested stills at one and four participants.
  [iPhone 13 fixture](https://github.com/mmgreiner/heif-image)
- Evidence: a Release 1186 replay with equal packed 8-bit output puts Swag and
  FFmpeg 9.1 at 40.29 and 31.43 ms CPU per camera Main10 4K picture, and 48.49
  and 28.45 ms on synthetic Main10 3840 × 2076. Both use one worker.
- Landed: HEVC planar 8-bit output lets the unsigned narrowing pack clamp the
  rounded high-bit-depth samples. This removes two `vpminuw` instructions per
  16 outputs and preserves all 264 compared pictures. In 21 in-process CPU
  triplets the cached 1918 × 96 plane improves 8.30% with 21 wins, against 7.34%
  median absolute A/A drift. The 3838 × 2160 plane changes by −1.45% against
  4.65% A/A drift. The camera and synthetic 4K file decodes also stay within
  their end-to-end controls.
- Landed: the 16 by 16 and 32 by 32 inverse DCTs pack the first-pass results into
  their signed 16-bit range and halve the intermediate buffer from 4 KiB to 2 KiB.
  Four sparse and dense kernel cases use 5.99–15.99% less process CPU in 20
  brackets each, with 1.35–2.47% median absolute A/A drift. All 312 pictures match
  FFmpeg 9.1 and 153 focused native tests pass. Whole-decode CPU changes on
  monochrome Main10, all-intra Main12, and Main10 camera 4K are −0.34%, −2.11%,
  and +2.33%, within their respective A/A controls.
- Landed: reconstruction packs residual samples to signed 16-bit lanes,
  adds them with saturation, and clamps to the picture depth. The 8 by 8,
  16 by 16, and 32 by 32 reconstruction probes use 11.17%, 17.44%, and 27.27%
  less CPU with 5.73%, 7.01%, and 1.37% A/A drift. The combined build with
  packed DCT intermediates passes 153 native tests and matches 312 FFmpeg
  pictures exactly. Whole-decode CPU changes on camera Main10, all-intra
  Main12, and synthetic Main10 are +0.91%, −4.09%, and −1.15%, within A/A.
- Landed: when the last significant coefficient is at (0, 0), HEVC reads its
  level and sign directly and publishes the single row and column bits. All
  49,152 parser states agree, including refill and overrun, and the 312 FFmpeg
  pictures and 153 native tests pass. The DC parser uses 29.48% less CPU in 21
  winning brackets with 3.41% A/A drift. The AC guard stays within its controls.
  Whole camera 4K CPU changes by −8.88% in seven brackets with four wins and
  5.95% A/A drift. Synthetic 4K and WPP changes stay within their controls.
- Experiment: fixed reduction shifts, unsigned indexing and a four-output, two-load
  luma interpolation preserve all 264 tested pictures against FFmpeg 9.1, including
  Main 8, Main 10, Main 12 and a monochrome control. Neither fixture establishes
  an end-to-end speedup beyond A/A drift, which is 7.11% and 15.61% on the two
  4K clips. Keep the variants out of production.
- Experiment: keeping 16-output luma accumulators in YMM registers, packing the even and
  odd lanes directly, and sharing row-pair loads between vertical outputs each preserve
  all 264 compared pictures against FFmpeg 9.1. In seven triplets per 4K clip, the final
  register tail changes paired CPU time by +0.86% on camera and +1.82% on synthetic.
  The packed tail changes it by +1.95% and +2.31%. The adjacent vertical outputs change
  it by −0.99% and +1.46%. These paths stay outside production. In the same comparison
  Swag and FFmpeg use 37.92 and 28.78 ms CPU per camera picture, and 43.99 and 29.11 ms
  on the synthetic Main10 picture.
- Experiment: paired one-axis vertical luma rows improve the kernel by 21.16–27.08%,
  rolling chroma by 9.53–28.50%, and wide whole-sample copies by 14.14% and 24.75%
  at widths 32 and 64. Each variant preserves 264 pictures against FFmpeg 9.1 and passes
  153 focused Release tests. The camera 4K CPU changes are +8.54%, +8.06% and −0.57%,
  against 3.64% median absolute A/A drift. Synthetic 4K changes are −5.51%, +1.82% and
  +1.68%, against 5.22% A/A drift. Keep the variants outside production. Swag and FFmpeg
  use 38.80 and 27.59 ms CPU per camera picture, and 44.36 and 27.87 ms per synthetic picture.
- Experiment: single-substream HEVC slices can reuse the first unescaped payload and
  hand ownership to the frame worker. The 154 focused Release tests pass, and 216 Main10,
  Main12 and WPP pictures match FFmpeg 9.1 with packed output. In seven A/B/A triplets the
  camera and synthetic 4K CPU changes are −2.72% and +1.21%, with 11.98% and 4.76% median
  absolute A/A drift. The WPP control, which keeps the second unescape pass, improves in only
  four of seven triplets. The reuse path stays outside production. Swag and FFmpeg use
  41.37 and 30.83 ms CPU per camera picture and 43.49 and 26.74 ms per synthetic picture.
- Experiment: a SIMD mask detects complete emulation-prevention triplets in the shared NAL
  reader and avoids zeroing the destination before copying. The isolated unescape stage uses
  28.25–42.36% less CPU on three real packet corpora. All 368 H.264 and 282 H.265 pictures
  match FFmpeg 9.1, and 161 focused native tests pass. On pre-ABI Release 1186, seven paired
  brackets change whole-decode CPU by +0.84% on AVC Baseline texture, +0.61% on AVC High,
  and −7.16%, +1.48%, and −1.41% on Main10 camera 4K, synthetic 4K, and Main WPP.
  All results fall within their A/A controls, which vary by 4.43–17.37%.
- Experiment: scanning 16 edge flags at a time skips unmarked positions in HEVC deblocking.
  All 282 pictures match FFmpeg 9.1. The same three HEVC comparisons change CPU by
  −4.68%, −1.50%, and −3.99%, within their respective A/A controls. Keep both SIMD
  prototypes outside production pending a repeatable gain on the current compiler.
- Experiment: decoding groups of five to sixteen CABAC bypass bins by a reciprocal
  quotient instead of one comparison per bin preserves 264 exact FFmpeg 9.1 pictures.
  A 1.32 million-state native proof covers refill and overrun. In seven whole-decode
  brackets the refill-capable variant changes CPU time by −5.53% on camera 4K,
  +3.00% on synthetic 4K and −2.92% on Main WPP. A/A drift is 3.38%, 5.12% and
  5.04%, and the synthetic clip improves in only one bracket. Measure the effect of
  outlining the grouped refill before landing this path.
- Experiment: hoisting a shared significance-context base preserves decoded
  samples against FFmpeg 7.1.5 on synthetic intra and motion streams, but seven
  isolated triplets measure only -0.55% and -0.96% paired median changes. Four
  of seven runs improve in each case, within roughly 6% A/A variation; reject
  the candidate.
- Experiment: reusing the HEVC coded-subblock neighbor pattern preserves all
  32 intra and I/P/B+WPP pictures against FFmpeg 7.1.5. Seven A/B/A triplets
  measure -6.42% median intra and -1.56% median motion changes, but A/A median
  absolute variation is 15.35% and 6.13%; two motion candidates are +88% outliers.
  Reject this candidate as too noisy to establish a gain.
- Experiment: skipping coefficient-payload clears for 16×16 and 32×32 normal DCTs
  preserves all 25 Main/Main10/Annex-B reference cases. Seven one-worker triplets
  on Release compiler `16e74cfb` put the candidate at +0.83% slower for intra and
  +1.90% slower for motion, with four and five gains respectively. Median absolute
  A/A variation is 2.52% for intra and 11.15% for motion. Reject this candidate.
- Experiment: skipping `substituteReference` scans when the corner, top and left
  HEVC intra references are all available preserves all 25 Main/Main10/Annex-B
  reference cases. Seven one-worker A/B/A triplets on Release compiler
  `ba10a24b` show a 1.13% intra slowdown (two wins) and an effectively neutral
  motion result (0.01% faster, four wins); median absolute A/A variation is
  3.99% and 5.05%. No gain is established, so reject this candidate.
- Landed: signed SIMD angular prediction for 12-bit samples matches all
  298,598,400 native samples across the all-intra and I/P/B camera clips.
  In 18 single-worker triplets, paired CPU time drops by 9.70% on all-intra.
  The identical binary control varies by +4.24%. The matched packed 8-bit
  comparison takes 18.28 ms CPU per picture for Swag and 20.62 ms for FFmpeg 9.1.
  The 8-bit and 10-bit controls remain within their observed run dispersion.
- Evidence: seven one-worker pairs with Release compiler `e5e32c3bae` and the
  same packed 8-bit output give Swag and FFmpeg 9.1 medians of 60.93 and
  32.55 ms CPU per Main10 4K picture, 22.02 and 22.47 ms on Main12 1080p
  all-intra, and 11.32 and 14.60 ms on Main12 1080p monochrome. The 114
  pictures match, including neutral chroma for the monochrome comparison.
- Evidence: a one-worker replay without other benchmark load on the camera
  clip upscaled to 4K and encoded as Main10 gives 41.10 ms CPU per picture
  for Swag and 29.24 ms for FFmpeg 9.1. The packed 8-bit planes agree.
  Comparing within a coding tree block by Morton order preserves the output
  across 258 pictures including the WPP and all-intra controls. On the
  camera clip its CPU delta is +0.73% across thirteen brackets, versus
  +2.07% for the same-binary control. The experiment stays outside production.
- Evidence: with Release compiler `00c6722625`, the packed-output replay
  gives 40.96 and 28.43 ms CPU per picture on the upscaled Main10 camera
  for Swag and FFmpeg 9.1, and 11.25 and 13.23 ms on Main12 monochrome
  1080p. All 60 output pictures match, including neutral chroma.
- Evidence: a four-worker packed-output replay on the current Release build
  keeps all 24 timed Main10 4K pictures exact. Swag uses 44.77 ms CPU and
  20.04 ms elapsed per picture; FFmpeg 9.1 uses 29.05 ms CPU and 8.42 ms
  elapsed. On 16 timed monochrome Main12 pictures with neutral chroma, Swag
  uses 11.87 ms CPU and 7.90 ms elapsed; FFmpeg uses 15.93 ms CPU and 5.17 ms
  elapsed. Swag's lower monochrome CPU cost does not translate to lower elapsed
  time at four workers, so investigate parallel scheduling separately.
- Experiment: a first-row-only 4×4 inverse DCT fast path preserves every sample
  on the 42-frame 3840×2076 Main10 fixture against FFmpeg 9.1. Across 27
  one-worker A/B/A triplets, the paired median improves by 0.26% with 14 wins;
  the identical-baseline control shifts by 0.56% median, with a −2.86% to
  +3.22% interquartile range. The candidate does not separate from A/A noise
  and stays out of production.
- Experiment: `vpmulhrsw` performs the unbiased rounded prediction shift in one
  instruction instead of a saturating add and a shift. Camera Main10 and Main12
  give 84 exact pictures against FFmpeg 9.1. Specializing the biased and unbiased
  paths grows `combinePrediction` from 1,506 to 2,302 bytes. Main10 4K CPU time
  changes by +3.08% in seven brackets with 12.70% median absolute control drift.
  Keep this HEVC use out of production.
- Landed: dense 16×16 and 32×32 inverse DCTs share even and odd basis sums
  between reflected samples in both passes. Original rounding and clipping remain.
  The dense kernel CPU times fall 45.72% and 52.91% in 21 paired runs, with
  2.05% and 4.42% A/A drift. On Main12 Bus, seven one-worker brackets show 6.50%
  less CPU against 2.86% A/A, with Swag/FFmpeg 9.1 taking 17.73/23.17 ms per
  picture. The synthetic and sparse camera results are within their controls.
  All 330 packed pictures match FFmpeg, including Main12 4:2:2 and 4:4:4, and
  the current compiler passes 87 focused native Release tests.
- Landed: HEVC band and edge sample-adaptive offsets select signed word
  offsets with a packed byte shuffle. The four isolated 8-, 10- and 12-bit
  kernels use 16.34% to 20.90% less CPU on the current Release compiler in
  20 or 21 of 21 brackets, with 3.94% to 6.10% A/A drift. The synthetic and
  WPP fixtures change by −5.29% and −3.25% whole-picture CPU, within A/A.
  The zero-SAO camera guard also stays within drift. All 335 packed reference
  pictures agree with FFmpeg 9.1, and 63 focused native Release tests pass on the current compiler.
- Landed: HEVC sample-adaptive offset splits sufficiently large pictures at a
  coding-tree row boundary. The owner and one task write disjoint rows and
  share the immutable deblocked samples. Seven WPP brackets reduce elapsed
  time by 7.19% with two workers and 8.96% with four, against 2.62% and 2.67%
  A/A drift. The two-worker candidate and FFmpeg 9.1 take 2.98 and 1.49 ms per
  picture. At four workers they take 2.85 and 1.34 ms. CPU changes stay within
  their controls. Four-worker synthetic Main10 4K changes elapsed time by
  −5.87% against 5.70% A/A, and the one-worker WPP control stays within drift.
  The 144 packed WPP, 4K and scaled Main12 pictures agree with FFmpeg 9.1. On
  a directed 720p test, edge offsets at the split read the original sample
  from the other half, and a plane without offsets keeps its storage. The
  integration passes 143 Video native Release tests.
- HEVC derives merge candidates only up to the decoded index. It keeps five
  entries and skips unused spatial, temporal, combined, and zero candidates.
  The full-list model agrees on 23,040 selections. All 180 WPP, camera 4K,
  synthetic Main10 and scaled Main12 pictures agree with FFmpeg 9.1, and 149
  native Release tests pass. Two one-worker WPP brackets change paired CPU
  by −3.22% and −3.71% in seven trials each, with 3.47% and 2.57% A/A
  variation. The confirmation gives 4.41 ms CPU per picture for Swag against
  2.30 ms for FFmpeg. Camera 4K changes by −1.19% with 1.64% A/A. The
  four-worker WPP control also stays within its repeat-run variation.
- An HEVC Main10 candidate specializes the second inverse DCT pass for one or two active
  columns. On 16x16 and 32x32 blocks the isolated transform uses 40–43% and 63–65% less
  CPU respectively. All 78 pictures match FFmpeg 9.1 in native 10-bit and packed 8-bit
  output. On the full 4K camera decode, five one-worker brackets show +2.51% elapsed,
  with one win and 2.15% same-binary drift. The candidate stays experimental.
- Landed: `isAvailable` answers a neighbour in the current coding tree block without the
  tile and slice lookups. Its share of a 1080p Main profile falls from 4.3% to 3.1%, and
  with the one-word `BitReader.ue` callgrind counts 17.135 instead of 17.495 billion
  instructions for 60 pictures (2.1%), with the same Main and Main10 planes.
- Experiment: keeping the CABAC offset and range in locals across the significance and
  greater-than-one bins of a sub-block, inline or in a separate function, lowers the
  instruction count but raises the sampled share of residual parsing from 14.8% to 16.4%.
  Reject it. Interpolation is about 24% of that profile and works on 16-bit samples even
  for 8-bit streams, which halves the samples per 128-bit vector against a byte-lane filter.
- Landed: a stream with several frame lanes decodes each picture on its lane, deblocks a
  coding tree block row once the row below is decoded, applies its sample offsets one row
  later from retained deblocked lines, and publishes the rows as they become final. Inter
  prediction and collocated motion wait for the rows they read, where every picture used
  to wait for its whole references, filters included. Wavefront pictures decode the same
  way in such a stream, and the stream runs two lanes more than the job workers. On four
  cores with Release 1186 on Linux, 1080p Main without wavefront rows goes from 9.0 to
  4.8 ms per picture and three wavefront clips from 5.9, 12.1 and 11.9 to 4.7, 10.3 and
  9.9 ms, with the same planes on these and on thirteen encoder variants. FFmpeg 6.1 takes
  3.3, 3.2, 7.0 and 7.7 ms; serial time is 1.3 times FFmpeg's and unchanged.
- Experiment: letting the frame thread decode wavefront rows beside the scheduler's
  workers, taking queued rows back from the scheduler, and waking a waiting row every four
  blocks instead of every block changes 1080p wavefront time by -5% on one clip and by
  nothing on another, within run noise. Reject it.
- Landed: interpolation and prediction rounding walk rows with pointers and handle the
  columns past the packed groups in one call per block; the deblocking scan tests edge
  flags inline; the coefficient walk derives its escape positions before it starts; block
  grids fill with one store per row; `isAvailable` reads the z-scan only for a neighbour
  below-left or above-right. A scalar tail or a call inside a row loop, even one never
  taken, costs every row its address arithmetic and saved registers: rows there are one or
  two packed groups long. With Release 1186 on Linux, one-lane instructions fall 10.8% on
  1080p Main with the same planes, and time falls 5 to 12% on one lane and 7 to 12% on four
  cores. The out-of-line significance run was measured again: 0.6% fewer instructions and
  1 to 3% more time, so it stays rejected.
- Landed: 8-bit rows filter horizontally in byte lanes, and luma columns filter vertically
  one row parity at a time so three of the four interleaved row pairs stay in registers;
  8-bit reference rows are narrowed two at a time into byte pairs. A strip that keeps both
  parities at once needs more than sixteen vector registers and gains nothing. One-lane
  instructions on 1080p Main are now 13.7% below the starting point, and the vertical change
  alone takes 2 to 5% off one-lane time. FFmpeg runs the same clip in 8.7 billion
  instructions against 14.0: what remains is sixteen-bit planes and per-block entry cost on
  streams of 8×8 blocks. Prediction combining and SAO now run on 256-bit vectors. The
  interpolation filters at 256 bits ran about 5% slower on Sapphire Rapids for 1.1 to 1.6% fewer
  instructions: their unpack, pack and byte-shuffle steps issue on one port at that width and
  on two at 128 bits, so they stay 128-bit.
- Next: measure significance context selection on motion, all-intra and WPP streams.
  Waiting for references on first use increased paired time by 6.9% at four lanes on the 3840×2076 fixture.
- Measurement: warm and decode forward without seeking back inside a measured window; prove
  which threads carry decoding; compare small stage changes by alternating implementations in
  one process on the same blocks, not by disabling stages.
- Done when: serial decode costs at most four-thirds of FFmpeg on the same Main10 fixture and
  machine, with exact conformance and reference planes.
- Related: std.video.001, std.video.009, compiler.codegen.005, compiler.codegen.019

### std.video.039 — Reduce the measured serial cost of MPEG-4 Part 2 decoding

- Evidence: the inverse transform accumulates two output rows in one pass through
  the frequencies and preserves the accumulation order of each row. Five fixtures
  keep all 456 Swag pictures sample-exact. Maximum differences from FFmpeg remain
  one to four sample levels. The 1080p camera confirmation reduces paired time
  by 4.6%, to 6.07 ms per picture versus 2.82 ms for FFmpeg 9.1 on one worker.
  The textured intra clip improves by 1.4% to 7.1% over three runs.
- Evidence: with complete coefficient lookahead, the confirmation run puts 720p Simple
  Profile at 2.28× single-threaded FFmpeg 9.1, weighted 720p at 2.09×, textured intra at
  3.16×, and MPEG matrix B pictures at 2.19×. The four clips keep their exact Swag planes;
  their maximum differences from FFmpeg are one to four sample levels.
- Evidence: clamping the predicted DC and the seven AC coefficients that can change
  preserves all 456 pictures. The 15-triplet textured intra confirmation reduces paired
  CPU time by 7.4% with an A/A delta of 1.1%. Across the five clips Swag takes 1.59 to
  2.64 times the median CPU time of FFmpeg 9.1 on one worker.
- Evidence: a bounded big-endian word read for fields of one to 24 bits preserves
  all 456 pictures and 7,920 bit-reader comparisons. Fifteen triplets confirm a 3.3%
  paired CPU reduction on textured intra, with A/A at 0.3%. FFmpeg 9.1 remains
  1.89 to 2.37 times faster across the five fixture medians.
- Evidence: a first-P QPEL probe covers the four luma blocks of macroblock `(0,2)`.
  Swag motion vectors match FFmpeg's, and its pre-residual predictions differ by at
  most one sample across all 256 samples. The four CAVLC bit ranges are contiguous:
  `[5024,5830)`, `[5830,6590)`, no bits for the uncoded block, and `[6590,6597)`.
  Swag residual reconstruction differs from an FFmpeg-derived residual in all four
  blocks, reaching 39/64 changed samples in block 0 and 26/64 in block 3 (maximum
  absolute difference 32). For block 0, FFmpeg's coefficient trace matches all 64
  dequantized Swag coefficients, and an independent 8×8 IDCT reproduces all 64
  Swag residual samples. The trace does not expose FFmpeg's post-IDCT samples, so
  the remaining difference may be in reference alignment or later reconstruction.
- Next: profile the remaining coefficient and inverse-transform cost on the textured intra
  and predicted streams. For the QPEL fixture, capture FFmpeg's post-IDCT samples
  before changing motion compensation; add a B-picture QPEL fixture. Measure any
  more compact representation against the same sample-error bounds.
- Done when: the same fixtures approach the single-threaded FFmpeg time while preserving
  the measured sample-error bounds and the MPEG-4 conformance tests.

### std.video.040 — Reduce the remaining RealVideo filter cost

- Landed: packed B-picture prediction blends preserve separate weight truncations
  and rounded averaging. All 5,795 pictures and timestamps match FFmpeg 9.1.
  After 30 warmup pictures, 19 interleaved runs on the current Release compiler
  reduce paired CPU time by 7.16% for the 2,880-picture I/P/B stream, with +0.21%
  for the identical-binary control. A one-worker replay writes identical packed
  planes in both readers. The I/P/B stream takes 0.0706 ms CPU per picture in
  Swag and 0.0415 ms in FFmpeg 9.1. The weighted 2,860-picture stream takes
  0.0807 and 0.0268 ms. The weighted stream reduces paired CPU time by 6.43%
  against the preceding Swag implementation in 17 runs.
- Evidence: transposing four rows lets vertical edges use the same packed filter.
  On 2,880 pictures at one worker the two paired runs improve by 13.3% and 14.9%.
  The confirmation medians are 0.0736 ms per picture for Swag and 0.0343 ms
  for FFmpeg 9.1. All 2,922 pictures across the five fixtures remain sample-exact.
- Evidence: packed strong horizontal filtering trims paired time by 3.7% and
  7.2% on 2,880 pictures at one worker. The confirmation medians are 0.0852 ms
  per picture for Swag and 0.0356 ms for FFmpeg 9.1. All 2,922 pictures across
  the long sequence and four short clips remain sample-exact. The short-clip
  timings vary in both directions.
- Evidence: packed weak horizontal deblocking cuts paired time by another 10.1–15.2%
  on the 2,880-picture sequence. The confirmation medians are 0.0936 ms for Swag
  and 0.0341 ms for FFmpeg 9.1. All benchmark planes remain exact.
- Evidence: packed bilinear motion interpolation lowers paired time by 8.6–9.4% on
  2,880 pictures, without changing the decoded planes. The confirmation medians are
  0.104 ms per picture for Swag and 0.0365 ms for FFmpeg 9.1. Before the change,
  deblocking accounted for 30% of sampled time and bilinear interpolation for 10%.
- Evidence: the packed-filter comparison
  measures the longer RealVideo I/P/B stream at 3.34× single-threaded FFmpeg. The
  post-change profile assigns 23% of samples to deblocking and 9% to bilinear
  motion interpolation. Reference-buffer reuse and the exact DC-only path lower
  the long-stream median to 0.118 ms, 3.21 times FFmpeg. The remaining filter cost
  needs a new profile after this change.
- Evidence: VLC look-ahead
  reduces the long sequence by 6.7% in paired runs. The median remains 0.135 ms for
  Swag and 0.038 ms for FFmpeg 9.1 on the same 720 pictures.
- Landed: a 108-byte table unpacks the coefficient and chroma-pattern VLC
  symbols into their base-three digits. Across 25 balanced one-worker
  triplets, paired CPU time drops by 3.84% on I/P/B and 1.61% on the weighted
  clip. Same-binary controls vary by −0.43% and −0.09%. An earlier 17-round
  comparison stays within control variation. All 5,795 displayed pictures
  and timestamps match packed FFmpeg 9.1. The 18 native Release tests pass.
- Next: measure packed deblocking across the independent samples of each edge.
  Use both the extended I/P/B stream and the original short clips.
- Done when: the same benchmarks show a repeatable reduction and all reference planes
  remain exact, including motion vectors outside the visible picture.

### std.video.009 — Extend H.265 chroma coverage and range extension tools

- Measurement: 72 camera pictures in 1080p 4:4:4 match FFmpeg 9.1 across
  447,897,600 native luma and chroma samples. At one worker, CPU time is
  29.62 versus 14.49 ms per picture at 8 bits and 25.78 versus 16.97 ms at
  10 bits. Each clip has I, P, and B pictures. The camera source was 4:2:0.
  The smaller conformance runs include independent 4:4:4 chroma detail.
- Evidence: the HEIF path accepts independently coded 4:2:2 HEVC pictures. Swag Scope
  displays all 7008 × 4672 pixels of the Sony A7 IV HIF. The six tile planes match FFmpeg
  exactly at 10 bits. Median Linux Release RGB8 decode takes 1,211 ms CPU for Swag and
  1,995 ms for libheif 1.23.2 with libde265 1.1.3, using one pinned core and bilinear chroma
  interpolation. Writing directly into the grid reduces paired Swag CPU time from 1,246 to
  1,180 ms and four-core elapsed time from 539 to 527 ms, with identical RGB8. [Sony sample](https://github.com/drewnoakes/metadata-extractor-images/tree/7b56b649039c57903bcd5cbe9846ab81eb518ec4/heif)
  MP4, Matroska and Annex B share the 4:2:2 prediction path. Two I/P/B fixtures compare
  full-height chroma at 8 and 10 bits against FFmpeg 9.1.
  Progressive 4:4:4 YCbCr extends native chroma reconstruction and planar output to
  full width and height in all three readers. Two I/P/B fixtures match FFmpeg 9.1
  sample for sample at 8 and 10 bits and exercise seeking across IDR groups. They cover
  odd visible dimensions and default scaling matrices.
- Evidence: a 12-bit 4:2:0 I/P/B fixture matches all 110,592 native samples against
  FFmpeg 9.1. MP4 and Annex B also agree after planar rounding and seeking. This
  uses the base coefficient range, unscaled SAO offsets, and transform skip up to
  4×4. Unequal depths, separate colour planes, GBR video and additional tools such as
  implicit RDPCM, persistent Rice adaptation, CABAC bypass alignment, cross-component
  prediction and per-unit chroma offsets remain outside the video decoder's coverage.
- Landed: 12-bit video applies the PPS sample-adaptive offset scales to the luma
  and chroma offsets before filtering. The Main 12 I/P/B fixture uses distinct
  scales and matches FFmpeg 9.1 on 110,592 native samples. MP4 and Annex B
  also agree after planar rounding and nonmonotone seeks.
- Landed: 12-bit 4:4:4 accepts transform skip at 8×8. Two pictures encoded by
  HM 16.8 exercise 126 skipped blocks on each plane. All 24,576 native samples
  match HM and FFmpeg 9.1. MP4 and Annex B agree after rounding and seeks.
  The 8- and 10-bit controls exercise the same block size and match both decoders.
  The integration passes 198 native Video Release tests on compiler source
  `4914609ec9`.
- Landed: explicit inter residual DPCM in jointly coded 4:4:4 uses both directions
  on 12-bit 8×8 transform skip and 8-bit transquant bypass. The two five-picture
  HM 16.8 fixtures match FFmpeg 9.1 on 491,520 native samples. MP4 and Annex B
  agree after planar output conversion and nonmonotone seeks. The 12-bit stream
  exercises the adapted contexts on its second WPP row and explicit coefficient
  signs with PPS sign hiding enabled. All 61 focused native tests pass at both
  one and two workers on the same Release binary.
  The integration passes 200 native Video Release tests on compiler source
  `b56b3744ca`.
- Evidence: camera 1080p with 48 I/P/B pictures exercises strong intra smoothing at
  12 bits. Widening its interpolation before shifting matches all 149,299,200 native
  samples against FFmpeg 9.1. Reused Swag 8-bit output planes take 17.56 ms CPU per
  picture; FFmpeg returns its native 12-bit surfaces in 19.69 ms. Nine paired runs
  report 10.5% lower CPU time for Swag with one worker. MP4 and Annex B public
  planes also match after rounding, including six nonmonotone seeks per reader.
- Landed: 12-bit 4:2:2 and 4:4:4 progressive YCbCr. Two nine-picture I/P/B
  fixtures match all 351,477 native samples against
  FFmpeg. MP4, Matroska and Annex B preserve the decoded geometry, rounded planes
  and seeks across IDR groups.
- Measurement: two 24-picture camera runs in 1080p 12-bit 4:2:2 and 4:4:4 match FFmpeg
  across 248,832,000 native samples. At the same packed eight-bit output and one worker,
  median CPU time is 20.51 versus 23.43 ms per picture for 4:2:2 and 24.24 versus
  29.40 ms for 4:4:4 on seven pairs per format.
- Landed: progressive 8-bit and 10-bit monochrome I/P/B video in MP4, Matroska and
  Annex B. The readers keep native luma for reconstruction and provide neutral
  4:2:0 chroma for planar output. Two odd-sized fixtures match all 140,598 native
  luma samples against FFmpeg 9.1 and exercise thirty seeks. A full-range camera clip
  matches all 99,532,800 native luma samples across 48 pictures and verifies public
  output and seeks in all three containers. With one worker and the same packed
  eight-bit output, Swag takes 13.08 ms CPU per camera picture and FFmpeg 7.45 ms.
- Landed: progressive 12-bit monochrome video follows the same range extension limits.
  The 107 × 73 and 1080p I/P/B fixtures match 49,836,699 native luma samples against
  FFmpeg 9.1. MP4 and Annex B agree in public output and seeks on both clips. The small
  fixture also covers Matroska. At the same packed eight-bit output and one worker,
  camera medians are 12.79 ms CPU per picture for Swag and 17.56 ms for FFmpeg, with
  a 16.65% reduction across seven pairs. HEIF monochrome SPS acceptance ends at 10 bits.
- Next: choose fixtures for separate colour planes and additional range extension tools.
- Done when: redistributable fixtures match reference planes across the newly supported profiles
  and malformed input stays within the configured limits.
- Related: std.video.005

### std.video.012 — Decode progressive 8-bit H.264 4:2:2

- Evidence: 4:2:2 stores half-width, full-height chroma, so its macroblock carries eight
  chroma blocks per plane. It uses a 2x4 chroma DC transform with a different scan, DC
  quantizer offset `+3`, and its own CAVLC tables and CABAC contexts.
- Landed: the H.264 decoder keeps the 4:2:2 plane geometry through motion compensation,
  intra prediction, residual reconstruction, and the loop filter. Planar frames use the
  existing half-width, full-height texture layout. Two 50x35 x264 High 4:2:2 fixtures cover
  CABAC with two slices and reordered B pictures, and CAVLC with one slice and I/P pictures.
  All three planes across sixteen pictures, plus forward and backward seeks, match FFmpeg 9.1
  byte for byte. The existing 4:2:0 and 4:4:4 reference fixtures also match.
  A one-lane 1920x1080 High 4:2:2 clip matches FFmpeg 9.1 on all 199,065,600 visible samples.
  Over seven trials of 40 timed pictures after eight warmup pictures, the median is 7.56 ms
  per picture in Swag and 4.26 ms in FFmpeg.
- Related: std.video.014

### std.video.013 — H.264 multi-slice scheduling needs its own cost and progress contract

- Evidence: split from std.video.001. The recorded six-slice 4K run used a banded parse/reconstruct
  path with both threads spending roughly half their samples waiting. A one-slice serial result
  cannot establish that this stream shape schedules efficiently.
  On the six-slice 4K stream, Swag scales from 31.42 to 22.98 ms per picture as the thread
  budget rises from one to four.
  FFmpeg scales from 19.15 to 5.68 ms and the decoded pictures match.
  Deferred entropy parsing now publishes headers from the owner and retains unescaped slices
  on the frame lane. The 4K fixture takes 13.92 ms per picture versus 18.48 ms immediately
  before that change and 5.22 ms in FFmpeg at four threads. Single-thread medians on the
  three tested streams stayed within 5.2% and all picture planes matched.
  The FFmpeg 9.1 comparison
  puts the first 48 4K pictures at 12.34 ms for Swag and 4.96 ms for FFmpeg at four lanes.
- Evidence: seven one-worker pairs with the same packed 8-bit output give
  Swag and FFmpeg 9.1 medians of 30.88 and 18.25 ms CPU on a 4K pattern,
  69.88 and 24.39 ms on the camera clip upscaled to 4K, and 62.55 and 28.97 ms
  on a native-size fractal. All three are six-slice High and their 132 pictures
  match. A separate concurrent CABAC prototype built with `236d93b96d`
  reuses slice buffers and remains exact across 582 pictures on four workers. Its
  paired elapsed time drops 33.24% on the 4K pattern versus +3.16% for a
  same-binary control. Deltas are −0.62% versus −5.19% on the camera and
  −4.85% versus −1.88% on the fractal. The experiment stays outside production.
- Landed: the mutually exclusive luma 4x4 and 8x8 modes share one coefficient
  array per macroblock. The residual record shrinks from 1,328 to 816 bytes.
  The 4K camera clip uses 10.76% less paired CPU time in thirteen one-worker
  brackets and 15.56 MiB less peak resident memory. The fractal's resident
  memory falls by 15.75 MiB. The isolated 1080p camera changes by −0.44% CPU
  versus −0.49% in the same-binary control. At four physical workers, the
  camera clip's wall medians are 28.16 ms before the change, 20.76 ms after
  it, and 7.41 ms for packed-output FFmpeg 9.1. All 558 comparison pictures
  and timestamps match at one and four workers. The 128 native H.264 Release
  tests also cover the separate-colour-plane reference against JM.
- Landed: one worker reconstructs prepared slices in macroblock-row order while their
  coefficients are still hot, on pictures of at least 14,400 macroblocks with matching
  picture parameters. The entropy loop checks each slice against the next slice's start.
  Five one-worker brackets show −11.29% paired CPU on camera 4K and −7.48% on 1440p,
  with 2.70% and 4.44% A/A drift. Swag and FFmpeg 9.1 take 42.51 and 23.03 ms CPU per
  camera picture, and 20.47 and 10.93 ms at 1440p. A final camera spot check gives −17.76%
  CPU in three brackets. The 540p control stays within A/A. Four fixtures preserve
  192 FFmpeg-exact pictures at each worker count.
- Landed: parallel ordered-slice reconstruction publishes immutable motion metadata by row,
  so a following B picture can begin before its co-located picture completes. Final
  publication checks the terminal state of all referenced pictures. With the Linux Release
  compiler using the new calling convention, five two-worker brackets reduce elapsed time
  by 25.03% on fractal 4K, 32.37% on camera 4K, and 24.15% on camera 1440p. Median absolute
  A/A drift is 3.68–7.74%. Swag/FFmpeg 9.1 medians are 12.95/9.99, 21.76/13.70, and
  9.61/5.72 ms per picture. All 58 focused native tests pass at one and two workers.
  The two-worker replay matches all 216 pictures, including reordered slices, and checks
  failure on incomplete slice coverage and a reference that fails after publishing motion.
- Evidence: a one-worker replay of the compact residuals with compiler
  `00c6722625` and library `fc9696fb86` matches FFmpeg on the 84 pictures
  from the six-slice camera and fractal clips. Medians across seven pairs
  are 48.86 and 32.06 ms CPU per camera picture for Swag and FFmpeg 9.1,
  and 48.55 and 25.37 ms for the fractal, with the same packed planes.
- Evidence: in three one-core samples of the same Swag binary, plane intra
  prediction accounts for 8.59–9.67% of captured CPU samples on the camera.
  CABAC residual decoding accounts for 12.94–14.08% on the fractal and
  4.64–6.80% on the camera. Sampling includes startup and warm-up.
- Evidence: after synchronizing the formatted video sources, compiler and library
  `d5febf006c` match FFmpeg 9.1 on all 324 packed pictures across five clips.
  Seven one-worker pairs measure 50.91/23.24 ms CPU per camera picture and
  55.16/25.16 ms on the fractal for Swag/FFmpeg, 41.15/27.76 ms on Main10,
  10.97/13.22 ms on monochrome Main12, and 1.22/0.94 ms on VP8 rotation.
- Evidence: the `d5febf006c` Release compiler and library match FFmpeg 9.1
  on 84 packed pictures with four workers in each decoder. The 4K camera
  takes 20.73 ms wall per picture for Swag and 6.84 ms for FFmpeg. The
  fractal takes 28.00 and 9.63 ms respectively.
- Intra macroblocks no longer clear 400 bytes of motion, delta and direct flag grids per
  macroblock. Motion prediction, CABAC neighbor contexts and deblocking check the macroblock
  class before using those inter grids. Seven one-worker camera 4K brackets reduce paired
  elapsed time by 8.99% with seven wins and 3.80% median absolute same-binary drift.
  Swag and FFmpeg 9.1 take 37.56 and 22.14 ms per picture. With the frozen b56b3744ca
  Release compiler and library sources from 1919e32b81, all 336 camera, fractal, High and
  Baseline pictures match at both one and four workers, and 70 native Release tests pass.
  Five additional brackets per worker count measure 20.94/11.83 ms per picture at two
  workers and 11.56/6.74 ms at four for Swag/FFmpeg. Against the previous Swag binary,
  the paired wall delta is -3.88% at two workers (three wins, 1.95% A/A drift) and
  +2.83% at four (10.93% A/A drift). The four-worker change is within the observed noise.
- Raster decoding with subsampled chroma now reuses the motion, motion-difference, direct-flag
  and coded-luma grids after three macroblock rows. This covers the row being reconstructed
  and both sides of the preceding row's deblocking edge. Arbitrarily ordered slices and
  4:4:4 retain complete grids, as do the motion records exported to later reference pictures.
  On the six-slice 4K camera the six grids occupy 425,984 bytes per decoder lane, down from
  13,478,400. Peak process RSS falls from 141.4 to 125.3 MiB with one worker and from 298.0
  to 244.9 MiB with four (two fresh processes per build and worker count).
  With the rebuilt Release compiler from 1919e32b81, seven two-worker brackets take 19.09 ms
  per picture against 11.69 ms in FFmpeg 9.1. The paired wall reduction against 5da84cdef5
  is 8.21% (seven wins, 4.99% same-binary drift). The one- and four-worker screens also win
  six of seven brackets, with median reductions of 3.35% and 3.71% within the measured drift.
  All 336 camera, fractal, High and Baseline pictures match FFmpeg at one, two and four workers.
  Four-worker checks also match 1440p ordered and reordered slices, temporal direct B slices
  and 4:4:4, and reject overlapping or missing slices. All 70 focused native Release tests pass.
- H.264 4:2:0 and joint 4:4:4 deblocking now applies each chroma component's PPS QP
  offset to its own filter thresholds. Two 32x32 Annex B streams reverse the offsets on
  their second IDR. On 46f5adb58f, 1,630 Cr samples across the four pictures differed
  from FFmpeg 9.1 by up to two levels. With the correction all three planes match at
  one and two workers, including the case where only the Cr filter is active.
- I_PCM macroblocks now use QP zero for deblocking and preserve the slice QP for the next
  coded macroblock. The mixed 32x32 PCM/Intra16 fixture corrects 184 chroma samples and
  matches FFmpeg 9.1 on all three planes at one and two workers. Its following Intra16
  macroblock reconstructs its DC coefficient at QP 40.
- The 4:2:0 intra filter uses the known internal and boundary strengths when both chroma
  offsets agree. CABAC 8x8 reconstruction handles zero or DC-only residuals directly,
  combining horizontal or vertical prediction with the DC addition. Short 8x8 CABAC
  significance prefixes finish without materializing a dense scan list. Reference pictures
  publish one motion record per single-partition macroblock and one tag per intra macroblock.
  Against 8136b00a8d, seven camera 4K brackets at each of one, two and four workers give
  31.52/23.12, 17.27/12.13 and 10.16/6.91 ms per picture for Swag/FFmpeg 9.1. Swag
  wins all seven comparisons against its previous binary at each count. Paired elapsed
  reductions are 11.58%, 10.90% and 4.33% with 1.57%, 3.08% and 6.60% same-binary drift.
  The four-worker CPU reduction is 8.15% with 5.75% drift. Five one-worker control brackets
  change elapsed time by -1.78% on Baseline 1080p, -2.83% on High 1080p and +2.26% on the
  4K fractal, with respective same-binary drift of 15.74%, 2.40% and 3.23%.
  All 336 pictures across those four clips match FFmpeg at all three worker counts.
  The 75 focused Release tests pass, including all nine 8x8 intra modes, every reference
  layout, signed DC rounding limits and a scalar comparison of intra deblocking.
- The 48-picture camera input uses 1080p camera material scaled to 3840x2160 before
  encoding (High, CABAC, six slices, two GOPs of 24). Each timing scores 42 pictures
  after six warm-up pictures with the same packed planar output and CPU affinity.
  A subsequent compiler experiment lowered dynamic byte and word splats to AVX2
  broadcasts. Both compiler builds reproduce the 336 control pictures at one and four
  workers. Seven camera brackets at each count put its paired elapsed changes at +0.25%
  and -4.64%, within same-binary drift of 3.35% and 11.17%. The compiler change stays
  experimental.
- Next: measure waiting time and cache misses across frame lanes. Publishing rows from a
  serial raster reconstruction reproduced all output but left the 4K median unchanged.
- Done when: multi-slice pictures decode exactly with bounded queues and forward progress,
  measured scheduling overhead improves on the same fixture, and the one-slice path does not regress.
- Related: std.video.001, language.parallelism.001

### std.video.014 — Extend H.264 separate colour planes beyond CAVLC IDRs

- Landed: progressive High 4:4:4 Predictive 8-bit CAVLC and CABAC IDR/P pictures
  can carry one complete slice per plane. The three planes share picture
  identity; each slice predicts and reconstructs its selected plane against the
  matching reference plane. Incomplete IDR and P plane sets fail without
  publishing a partial picture.
- Evidence: a procedural 48×32 Annex B fixture matches all 18,432 native samples
  against JM 19.0 over four pictures and three out-of-order seeks. FFmpeg 9.1
  rejects its SPS. On four ordinary clips, all 408 pictures match FFmpeg 9.1.
  Thirteen paired single-worker runs give changes of −5.47% to −0.45% for Swag
  CPU time, with an identical-executable control spanning −8.78% to +10.33%.
  The FFmpeg comparison returns borrowed surfaces.
- Evidence: JM 19.0 CAVLC and CABAC streams each contain one IDR followed by
  three P pictures with one reference and one slice per plane. Release decoding
  matches the 18,432-byte JM YUV exactly across repeated forward and random
  seeks. FFmpeg 7.1.5 rejects these separate-plane SPSs.
- Next: add separate-plane multi-slice fixtures and make picture assembly track
  multiple slice starts per plane. Then generate a four-to-six-picture JM 19.0
  IDR/P/B stream and use `ldecod` as the oracle, since FFmpeg rejects these SPSs.
  Cover B reference-list modification, temporal-direct state per plane,
  nonmonotone seeks and incomplete-plane failure before widening the slice forms.
- Done when: fixtures match reference planes across the newly supported slice
  forms, incomplete plane sets fail safely, and common-mode pictures remain exact.
- Related: std.video.012

### std.video.010 — Decode VP9 pictures in Matroska and WebM

- Evidence: the Matroska demuxer already accepts the `webm` document type and retains packet
  timestamps, seek points and lacing, but has no VP9 picture decoder. Its advertised extension
  is `.mkv`. Swag Scope builds its playback selectors from `Reader.decodableFormats()`, so the
  missing implementation belongs to the video module. Internal `parseFrameHeader` recognizes
  key pictures, inter headers through refresh flags, reference slots and coded/render sizes, and
  show-existing slot indexes; `parseKeyFrameHeader` remains a key-picture compatibility wrapper.
  The parser stops at the first selected size reference and reads the render dimensions from
  the next bit. The bounded packet index separates coded frames without copying payloads, and
  reference slots resolve geometry and show-existing identity before a caller refreshes them.
  The libvpx alt-reference fixture matches all 26 coded packet sizes from FFmpeg's superframe
  splitter and all 24 displayed dimensions from FFprobe. A separate fixture covers show-existing.
- Evidence: extracting bounded fields a byte at a time gives 15.45% lower paired CPU time
  in nine one-worker triplets of 6.5 million header parses. The same 26 coded fixture frames
  preserve their checksum, with 8/9 wins and 3.28% median absolute A/A drift. The
  Release 1186 tests cover fields of zero to 32 bits and the unchanged cursor on truncation.
- Evidence: the internal key-picture parser reads the full uncompressed layout, transform and
  entropy probability updates, and bounded tile spans. A lossy 512 by 192 libvpx fixture
  exercises segmentation and a 2 by 2 tile grid. FFmpeg header traces and an independent
  bit-at-a-time range-reader replay agree on the partition layout and probability tokens.
  The 14 focused native Release tests pass, including the existing profile 0 through 3 fixtures.
- Evidence: key-picture block syntax reads partition, segmentation, skip, transform size and
  intra modes with neighbor contexts. A skipped 8 by 8 key block reconstructs all 96 packed
  YUV samples exactly against FFmpeg. Lossless true-motion and lossy sub-8 by 8 mode traces
  exercise two more layouts. The 17 focused native Release tests pass.
- Evidence: the internal tile walk reconstructs the skipped DC blocks of a lossless profile
  0 key picture across six superblocks. All 15,107 visible YUV samples, including odd chroma
  dimensions, match FFmpeg. The 19 focused native Release tests pass with unsupported modes
  and residuals rejected, as well as truncation before and inside the tile.
- Evidence: the lossless key-picture path now reads coefficient tokens, applies the inverse
  Walsh-Hadamard transform, and predicts all ten intra modes at 4 by 4. Two textured fixtures
  preserve all 9,216 and 15,107 visible samples against FFmpeg, with 22 focused native
  Release tests passing. The decoder exercises an odd crop and neighboring transform contexts.
- Evidence: seven one-worker brackets on repeated actual key packets compare the lossless
  path to FFmpeg 7.1.5. The 96 by 64 fixture takes 138.18 versus 134.72 microseconds per
  picture, with a paired difference of +3.56% against 3.91% A/A drift. The 137 by 73
  high-entropy fixture takes 1,319.52 versus 1,038.28 microseconds, with a paired
  difference of +24.66% against 2.78% drift. The mixed batch uses 298.79 versus
  268.13 microseconds of process CPU per frame with matching decoded checksums.
- Evidence: the same path now reads quantized coefficients and reconstructs unfiltered
  8-bit 4:2:0 key pictures using 4 by 4 DCT and ADST combinations. An 8 by 8 libvpx fixture
  exercises all four transform combinations, and a 96 by 64 fixture exercises updated
  probabilities on textured input. Their 96 and 9,216 visible samples match FFmpeg.
  The 25 focused native Release tests pass, including rejection of an 8 by 8 transform.
- Evidence: a five-bracket FFmpeg 9.1 replay gives Swag/FFmpeg elapsed medians of
  144.68/139.83 microseconds on the 96 by 64 lossless fixture, 1,328.74/1,073.36 on
  the odd high-entropy fixture, and 517.99/352.18 on the lossy textured fixture.
  The branchless range decision improves the latter two by 4.60% and 6.54%, but the
  first slows 21.19% and mixed process CPU rises 4.31%. Moving intra mode dispatch
  outside its sample loop changes mixed CPU by −1.45% against 1.97% A/A drift.
  Keep both variants outside production while localizing the gains.
- Evidence: unfiltered single-tile Profile 0 keys also reconstruct 8 by 8 transforms.
  Three lossy libvpx fixtures cover 8 by 8, 32 by 24 and odd 97 by 65 dimensions,
  with 96, 1,152 and 9,539 visible samples matching FFmpeg 9.1. The 25 focused
  native Release tests pass across the 4 by 4, 8 by 8 and lossless cases.
- Landed: the lossless inverse Walsh-Hadamard transform keeps four independent
  columns or rows in SIMD lanes and retains horizontal-then-vertical rounding.
  The sparse and dense exact transform probes save 74.04% and 73.91% CPU in ten
  brackets. On Release 1186 before the Linux calling-convention change, seven
  end-to-end brackets change elapsed time by −2.09%, −4.93% and −2.24% on
  96 by 64, odd 137 by 73 and 640 by 360, with 3.83%, 4.70% and 3.83% A/A drift.
  The third fixture improves in all seven brackets and takes 1.789 ms per Swag
  picture versus 1.451 ms for FFmpeg 9.1. All 345,600 visible samples agree on
  that fixture, and the 26 focused native Release tests pass with the 8 by 8 path.
- Landed: transform-size selection now keeps the signalled sizes of neighboring key blocks.
  A 16 by 8 regression packet selects 8 by 8 transforms in two adjacent blocks and matches
  all 192 visible samples against FFmpeg 9.1 and libvpx 1.15.0. The earlier decoder fails
  the new assertion. All 27 focused native tests pass with pre-ABI Release 1186.
- Landed: loop filtering for single-tile key pictures whose transforms are all 4 by 4.
  The level 24 and 32 variants change 157 and 335 of 9,216 samples respectively, with
  every output sample matching FFmpeg 9.1. The native tests also check wide edges,
  sharpness, and rejection of filter levels on larger transforms. A separate 65 by 24
  fixture exercises clipped 8 by 8 chroma reconstruction and matches all 2,352 visible
  samples. All 31 focused native tests pass with pre-ABI Release 1186.
- Landed: unfiltered single-tile Profile 0 keys also reconstruct 16 by 16 transforms.
  The 49 by 49 and 33 by 33 fixtures cover all four DCT/ADST combinations, an updated
  coefficient probability, and chroma transforms that extend into padded storage. Both
  match every visible sample against FFmpeg 9.1 and libvpx 1.15.0. Nine independent
  libvpx encodes also match FFmpeg byte for byte. All 33 focused native tests pass
  with the Linux Release compiler using the new calling convention.
- Landed: the VP9 range reader refills seven bytes at a time from an in-bounds
  eight-byte load. An independent replay matches 702,825 decisions over 1,792
  streams, including every refill alignment and short tail. Seven one-worker
  brackets with six fixtures use 3.74% less process CPU and 3.76% less elapsed
  time, with 1.63% and 1.61% median absolute A/A drift. The same-mix elapsed
  medians are 409.21 microseconds per picture before the change, 396.64 after,
  and 322.27 for FFmpeg 9.1. The canonical 96 by 64 fixture takes 129.61 versus
  137.38 microseconds after the change. Every compared picture remains exact.
- Landed: coefficient signs use the range reader's equiprobable decision.
  The bounded normalization matches all 24,512 range and code combinations and
  reaches the same end of input across short and packed refills. On the fixed Linux
  Release compiler, the six-fixture mix uses 5.86% less process CPU and 4.58% less
  elapsed time in seven winning brackets, with 1.48% and 1.52% A/A drift. Swag/FFmpeg
  9.1 elapsed medians are 127.19/137.96 microseconds on the canonical lossless key,
  420.05/343.64 on the lossy 4 by 4 key, and 621.76/455.22 on the odd 8 by 8 key.
  The integrated current Release build passes all 47 focused native tests.
- Landed: 4 by 4 and 8 by 8 DCT blocks with a single DC coefficient apply a
  constant residual with packed saturating addition. Both transform roundings
  remain, and 658,020 direct comparisons match the full kernels. In seven
  one-worker brackets, the two 320 by 192 grid fixtures use 36.35% and 53.55%
  less elapsed time with 3.06% and 2.51% A/A drift. Swag/FFmpeg 9.1 medians are
  810.29/615.01 and 442.80/347.00 microseconds per picture. The eight-fixture mix
  uses 13.84% less process CPU with 2.58% A/A drift, and all samples agree.
- Landed: lossy 4 by 4 DCT and ADST use four signed 32-bit lanes per pass, with
  a wide scalar path for larger inputs. All 131,072 direct comparisons match.
  On the current Linux Release compiler, seven brackets reduce elapsed time by
  11.55%, 10.62%, and 9.08% on the 96 by 64, 32 by 24, and 97 by 65 lossy
  fixtures, with 9.01%, 4.37%, and 4.21% A/A drift. Swag/FFmpeg 9.1 medians are
  427.95/346.41, 43.67/45.79, and 611.80/461.25 microseconds per picture.
- Landed: 8 by 8 inverse DCTs process four lanes at a time and retain the wide
  scalar transform beyond the signed 32-bit bound. All 49,152 direct cases match,
  including padding. The 128-bit kernel takes 53.56 versus 294.66 ns at the bound
  and 81.67 ns for the 256-bit prototype. The 512 by 288 and odd 319 by 193 keys
  use 38.78% and 15.74% less elapsed time in seven brackets with 12.48% and 5.30%
  A/A drift. The mixed-size 383 by 217 control changes by −3.00% against 3.28% A/A.
  Swag/FFmpeg 9.1 medians are 1,201.94/899.05, 1,922.57/2,126.75, and
  2,898.40/2,586.73 microseconds per picture. Mixed CPU falls 14.13% against 6.29%
  A/A. All compared samples agree and the integrated Release build passes 48 tests.
- Landed: the bounded 8 by 8 inverse DCT keeps its horizontal pass in signed
  words and uses pair multiply-add for vertical rotations with wide results.
  The isolated kernel takes 51.88 ns per block versus 57.88, a paired 11.86% CPU
  reduction in 20 of 21 brackets. The odd 319 by 193 key uses 7.13% less elapsed
  time against 6.36% A/A drift, with Swag/FFmpeg 9.1 taking 1,830/1,985 microseconds.
  The three-fixture CPU mix changes by −2.42% against 4.66% A/A. All compared planes
  agree, with 62 focused native tests and raw plane checks on the current compiler.
- Landed: `Swag.vecMulRoundQ15` rounds signed 16-bit SIMD products. The bounded
  8 by 8 inverse DCT uses it for four horizontal cosine operations. The isolated
  kernel takes 47.96 ns instead of 50.09, a paired 4.07% CPU reduction in 18 of
  21 brackets against 2.88% A/A drift. The three-fixture decode changes by −1.98%
  against 4.14% A/A drift, with Swag/FFmpeg 9.1 medians of 1.335/1.271 s CPU.
  All 13,056 boundary and fallback transform cases and the three raw plane oracles
  agree. Native and JIT intrinsic checks, the reference examples, and 134 focused
  native Release video tests pass.
- Landed: 8 by 8 inverse transforms that use ADST in either pass process
  four signed lanes at a time. The scalar path handles dequantized magnitudes
  above 4095. The isolated kernel takes 75.23 ns instead of 414.08, a paired
  81.70% CPU reduction in all 21 brackets against 3.47% A/A drift. The 448 by
  256 directional key with 100 bounded hybrid blocks uses 4.19% less elapsed
  time against 2.73% A/A drift. Swag and FFmpeg 9.1 take 696.01 and 486.94
  microseconds per picture. The six-fixture CPU mix changes by −0.37% against
  1.30% A/A drift. All 49,152 direct cases and 1,231,747 decoded samples agree,
  including the fallback and controls. The current compiler passes 69 focused
  native Release tests.
- Landed: the 8 by 8 inverse transform narrows rounded residuals before a
  saturating signed word add with the prediction. All 16,384 direct tests
  agree, including signed limits and untouched padding. The isolated DCT
  kernel takes 45.07 ns instead of 47.52, a paired 7.12% CPU reduction in
  19 of 21 brackets against 3.17% A/A drift. The 512 by 288 key takes
  1,066.63/882.61 microseconds for Swag/FFmpeg 9.1, with its elapsed change
  within repeat-run drift. The six-fixture CPU mix also stays within drift.
  All 1,231,747 reference samples agree and 70 native Release tests pass.
- Landed: the sixteen-sample DC-only inverse transform uses packed saturating
  residual addition. A 448 by 320 libvpx key with 831 DC blocks takes 137.90
  microseconds versus 107.19 for FFmpeg 9.1. Elapsed time falls 46.63% in seven
  winning brackets with 8.75% A/A drift. The six-fixture mix changes by −2.46%
  CPU against 6.84% A/A. All compared planes agree and 52 focused native tests pass.
- Landed: 16 by 16 inverse transforms skip horizontal rows beyond the coefficient
  scan prefix and use four signed lanes for the vertical DCT within the proven
  input range. All 8,192 direct checks match, including wide fallback and padding.
  The packed vertical kernel takes 162.14 ns per block versus 717.16 for scalar.
  In seven one-worker brackets, the 448 by 320 sparse and dense libvpx keys use
  68.97% and 23.22% less elapsed time against 2.15% and 5.86% A/A drift. Their
  Swag/FFmpeg 9.1 medians are 456.93/224.75 and 2,086.94/1,684.49 microseconds.
  The six-fixture mix uses 34.17% less CPU, with seven wins against 2.62% A/A.
  All compared planes agree and the current compiler passes 63 focused tests.
- Landed: interior DC prediction sums the complete top edge in SIMD lanes and
  reads the left edge directly. Elapsed time falls 11.02% and 18.83% on the two
  320 by 192 grid fixtures, with 5.38% and 9.15% A/A drift. The eight-fixture mix
  uses 4.39% less process CPU in seven winning brackets against 2.64% A/A.
  The combined predictor and 4 by 4 transform build passes all 45 focused
  native tests on the current Linux Release compiler.
- Landed: the internal decoder reconstructs hidden Profile 0 intra-only pictures,
  refreshes the selected slots, and returns show-existing pictures from shared
  surfaces. Six displayed pictures, including a superframe with selective refresh,
  match all 20,928 visible samples against FFmpeg 9.1 and libvpx 1.15.0. All 40
  native tests pass. A malformed coded frame preserves earlier valid refreshes.
- Landed: the loop filter records edge widths for pictures mixing 4 by 4 and
  8 by 8 transforms. In the 97 by 65 fixture, filtering changes 177 visible
  samples and all 9,539 match FFmpeg 9.1 and libvpx 1.15.0. A 32 by 24 control
  changes six samples with the same exactness. All 41 focused native tests pass.
- Landed: the internal decoder validates stationary inter pictures that use
  skipped blocks, zero motion and a single unscaled LAST reference. Refreshes
  reuse the decoded surface while keeping each coded picture's identity. Two
  fixtures match all 74,496 visible samples against FFmpeg 9.1 and libvpx 1.15.0.
  The 43 native tests include unsupported motion, truncated tiles, and reference
  rollback on failure.
- Landed: ordinary stationary inter pictures use the selected forward entropy
  context and publish probability updates after a complete decode. A four-picture
  libvpx clip and an eight-picture selective-refresh fixture match all 75,264
  visible samples against FFmpeg 9.1 and libvpx 1.15.0. All 51 focused native
  Release tests pass, including rollback on a truncated update.
- Landed: two zero bytes cover the absent update flags of a stationary lossless
  inter header. The decoder reuses the selected probabilities, including a
  nondefault context. The 52 focused Release tests cover compact input and
  truncation. Seven one-worker brackets on ordinary and resilient 128 by 96
  clips use 59.61% and 57.38% less CPU for the three P pictures, with 3.16% and
  1.49% A/A drift. Swag/FFmpeg 9.1 medians are 0.456/4.102 and 0.507/4.267
  microseconds per P picture. Key-picture initialization is outside these times.
- Landed: loop filtering handles 16 by 16 transforms, including sixteen-tap
  flat edges and clipped chroma groups. Both active levels on the 49 by 49 and
  33 by 33 controls match all 10,636 visible samples against FFmpeg 9.1 and
  libvpx 1.15.0. The directed flat-edge test checks seven samples on each side.
- Landed: single-tile Profile 0 keys reconstruct 32 by 32 DCTs and use the
  sixteen-sample loop filter on those edges. An odd 33 by 49 picture covers signed
  coefficients through scan position 1000, dequantization and cropped chroma.
  The 97 by 97 control changes 6,726 visible samples when filtering is enabled.
  Both fixtures and nine libvpx encodes match FFmpeg 9.1 and libvpx 1.15.0.
  The current native Release build passes 49 focused tests and 13 full-plane oracles.
- Landed: Profile 0 keys decode multiple tiles with separate arithmetic readers.
  Above contexts carry between tile rows and left contexts restart at tile columns.
  Lossless, lossy and filtered four-tile pictures match all 446,214 visible samples
  against FFmpeg 9.1 and libvpx 1.15.0. Filtering changes 8,055 samples, including
  pixels along both tile seams. All 55 focused native tests pass. A missing last
  tile preserves the previously decoded reference surface.
- Landed: stationary inter pictures can use multiple tiles and retain the decoded
  LAST surface. The 513 by 193 libvpx clip uses four tiles and forward entropy
  refresh, with all 595,468 visible samples exact against FFmpeg 9.1 and libvpx
  1.15.0. All 57 native Release tests pass. Empty and missing final tiles preserve
  the previous surface and permit the same packet to be retried.
- Landed: lossy Profile 0 keys apply segment quantizers in absolute or delta
  mode, and honor the segment skip flag. The existing four-tile libvpx key with
  active filtering and a directed 64 by 64 fixture match 153,600 visible samples
  against FFmpeg 9.1 and libvpx 1.15.0. All 60 focused Release tests pass on the
  current compiler, including the typed rejection of a segment filter override.
- Landed: the narrow horizontal loop filter uses packed signed sample lanes.
  Empty edges bypass dispatch, and disabled lanes keep their original samples.
  Seven Release brackets use 14.38% less CPU on the three affected fixtures
  against 6.22% A/A drift. The 320 by 192 uniform-transform fixture uses 31.46%
  less elapsed time, with Swag/FFmpeg 9.1 taking 552.24/339.45 microseconds per
  picture. The wide 32 by 32 and filter-disabled controls stay within drift.
  All samples agree and the current compiler passes 61 focused native tests.
- Landed: the narrow vertical loop filter transposes four rows into signed
  SIMD lanes and shares the horizontal threshold and adjustment calculations.
  The four affected fixtures use 10.74% less CPU and 12.01% less elapsed time
  in seven brackets, with 1.20% and 0.77% A/A drift. The varying-segment four-tile
  clip uses 5.31% less CPU, with Swag/FFmpeg 9.1 taking 936.05/442.05 microseconds
  elapsed per picture. The filter-off and wide-transform controls stay within
  their own drift. All 364,039 visible samples agree with FFmpeg and libvpx, and
  the current compiler passes 69 focused native Release tests.
- Landed: stationary inter pictures decode switchable interpolation with
  per-context forward updates. All three filters preserve the unscaled LAST
  surface at zero motion. A libvpx key and eight directed P pictures match
  7,776 visible samples against FFmpeg 9.1 and libvpx 1.15.0. All 62 focused
  native Release tests pass on the current compiler, including rollback, both
  sub-block syntax orders and compact lossless headers.
- Landed: segmented Profile 0 keys choose the loop filter level from the
  positive-side block. The masked path preserves picture-level zero, segment
  clamp order and the subsampled chroma edge rules. Five fixtures match all
  302,676 visible samples against FFmpeg 9.1 and libvpx 1.15.0. On the odd
  four-tile AQ map, each constant-level control differs from the seven-level
  decode by at least 2,252 samples. The current compiler passes 65 native tests.
- Landed: stationary inter pictures adapt entropy after decoding when parallel
  entropy mode is disabled. Partition, skip, intra and inter mode, reference,
  and switchable filter counts accumulate across tiles. Two stock libvpx clips
  and a directed adaptation sequence match 676,972 visible samples against
  FFmpeg 9.1 and libvpx 1.15.0. All 5,112 expected probabilities agree,
  including the context after a truncated refresh, and 67 focused native
  Release tests pass on the current compiler.
- Landed: Profile 0 keys decode independent tile columns concurrently and
  keep the tile rows within each column in order. With two active workers,
  five affected fixtures use 35.34% less elapsed time and 4.63% more process
  CPU. Each fixture improves in all seven elapsed-time brackets. Median A/A
  drift across those fixtures is 3.70% elapsed and 3.83% CPU. The dense
  unfiltered and filtered 513 by 193 pictures take 3.783/3.566 and 4.204/3.524
  ms elapsed for Swag/FFmpeg 9.1 with two active workers. The one-worker and
  single-column controls stay within drift. Six plane comparisons agree with
  FFmpeg and libvpx, and 70 native Release tests pass with one and two workers.
  Late entropy failures in either column preserve the previous reference and
  permit an exact retry.
- Landed: error-resilient lossless Profile 0 inter pictures can add 4 by 4
  residuals to zero-motion predictions from one unscaled LAST reference. Two
  libvpx clips and a directed coefficient-update clip match all 188,640
  visible samples against FFmpeg 9.1 and libvpx 1.15.0. All-skip pictures and
  coded blocks without coefficients reuse their plane storage. The existing
  compact resilient path changes by +2.84% CPU against 5.21% A/A drift, with
  identical planes and reference storage. Late truncation preserves the old
  reference and permits an exact retry.
- Evidence: a filtered 1025 by 193 libvpx key with four tile columns and
  two tile rows matches all 297,347 visible samples against FFmpeg 9.1 and
  libvpx 1.15.0. One, two and four active workers give the same output.
  Seven Release brackets reduce elapsed time by 41.93% at two workers and
  61.85% at four. Swag/FFmpeg 9.1 elapsed medians are 11.746/10.416,
  6.559/5.578 and 4.402/3.199 ms per picture. Four-worker process CPU
  rises 7.99% relative to one worker, against 4.38% A/A drift.
- Landed: for large multicolumn Profile 0 keys, one job filters the two chroma
  planes while the decoder filters luma. Each plane retains its own edge order.
  After seven two-worker Release brackets, elapsed time falls 13.68% on the
  varying segment-filter fixture and 6.49% on the dense two-column fixture.
  The Swag and FFmpeg 9.1 elapsed medians are 0.734/0.387 and 3.793/3.466 ms
  per picture. Process CPU changes by +5.85% and −4.58% respectively. The
  dense four-column, filter-disabled and one-worker controls stay within
  their repeat-run drift. Padded planes and all reference fixtures stay exact.
- Evidence: ordinary lossless Profile 0 inter pictures can add 4 by 4
  residuals to zero-motion predictions from one unscaled LAST reference
  when frame-parallel mode is enabled or the saved entropy context stays
  unchanged. A libvpx clip and a directed context-refresh sequence match
  102,528 visible samples against FFmpeg 9.1 and libvpx 1.15.0. Late rejection
  preserves the saved probabilities and reference surfaces and permits an
  exact retry. In seven paired one-worker brackets, the compact resilient
  control uses 7.25% less CPU against 1.48% repeat-run drift. The ordinary
  compact and dense key controls stay within drift.
- The vertical width-eight VP9 loop filter processes four rows together when segmentation
  selects per-segment thresholds. On the varying ALT_LF fixture with one worker, seven
  paired brackets reduce elapsed time by 4.8% with 2.8% same-binary drift. Swag takes
  0.900 ms per picture and FFmpeg 9.1 takes 0.439 ms. With two workers the times are
  0.650/0.424 ms and paired CPU falls 3.6% with 1.3% drift. The two-worker elapsed change
  of -1.2% and the dense two- and four-worker changes are within same-binary variation.
  All five fixtures match FFmpeg and libvpx byte for byte with unchanged padded planes.
  Native Release validation passes at one, two and four verified workers.
- Landed: the key-picture coefficient reader keeps the range decoder state in locals for a
  whole transform block, addresses the probabilities of a band and context by one pointer,
  decodes magnitudes 2 to 4 inline and leaves larger categories to one function. On twelve
  1080p key pictures callgrind counts 7.127 instead of 7.484 billion instructions (4.8%)
  with the same planes; one-core time is 100 to 105 ms per picture against 92 to 95 ms for
  FFmpeg 6.1. Coefficient reading remains 52% of the profile.
- Next: adapt coefficients in nonparallel refreshing lossless inter pictures,
  retain segmentation across inter pictures, then
  complete inter-picture syntax and use the reference slots through the existing picture/plane
  and seek contract.
  Keep unsupported intra-only paths rejected until their parsing and reference behavior are covered.
  Advertise WebM when pictures decode and retain the existing Opus/Vorbis integration.
- Done when: redistributable VP9 fixtures decode and seek with reference plane comparisons,
  malformed input respects decoder limits, audio remains synchronized, and Scope discovers the
  supported format automatically while keeping its separate binary structure viewer.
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

### std.video.015 — H.264 encoding needs rate control and 4K60 throughput

- Evidence: `encode/` writes Motion JPEG in MP4 and AVI, plus Y4M. A borrowed encoded-packet
  contract and a fragmented MP4 writer now consume H.264 access units. `H264.AnnexBAccessUnit`
  converts Annex B encoder output and extracts `avcC`. `Video.Nv12Frame` converts packed RGB and
  BGRA pictures to top-down BT.709 NV12. The portable Constrained Baseline encoder emits
  exact I_PCM macroblocks, flat intra blocks, exact integer-pixel inter copies and P-skip;
  its packets round-trip through the module and FFmpeg. In Release on the Linux test machine,
  a textured 1080p IDR took 22.8 ms and 3.15 MB, a 16-pixel vertical scroll 5.0 ms and
  97.6 KB, a static P picture 3.6 ms and 11 bytes, and a flat IDR 3.3 ms and 8.6 KB.
  A two-second software BGRA-to-NV12, H.264, full-band stereo AAC and fragmented-MP4 test
  with 120 static 1080p frames finished in 1.59 seconds; alternating two textured pictures
  shifted by 16 pixels finished in 1.66 seconds. Arbitrary textured changes still
  fall back to multi-megabyte I_PCM pictures; that path is not ready for production capture.
  `Video.FramePacer` maps monotonic arrivals to exact frame slots and reports skipped slots over
  long recordings without accumulating time rounding.
  Parallel software BGRA8-to-NV12 conversion with SIMD luma takes 1.285 ms per warmed
  1920×1080 frame and 3.819 ms per warmed 4K frame in Release, down from 2.184 and
  8.584 ms for the preceding parallel scalar path on the same fixtures. A 4K varying-color
  parity test matches every output byte against the scalar BGR8 path; a six-pixel width also
  exercises the SIMD group and scalar remainder in one row.
  A one-second synthetic 4K60 scrolling sequence with stereo AAC takes 2.07 seconds through
  software conversion, H.264 and fragmented MP4 on this machine. Real screen acquisition and
  further H.264 compression still need measurement. Exact 4×4 luma and chroma DC/AC residuals
  now compress changed macroblocks instead of falling back to raw I_PCM where possible, with
  byte-exact round trips through `Video.Reader` and FFmpeg. A sparse chroma-change profile
  encodes a 1080p picture in 12.7 ms at 65,382 bytes and a 4K picture in 51.0 ms at 263,353
  bytes on this machine. The 4K profile is still about three times slower than a 60 fps frame
  budget. A dense-changing 4K P picture now uses a cheap luma-delta classifier before
  attempting expensive exact AC coding: Release encode time fell from about 295 ms to
  71–75 ms, with a 0.46% larger packet. The other measured stress pictures kept their
  packet sizes, and FFmpeg decoded both 4K pictures byte-exactly. This is still over four
  times a 60 fps frame budget. The real X11 4K60 dynamic scene with stereo AAC took
  2.47 seconds for capture, conversion, exact H.264 and MP4, producing a 99.17 MB file;
  the earlier measurements of this scene were 2.23–2.75 seconds, so this optimization
  does not establish a whole-pipeline gain for that scene. The live encoder now accepts
  fixed QP 0–51: QP 0 preserves the exact path, while positive QP uses quantized luma/chroma
  intra and inter residuals with reconstructed references. A candidate larger than PCM still
  uses exact PCM. `Mp4.SoftwareRecording` forwards the optional QP and 1–8 parallel row-band
  slices through all three constructors, defaulting to QP 0 and one slice. Six-picture
  QP 0/28/36 recordings reopen through `Video.Reader` and FFmpeg; repeated pictures decode
  identically to their predecessors. The 64×64 MP4 probe measured 32,121 / 10,391 / 7,552
  bytes respectively.
  On the Linux test machine, a textured 1080p P picture at QP 28 has a 522,924-byte median
  packet and takes 50–63 ms; at QP 36 it has a 135,445-byte median packet and takes 39–48 ms.
  The corresponding 4K P pictures take 200–229 ms at 1,920,587 bytes (QP 28), and
  147–186 ms at 359,130 bytes (QP 36). Three-picture stress sequences round-trip through
  `Video.Reader`; QP 28 luma PSNR stays above 36.17 dB and QP 36 above 31.49 dB on these
  fixtures. Repeating unchanged raw input after a lossy P previously recoded residuals against
  the reconstructed reference; the input cache now emits 11-byte P-skip packets for P2–P4,
  lowering the 4K QP 28 median from 635,442 bytes/166.3 ms to 11 bytes/12.94 ms without
  changing Reader output. FFmpeg also decodes the quantized four-picture H.264 probe.
  On the X11 4K60 dynamic scene with stereo AAC, fixed QP 28 initially took 10.27–11.05
  seconds for capture, conversion, H.264 and MP4 and produced 53.60 MB. Uniform-DC and
  CAVLC shortcuts plus four parallel slices brought this to about 4.17 seconds and 51.35 MB,
  with 44.64 dB luma PSNR on the final picture. Residuals against a shifted reconstructed
  reference further reduce the same scene to 3.88 seconds and 21.89 MB at QP 28, with
  45.40 dB final-frame luma PSNR; QP 36 takes 3.71 seconds and 10.06 MB, at 38.10 dB.
  FFmpeg decodes all 60 QP 28 pictures without errors and measures 44.61 dB mean luma PSNR
  against an exact recording. The same four-slice scene at exact QP 0 takes 1.37–1.51
  seconds and 7.78 MB with the one matching (−16,−8) vector. On this machine, two slices
  take 4.75 seconds at QP 28, while eight take 3.85 seconds; four and eight are close.
  A direct inter-CBP lookup replaces a 48-entry scan: the lookup alone falls from 166.6 to
  6.7 ms over 10.8 million operations weighted by the scene's actual patterns, with identical
  bitstreams. A proven zero-coefficient bound halves the luma quantizer's cost on sampled
  moving-tile blocks (9.35 to 4.85 ms over 102,400 calls), without changing coefficients or
  reconstructed pixels across QP 0–51. Whole-capture timings remain noisy and have not
  established an additional end-to-end gain from these two shortcuts.
  A four-lane 4×4 SIMD SAD prototype preserves all measured sums but is 83% slower
  than scalar on 16,384 blocks. A bounded-SAD shortcut preserves byte-identical
  packets and FFmpeg-decoded YUV on the encode workload, but its seven paired
  triplets are 1.20% slower at the median (the candidate-only median is 3.40%
  slower); neither encode candidate is retained.
  In this scene QP 28 video totals 21.86 MB versus 7.75 MB at exact QP 0; a color wrap in the
  flat background makes one QP 28 P picture 1.73 MB. Fixed QP is not yet a useful bitrate
  guarantee, even on a regular screen animation.
  For QP 28, a bounded quantized Intra16x16 candidate in P slices now restores flat regions
  whose lossy reconstructed borders prevent the empty intra form. A flat-source luma shortcut
  and a chroma DC shortcut keep the quantizer's output byte-identical. The chroma shortcut
  halves its isolated 200,000-call cost. The same X11 4K60 scene with four
  slices took 2.40–2.93 seconds across earlier measured runs for capture, conversion, H.264 and MP4.
  A portable row-comparison shortcut for complete flat macroblocks then reduced a paired
  run from 2.514 to 2.340 seconds with a byte-identical MP4; the Video suite passed
  310/310 tests and FFmpeg decoded 60/60 pictures. Direct quantization of the one
  nonzero Intra16 luma DC coefficient then cut its flat-block microbenchmark by 35%
  at QP 28 and 36 and moved one app run from 2.340 to 2.289 seconds with the same
  size and PSNR. A single-DC CAVLC path for proved flat P Intra blocks then moved
  a paired run from 2.301 to 2.229 seconds with the same AAC version and a
  byte-identical MP4. The final file is 4.159 MB after separate AAC section savings
  and reaches 48.41 dB final-frame luma PSNR.
  The largest previous P packet falls from 1.73 MB to 81 KB. The flat P Intra path
  also supports QP 36 after an isolated Reader regression: the earlier path took
  3.55–3.73 seconds, 10.06 MB and 38.10 dB on this scene; the new 4K60 app
  run took 2.214 seconds, 3,180,677 bytes and 40.26 dB. FFmpeg decoded all 60 H.264
  pictures and the AAC track. Reader decoded the last QP 36 picture in isolated runs
  at one, two and three workers (1/1, 6/6 and 6/6). A previous app verification stall
  was not reproduced in isolation; the separate intermittent app/Reader stall remains.
  On two QP 28 P frames with about 28,000 accepted flat Intra blocks each, temporary
  per-slice instrumentation attributed 10.6–13.5 ms CPU to luma quantization,
  7.3–9.3 ms to chroma, 6.0 ms to result copies, 5.1–5.2 ms to classification
  and 3.8–3.9 ms to CAVLC, summed across four slices rather than wall time.
  Skipping unused luma AC copies did not improve complete app timings consistently
  in paired QP 28/36 runs, so that experiment was removed.
  These profiles remain above the 16.7 ms per-picture budget. One exact 4K IDR can still
  occupy about 12.5 MB; at 60-frame GOP spacing this alone implies roughly 100 Mb/s at 4K60.
  Quantized intra reduces a 4K textured IDR to 336 KB at QP 36 in one fixture (39.44 dB
  luma PSNR), but another fixture yields 2.21 MB (30.58 dB); both decode in FFmpeg. The
  IDR also takes longer to encode than its PCM counterpart on both fixtures.
  `H264.RateControl` now computes a fractional picture budget and bounded QP steps from
  observed packet sizes, but it is internal and not connected to the recorder.
  `H264.Encoder.repeatPrevious` now writes a P-skip picture for an explicitly held frame,
  while still writing an IDR at the configured interval. In a Release 3840×2160 probe,
  a held picture took about 5 µs and 11–53 bytes with one or four slices, versus
  31–57 ms for the changing P picture; Reader decoded the held picture identically
  in exact and quantized tests. This saves work for missed capture slots, not for
  fresh pictures that happen to be visually unchanged. The encoder now compares fresh
  input with its preceding source picture before macroblock analysis. In a Release
  3840×2160 probe, a fresh but identical picture took 1.2–1.6 ms and emitted the same
  11–53-byte P-skip packet, while the changing P picture took 39–73 ms.
  `regionMotion` now compares each luma region with the preceding source picture before
  building row/column motion profiles. On a deterministic 1080p30 QP 28 clip with a moving
  384-pixel tile over an unchanged textured background, five paired Release runs had a median
  8.3% encode-time reduction (group medians were 303 and 282 ms); a 12-picture 3840×2160
  localized-motion run fell from 718,592 to 528,148 µs (26.5%). Packet bytes, MP4 bytes,
  decoded hashes, PSNR and SSIM all matched. Six paired all-changing 1080p30 controls had a
  2.0% median slowdown;
  one pair was 23.6% slower, while the other five ranged from essentially equal to 13.1%
  slower. These codec-only synthetic results have substantial run variation and do not claim
  a physical-display capture throughput gain.
  The X11 4K60 integration stress test now also has a fixed-background mode that moves four
  512×512 tiles. On a 3840×2160 Xorg virtual root at QP 28, 60-frame capture/encode/MP4 time
  fell from 3.42 to 2.64 seconds with four slices (22.8%), and from 3.15 to 2.64 seconds
  with eight (16.2%). Within each slice count, baseline and optimized MP4 files were
  byte-identical (401,320 and 1,001,609 bytes respectively), with identical decoded hashes
  and luma PSNR (49.89 and 47.64 dB). The timer includes X11 root readback, conversion,
  H.264 and MP4; painting and AAC are reported separately. This validates the software
  capture path on a virtual display, not a physical Windows desktop.
  An incremental exact-YUV region check now also skips the repeated per-macroblock source/reference
  comparisons when every luma and chroma sample in a region is unchanged. In alternating
  baseline/candidate/candidate/baseline 4K X11 static-background runs at QP 28 and four slices,
  capture/encode/MP4 averaged 3.71 seconds before and 2.79 seconds after (24.8% faster); all four
  output MP4s were byte-identical (401,320 bytes, SHA-256 `e760ca2c...022fd99d`) with identical
  decoded pictures and 49.89 dB luma PSNR. A full-screen changing 4K pair was 3% slower with the
  candidate, within observed run variation. A 1080p chroma-only control averaged 9% slower because
  it scans chroma across a luma-unchanged region before falling back to per-macroblock checks.
  The gain therefore applies to regions unchanged in all three planes; it does not establish a
  general throughput gain for changing scenes. Focused Release H.264 tests passed 8/8.
  Motion search now stops accumulating a candidate SAD once its partial score reaches the
  strict winner bound; losing candidates cannot change the selected vector or output. Focused
  Release H.264 tests passed 9/9 with this change. On a
  1080p30 code-window scroll clip at QP 28/four slices, alternating baseline/candidate runs
  averaged 364 to 325 ms (10.7% faster). Packet and MP4 sizes, decoded hashes, PSNR and SSIM
  matched exactly. On a scaled-up 4K screen-content clip the candidate was effectively even
  (503 vs 502 ms); on a changing full-screen 4K control it was 2.8% slower, within run
  variation. These results are workload-dependent and the encode-only benchmark does not
  establish a capture-cadence gain for a physical display.
  Advancing the two row pointers directly through the bounded SAD loop lowers CPU time
  by 5.23% on 1080p camera and 14.27% on the 4K test pattern across seven one-worker
  A/B/A brackets at QP25. The identical-binary brackets give +3.98% and −6.24%.
  The 4K camera and desktop controls vary by less than 3%. All 552 regression MP4
  pictures and reconstructed planes remain identical. Sixty-six encoder and rate
  control tests pass in native Release.
  After a motion search step that fits the reference bounds, three hexagon vertices
  have already been tested. Testing the other three reduces paired CPU time by 12.22%
  on 1080p camera and 9.09% on the 4K pattern in nine one-worker QP25 brackets.
  The identical-binary brackets give +13.90% and +3.04%. A first 4K camera pass
  improves by 10.56%, while the confirmation varies within the control spread.
  All 552 regression MP4 pictures and reconstructed planes remain identical.
  BGRA-to-NV12 conversion now reuses its two packed SIMD loads to calculate adjacent 2×2
  chroma blocks together. Two idle paired Release runs reduced conversion time per frame by
  a median 15.5% at 1080p (1,247/1,071 to 1,047/912 µs) and 23.6% at 4K
  (5,836/4,613 to 4,521/3,466 µs). The existing integer coefficients, rounding and clamp
  are unchanged; 4K BGRA/BGR output parity and edge cases pass byte-for-byte checks. Focused
  NV12 Release tests passed 10/10, including the 1080p and 4K conversion stresses. These are
  conversion-only gains, not complete-recording cadence measurements.
  On the same virtual root with a changing full-screen background, two QP 28 runs per slice
  count measured median video capture/encode/MP4 time of 8.01 seconds for four slices and
  7.45 seconds for eight (6.9% faster). Eight slices emitted 3.43 MB at 46.17 dB luma PSNR,
  against 2.98 MB at 43.75 dB with four; both passed with no repeated slots. This unpaced
  synthetic run is below 60 fps and does not establish physical-display cadence.
  At QP 22, one run per slice count took 8.82 seconds with four slices and 8.14 with eight
  (7.6% faster); the four-slice output was 2.94 MB at 54.74 dB, and the eight-slice output
  3.78 MB at 52.85 dB. Rate and quality changes with slice count are content-dependent.
  On that localized 1080p clip at QP 28, Swag emitted 871 KB of packets at 39.50 dB luma
  PSNR; x264 Baseline/veryfast at fixed QP 28 emitted 732 KB at 39.95 dB, while
  x264 Baseline/ultrafast at CRF 28 emitted 954 KB at 40.42 dB. CRF is not equivalent to QP,
  and x264's measured process time includes startup and muxing while Swag's timer covers only
  encoding; these are rate-quality references, not direct speed ratios.
  On the 12-picture 4K localized-motion clip at QP 28, Swag emitted 3.32 MB at 39.96 dB
  luma PSNR; x264 Baseline/veryfast at fixed QP 28 emitted 2.69 MB at 40.16 dB, and
  Baseline/ultrafast at CRF 28 emitted 3.40 MB at 40.52 dB. Swag's encode-only timer was
  552 ms and x264's process took 317 ms, but those timings include different stages and are
  not directly comparable.
  On a scaled 1080p30 desktop-code scroll at QP 28, Swag emitted 224 KB at 43.90 dB luma
  PSNR and 0.9949 luma SSIM. x264 Baseline/veryfast at fixed QP 28 emitted 245 KB at
  43.27 dB/0.9948; Baseline/ultrafast at CRF 28 emitted 392 KB at 43.72 dB/0.9941.
  High/veryfast CRF 28 emitted 129 KB at 39.32 dB/0.9924. QP and CRF are not equivalent,
  and x264 process time includes startup and muxing while Swag reports encode-only time.
  Screen recording in Swag Capture (app.capture.011) needs a modern
  codec at 4K and 60 frames per second, while the module already decodes H.264.
  A deterministic four-slice stress case now measures 100 alternating 4K P pictures at
  QP 18 and 28. On a Windows run with lower contention, QP 18 took 3.79 seconds and emitted
  28.49 MB; QP 28 took 4.00 seconds and emitted 15.33 MB. A preceding run under
  concurrent load took 8.03 and 30.39 seconds, so fixed QP is a size choice, not a
  reliable latency control.
  Reusing per-slice scratch storage took 4.02–4.19 seconds against 4.11 seconds with
  local arrays on one Windows checkout, with identical 15.33 MB packets. The difference
  is below run variation, so that scratch experiment was removed. Direct, persistent
  per-slice motion, PCM and residual arrays now avoid allocating those tables for every
  picture. A later Release 3840x2160 on/off/on run took 2.726/2.920/2.753 seconds for
  100 changing QP 18 P pictures and 2.799/2.972/2.786 seconds at QP 28, with the same
  packet byte counts. The 42 focused H.264 functional tests and two 4K stress tests passed;
  a 30-second full-desktop Swag Capture file decoded 901 pictures without missed slots.
  The earlier scratch attempt exchanged local arrays; this version accesses encoder-owned
  arrays directly, and the measured gain is confined to this workload.
  Reusing `regionMotion`'s four profile arrays across regions within each slice preserves
  output on 300 4K QP 25 frames with four slices. Five Release A/B/A triplets measured paired
  median changes of −4.48% wall and −4.22% CPU; B was faster in four of five wall pairs and
  all five CPU pairs. All 15 packet/MP4 CRCs and decoded Y/U/V plane hashes matched; A/A
  median absolute deviations were 2.22% wall and 0.47% CPU.
  Film content was the worst case of that quantized path: a 245-second Swag Capture recording of
  a film playing in a 2664×1078 area at QP 18 came to 1.47 GB, about 48 Mbit/s, and fourteen
  steps of quantization only halved the stream: the cost was in prediction, not in residual
  precision. Positive QP now runs a separate coder (`encode/h264/lossy.swg`) that replaces every
  quantized-path figure above: Intra_16x16 and Intra_4x4 prediction, one quarter-sample vector
  per macroblock found from neighbours, a per-region translation estimate, long jumps and a
  hexagon search, P-skip, dead-zone quantization with coefficient elimination, in-loop
  deblocking, and edge macroblocks coded like the rest instead of raw. It predicts from the
  decoder's own `Frame`, and FFmpeg rebuilds its reference bit for bit. On three one-second
  clips of that film (dark, bright, mixed) with eight slices in Release, QP 26 first gave 3.5,
  4.3 and 3.0 Mbit/s at 46.3, 43.7 and 46.0 dB luma PSNR, against 18.9, 48.1 and 30.0 Mbit/s at
  47.4, 44.5 and 46.4 dB before. x264 at baseline, veryfast and QP 26 reaches 3.0, 4.1 and
  2.5 Mbit/s at 47.6, 43.9 and 46.4 dB: at equal PSNR that first coder needed 35% more bits.
  x264's own statistics showed why: in predicted pictures it codes 11–13% of the macroblocks
  as Intra_16x16, smooth areas whose light changed, and nearly no inter residual. The intra
  and inter choices are now made on Hadamard-transformed differences, a predicted picture
  tries Intra_16x16 against every inter macroblock that is not at rest, and key pictures are
  coded three steps finer. QP 26 now gives 3.3, 4.6 and 3.0 Mbit/s at 47.8, 44.2 and 46.7 dB,
  8% above x264 at equal PSNR with eight slices and 4% with four; one slice is level with it.
  Measured and rejected: skipping every macroblock whose residual at the skip vector quantizes
  to nothing (7% fewer bits, half a decibel lost, a net loss), a bonus for the skip vector,
  and pruning the slanted Intra_4x4 modes. A region estimate sampled every fourth row and
  column misses fine periodic detail. One slice takes about 50 ms on a 2664×1078 picture:
  the region estimate, the motion search and intra coding are the three largest shares.
  A native x264 comparison now times encoding and drain from the same NV12 input before muxing.
  At equal measured luma PSNR, Swag Baseline uses 20.5% fewer bytes on a scrolling desktop and
  6.7% fewer on changing tiles than x264 Baseline/veryfast, and 13.4% more on an animated test
  pattern and 4.9% more on a camera clip. The camera gap rises to 24.2% against x264 High/veryfast.
  Against the shared Baseline profile, x264 veryfast is 2.21-2.61 times as fast at QP 25
  across seven repeats per clip. The remaining opportunity is primarily encode throughput,
  especially the region estimator and the cost of scoring intra and motion candidates. With
  packed Intra_4x4 prediction and scoring, the 1080p camera clip takes 27.91 ms per picture
  against 16.87 ms in x264 Baseline veryfast, and the 4K pattern takes 35.63 ms against 22.31 ms.
  Both comparisons use the same NV12 input, QP 25, three workers and four slices.
  Packed column profiles and
  Hadamard scores cut median paired encode wall time by 11-20% across the four 640x360
  clips, with bitstreams unchanged. The High profile also exposes
  compression headroom from coding tools unavailable in Baseline.
- Evidence: the lossless slice writer scans long payloads for emulation-prevention triplets
  and copies uninterrupted spans in one call. The lossless NV12 comparison against x264
  veryfast High 4:4:4 Predictive preserves every decoded 4:2:0 sample. On one core, the
  camera clip drops 32.7% in paired CPU time to 26.49 ms per picture versus 67.73 for x264.
  The desktop and gradient clips improve by 10.5% and 11.3%. The 4K synthetic clip has a
  3.9% paired CPU reduction and flat wall time in the final run. All 552 regression
  pictures retain their Swag MP4 bytes and three plane hashes.
- Landed: the QP-0 chroma exactness check uses the packed inverse 4x4 transform
  when the coefficients bound both passes to signed 16-bit lanes. Larger
  coefficients keep the wide check. Seven single-worker brackets reduce paired
  CPU time by 11.55% on 1080p camera, 12.15% on the 4K pattern, and 5.29% on
  the camera clip upscaled to 4K. Same-binary controls vary by +5.60%, −4.63%,
  and +3.54% respectively. All 552 regression packets and reconstructed
  pictures remain exact, and the 66 focused native Release tests pass.
- Evidence: a follow-up lossless comparison with Release compiler `e5e32c3bae` uses
  seven paired runs on one worker, four slices, and identical NV12 inputs. Swag
  and x264 veryfast preserve every 4:2:0 sample. On twelve 1080p camera pictures,
  Swag encodes in 23.63 ms CPU per picture and x264 in 71.52 ms, with 37.22 and
  4.72 MB of packets. On eight pictures from the same camera clip upscaled to
  4K, times are 115.42 and 239.61 ms and packet sizes total 97.43 and 8.11 MB.
  The lossless speed advantage leaves a substantial lossless compression gap.
- Evidence: on twelve 1080p camera pictures at a matched 44.92 dB luma PSNR,
  Swag encodes in 43.63 ms CPU per picture, x264 veryfast Baseline in 27.29 ms,
  and x264 veryfast High in 51.88 ms. The corresponding bitrates are 7.79, 7.03,
  and 4.91 Mbit/s. At 47.42 dB on eight camera pictures upscaled to 4K, times are
  169.51, 104.37, and 191.71 ms at 18.04, 17.28, and 13.85 Mbit/s. These are
  interpolated from four fixed QPs and five one-worker runs per point with the
  same NV12 source and four slices. At a shared 17.29 Mbit/s, the 4K luma PSNR
  is 47.28, 47.62, and 49.47 dB in that order.
- Evidence: a dedicated four-core replay uses four slices and the same NV12
  input in both encoders. In seven lossless pairs, Swag and x264 veryfast
  High 4:4:4 Predictive give wall medians of 10.80 and 22.66 ms per 1080p
  camera picture and 50.08 and 79.52 ms when the camera clip is upscaled
  to 4K. The decoded samples are exact and the packet sizes retain the
  one-worker compression gap. Taking five runs at each of four fixed QPs,
  the 44.92 dB luma 1080p point gives wall times of 18.77, 10.41 and 22.12 ms
  for Swag, x264 veryfast Baseline and x264 veryfast High respectively.
  At 47.42 dB on the 4K camera clip the times are 56.25, 34.97 and 92.67 ms
  with bitrates of 18.04, 17.28 and 13.85 Mbit/s.
- Evidence: the same quality and lossless checks rebuilt from Release compiler
  and library `d5febf006c` confirm 20 exact lossless camera pictures. At four
  workers and four slices, the 1080p and upscaled 4K clips take 20.76 and
  47.42 ms wall time per picture for Swag versus 37.63 and 96.46 ms for
  x264 veryfast High 4:4:4 Predictive. At matched 44.92 dB on 1080p, wall
  times are 28.29, 15.28, and 35.82 ms for Swag, x264 Baseline and High.
  At 47.42 dB on the upscaled 4K clip, they are 79.75, 42.39, and 103.23 ms.
  At the common 17.29 Mbit/s, luma PSNR is 47.28, 47.62, and 49.47 dB.
  Four QPs, five runs per point, four workers, and identical NV12 inputs.
- Evidence: the rebuilt Release compiler and library `d5febf006c` reproduce
  the four-worker H.264 encode comparison on twelve 1080p and eight upscaled
  4K camera pictures. QP0 output samples match x264 veryfast High 4:4:4
  Predictive exactly. At matched 44.92 dB on 1080p, wall times are 28.29,
  15.28, and 35.82 ms per picture for Swag, x264 Baseline and High. At
  47.42 dB on the 4K clip, they are 79.75, 42.39, and 103.23 ms. At
  17.29 Mbit/s, the interpolated luma PSNR is 47.28, 47.62, and 49.47 dB.
  Four QPs, five runs at each point, four workers, and four slices.
- Evidence: the 24 long motion probes protect scrolling desktop detail. Removing
  them lowers luma PSNR from 39.51 to 37.57 dB at a matched 0.633 Mbit/s. At
  44.92 dB on the 1080p camera, CPU time drops from 49.81 to 43.82 ms per
  picture, versus 30.75 ms for x264 veryfast Baseline. On the camera clip
  upscaled to 4K, times remain near 200 ms at 47.42 dB. A separate prefilter
  keeps long candidates with a similar center row in the previous source.
  The desktop loss falls to 0.16 dB, with 4K camera CPU time rising from
  159.18 to 166.04 ms at equal luma PSNR in that sweep. Both experiments
  use four quantizers and three one-worker rotations on each of five clips.
  FFmpeg decodes both Swag variants to the planes reconstructed by their encoders.
- Evidence: pairing opposite halves in the bounded SAD of a full block
  preserves bytes and reconstructed samples in 22 MP4 regression cases.
  The 1080p camera's initial 12.99% CPU reduction falls to 1.59% in nine
  isolated brackets. Three of the nine improve after control correction.
- Experiment: SATD, chroma-SAD, 16-column interpolation and packed
  `lossyForward4x4` rearrangements preserve bitstream and reconstruction hashes
  but show no repeatable gain against A/A; continue with a different profiled
  encode kernel.
- Experiment: removing the per-picture reset of lossy macroblock motion,
  skip and mode metadata, while treating inter neighbors as Intra DC during
  4x4 mode prediction, preserves all 60 MP4 pictures and packet bytes exactly
  against FFmpeg 7.1.5. Seven one-worker 1080p QP 25 A/B/A triplets put the
  candidate at +1.93% median encode time, slower in four of seven; median
  absolute A/A variation is 3.20%. Reject this reset-elision candidate.
- Experiment: reusing the already measured zero-vector SAD for the first
  H.264 motion-search candidate preserves all 21 MP4 output hashes, packet
  CRCs and Reader Y/U/V CRCs across seven 1080p QP 25 A/B/A triplets. FFmpeg
  7.1.5 confirms the same decoded planes on all 60 pictures. The candidate is
  0.52% slower at the paired median, with four wins; median absolute A/A
  variation is 1.90% and two baseline pairs drift by 12.74% and 18.93%.
  Reject this candidate as indistinguishable from noise.
- Experiment: retaining per-slice packet buffers on each H.264 Encoder and
  clearing only their used length preserves all 21 1080p QP 25 MP4 hashes,
  packet CRCs, Reader Y/U/V CRCs and FFmpeg 7.1.5 frame hashes. Focused QP0/
  QP28 tests pass for one, two and four slices. Seven one-worker A/B/A
  triplets put the candidate 1.92% slower at the paired median (two wins);
  median absolute A/A variation is 3.62%. Reject this candidate as noise.
- Experiment: strict incumbent-bound cutoffs in the vertical and horizontal
  `regionMotion` scans preserve packet and reconstructed-plane hashes across 60- and
  180-picture workloads. Across 21 A/B/A triplets, the candidate wins 18, but the
  median gain of 2.71% stays below the 3.66% median absolute A/A drift; do not retain it.
- Experiment: sharing Cb/Cr motion-compensation geometry through `mcChromaPair`
  preserves all 180 1080p QP 25 packet and Reader Y/U/V CRCs; baseline and candidate
  MP4s also have identical FFmpeg 7.1.5 `framemd5` hashes. Seven one-worker A/B/A
  triplets put the candidate 0.23% slower at the median with two wins; median absolute
  A/A drift is 3.65%. Reject this encoder candidate as indistinguishable from noise.
- Experiment: skipping repeated clamped motion vectors in the 24 long jumps of
  `searchMotion` preserves identical 180-picture MP4 bytes, packet and Reader
  plane CRCs, and FFmpeg 7.1.5 frame hashes. Seven one-worker A/B/A triplets put
  the candidate 0.84% slower at the median with three wins; median absolute A/A
  drift is 1.28%. Reject this candidate.
- Next: profile the region estimator, motion search and intra scoring on the same
  mixed 1080p input. Choose a new optimization by executed work and retain it only when
  matched A/B/A measurements show a gain beyond control drift without a workload regression.

  code one slice in parallel waves, decisions first and bits after, to drop them. Vectorize the
  remaining region estimator and the forward 4x4 transforms; zero-residual guards have not beaten
  A/A noise, and the scalar transform unroll adds spills. Then 8×8 and 16×8
  partitions, which x264 uses on 2–5% of these macroblocks, and a trellis or adaptive dead
  zone; CABAC needs the Main profile. Give the exact QP 0 path the same motion search.
  The app allows eight slices up to 4096 pixels and four above that, where downscaled desktop
  readback also needs CPU. In a 10-picture 4K testsrc Release benchmark, eight slices encoded
  17–30% faster than four, with under 0.5% file-size and 0.01 dB luma-PSNR differences. A scaled
  two-screen live recording instead lost 363 slots with eight slices in one run and none with
  four in a later run under varying load. Remeasure 1080p60 and 4K60 capture with concurrent
  readback; codec-only timing does not choose the end-to-end slice count.
  `Mp4.SoftwareRecording` now accepts an optional `SoftwareVideoRateControl` with a target rate,
  reservoir capacity and bounded QP range. It feeds each completed packet's byte count and exact
  frame-slot duration back into the controller, exposes the chosen QP and cumulative H.264 packet
  bytes, and prevalidates budget arithmetic before encoding. Focused tests cover QP adaptation and
  bounds, repeated capture
  slots, and a finalized fragmented MP4. This controls average rate; it cannot bound one packet or
  guarantee a file size when even QP 51 falls back to PCM, and the recorder has no scene-cut
  detection. Treat a failed MP4 packet submission as terminal or make submission transactional.
  The scene-transition comparison measures 43.34 dB luma PSNR at 1.502 Mbit/s for Swag
  and 44.52 dB at 1.421 Mbit/s for x264
  on the same input. Preserve the measured rate accuracy while improving bit allocation.
  Remaining work includes exposing per-frame encode latency and dropped-frame counters and
  meeting the 1080p60/4K60 capture target.
  Use a platform encoder only if the software path cannot meet the required profile; do not add an
  external codec library for a capability that can be implemented in Swag.
- Done when: captured 1080p60 and 4K60 sequences produce playable H.264 files at useful
  bitrates, the module's decoder and a reference player both read them, and the recorder reports
  rate control, encode latency and dropped frames.
- Related: app.capture.011, std.video.016, platform.portability.099

### std.video.016 — Fragmented MP4 needs timed metadata and indexed playback

- Evidence: `Video.Writer` still drives one `IEncoder` that owns both codec and container, and
  its MP4 path writes Motion JPEG with the sample table at the end. A separate
  `Mp4.FragmentedWriter` now accepts length-prefixed H.264 packets with decode and presentation
  times, groups video and AAC packets per track into bounded `moof`/`mdat` pairs (one packet per
  fragment by default), and flushes completed fragments. FFmpeg reads grouped video with two AAC
  tracks and a file stopped at a fragment boundary. `Video.Reader`
  scans samples in video and AAC-LC audio fragments and recovers completed frames and sound packets
  when the final fragment or final index is cut. The writer has one video track, up to four sound
  tracks, and an optional 64-bit `mfra`/`tfra` key-frame index written with bounded memory through
  temporary disk storage. It reports submitted video and audio packet counts, track end times,
  and bytes written after completed groups, so a recorder can monitor duration and size.
  `Mp4.FragmentedWriter.resume` scans the
  complete media prefix and continues a stopped file, retaining the video and AAC clocks and
  replacing an old or incomplete final index. `Mp4.FragmentedIndex` reads a completed file's
  final index from its tail and locates key frames with binary search.
  `Mp4.FragmentedPacketCursor` walks compressed video and AAC packets one fragment at a time with
  a bounded sample window. It reads payload only on request, reports each packet's fragment
  location and the last complete media boundary, and can start at an indexed video key frame.
  `Mp4.summarizeFragmentedRecording` reports packet counts, track decode-time endpoints, the
  last complete media boundary, and an interrupted tail through the same bounded cursor.
  `Mp4.rebuildFragmentedIndex` trims an incomplete final box or prior index and writes a new final
  index from a bounded temporary spool. A sparse 64-bit offset stress test places a decodable
  indexed fragment beyond 4 GiB. `Video.Timebase` converts absolute timestamps between integer
  clocks without per-packet rounding drift; AAC cuts use it to map
  video boundaries to sample clocks. `Mp4.planVideoTimeRanges` maps requested decode-time
  intervals to key-frame packet ranges with a bounded fragment scan. Software H.264 and AAC
  packets now round-trip through this writer and `Video.Reader`, and FFmpeg plays the file. A
  test starts video one AAC priming packet after audio; `Video.Reader` trims exactly 1024 decoded
  samples and aligns the audible signal. `Mp4.SoftwareRecording` now applies that video offset,
  buffers arbitrary PCM chunks, and finalizes the H.264/AAC file; a simulated lost microphone
  block round-trips as silence in the decoded MP4. The facade can now encode up to four
  separate sound tracks with aligned audible time zero; a two-track test decodes microphone
  and system sound and verifies correlation with their distinct input tones. A one-second
  1080p60 stress test with four sound tracks encodes 60 pictures and 192 AAC packets in
  0.517 seconds in Release on the Linux test machine, and all four tracks reopen at the
  expected sample position. A 44.1 kHz integration test found that rounding the 90 kHz video
  preroll upward removed 1025 AAC samples; the facade now chooses the preceding video tick,
  verifies that the clock can still identify exactly 1024 priming samples, and rejects a
  timescale too coarse to do so. `SoftwareRecording.createVideoOnly` now writes a playable
  video track with no empty AAC track and no priming when sound is unavailable or disabled.
  On finalization, the writer now publishes standard edit lists from reserved `free` boxes;
  `Video.Reader` applies AAC priming and trailing trim and reports the exact source frame count,
  including partial final packets at 44.1 and 48 kHz. Completed fragment prefixes remain
  readable before finalization. FFmpeg applies leading AAC edits but still exposes up to 1023
  padded samples at the end of fragmented MP4. Independent PyAV decoding of the two-hour fixture's
  89-picture tail returns 142976 samples instead of 142400 after a packet-copy trim; full software
  conversion returns 143360. Native decoding returns exactly 142400 in both cases. The writer has no timed metadata
  tracks; `Video.Reader` still scans fragments to build its frame table when opening a file.
- Next: add timed metadata tracks with interleaving, and extend `Video.Reader` to those tracks.
  Make finalized AAC end boundaries portable to reference players, checking a final nonfragmented
  publication/index or packet discard metadata rather than changing the user's selected picture range.
  Retain the resumable prefix and byte-identical compressed interiors.
  Use the final key-frame index for fast seeks without scanning a long file. Keep 64-bit offsets
  and a timescale that does not accumulate rounding. Keep the current single-stream writer as a
  facade.
- Done when: a recording with video, two sound tracks and a metadata track plays in the module's
  decoder and in reference players; a file cut at any fragment boundary still plays to it; and a
  synthetic four-hour, multi-gigabyte stream seeks to any instant from its index while the muxer's
  memory stays flat.
- Related: std.video.015, std.video.017, std.audio.015, app.capture.011, app.capture.013,
  app.capture.034

### std.video.017 — Packets cannot be copied between files

- Evidence: `Mp4.FragmentedPacketReader` now exposes demuxed H.264 and AAC-LC packets with their
  source track timestamps and decoder configurations. A video and two-sound-track remux preserves
  packet bytes and times without decoding. `Mp4.copyVideoRanges` joins selected closed H.264 groups
  on key frames using two progressive fragment-header passes and bounded memory. `Mp4.copyRanges`
  also uses those passes to join AAC-LC tracks, with cumulative rounding to whole AAC
  packets; a six-join test keeps the audio within half a packet of video time at every join.
  Both replace the output only after it is complete. `trimSoftwareRecording` additionally performs
  a single frame-exact cut with sample-exact AAC presentation edits in the native reader, preserving
  transform preroll and existing edits across repeated cuts. The multi-range join APIs still use
  packet-granular AAC, and the writer has no timed metadata track.
- Next: add timed metadata to the packet path when available, and extend exact audible edits to
  multi-range joins without accumulating rounding or exposing each retained preroll passage.
- Done when: a recording cut into kept ranges on key frames produces a file whose packets are
  byte-identical to the source's, with continuous timestamps and sound in sync across each join.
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

### std.video.020 — Keep H.264 pixel kernels in the narrowest profitable lane shape

- Evidence: H.264 kernels widen byte samples to 16-bit lanes even where the operation has a byte-lane form in the SIMD API and backend. This halves the samples processed per vector; the luma six-tap filter already fuses loads with widening, so rewriting it may trade instructions for register pressure.
- Validated: the strong luma deblock kernel uses 16 unsigned byte lanes for the
  threshold tests and six filtered rows. Correcting the parity of rounded
  averages preserves every weighted result. The body shrinks from 1,685 to
  1,267 bytes. Seven same-binary kernel brackets take 34.75 to 31.29 ns CPU per
  edge, a paired reduction of 9.84% against 1.95% A/A variation, with six wins.
  The matched one-worker Release builds on `ca90b97011` match FFmpeg 9.1 on all
  120 High and 48 six-slice 4K camera pictures. The integration passes 171
  Video native Release tests. Seven camera brackets reduce
  CPU by 1.44% and elapsed time by 1.73%, with six wins and 0.64% CPU A/A
  flank variation. Camera CPU is 36.49 to 36.11 ms per picture, with FFmpeg at
  22.00 ms. High CPU changes by −2.64% against 3.53% A/A, with 6.42 ms per
  picture against 4.73 ms for FFmpeg.
- Sharing the packed boundary strengths accelerates weak-lane dispatch and
  strong-lane filtering. Relative to the byte kernel, nine same-binary
  brackets reduce CPU by 30.60% for all strong lanes, 13.49% across mixed
  strengths, and 29.32% with inactive lanes. A/A variation is 3.32–3.76%.
  The matched Release builds on `03414605fe` agree with FFmpeg 9.1 on all 168
  High and camera 4K pictures, and 143 integration tests pass. Across seven
  camera brackets, CPU changes by −2.31% against 1.52% A/A flank variation,
  with five wins. Swag and FFmpeg use 36.81 and 21.54 ms per camera picture.
  The High CPU change of +1.46% stays within 4.96% A/A flank variation.
- The 16-wide horizontal six-tap filter uses unsigned-byte and signed-byte
  multiply-add pairs. Two loads read the 21 tap bytes, and the six pair
  operations replace the 12 widening loads without spilling. In four sets
  of nine same-binary brackets, direct and averaged kernels use 23.37–26.10%
  less CPU against 0.86–3.85% A/A variation in the confirmation sets. Both
  Release builds match all 204 High, camera and fractal pictures against
  FFmpeg 9.1, and 149 native Release tests pass. On the camera, seven
  one-worker brackets change CPU by −1.10%
  with 0.66% A/A flank variation, with Swag/FFmpeg at 35.55/21.36 ms per
  picture. High CPU changes by −0.21% against 4.97% A/A.
- Next: profile the largest remaining pixel kernels and compare narrower lanes on the same fixtures, including residual widths and vertical interpolation.
- Done when: prediction, residual, reconstruction, and deblocking stay byte-exact and fit the measured pixel budget on the maintained fixture; delete the entry if profiling shows no viable improvement.

### std.video.035 — Matroska signed discard padding is not trimmed per packet

- Evidence: negative `DiscardPadding` is ignored, and positive padding is subtracted only from the last lace even when it spans earlier audio packets. The audio packet contract exposes only stream-edge trims, so the current video module cannot skip decoded samples at an arbitrary packet edge.
- Next: add leading and trailing decoded-frame trims to the packetized audio contract, apply them in the Matroska packet table, and verify positive and negative padding across laced and later blocks against decoded PCM references.
- Done when: signed padding removes the stated samples from each affected block without changing the timeline of surrounding audio.

### std.video.038 — Extend Annex B video decoding to more access points and parameter changes

- Evidence: `.h264` and `.264` index progressive AVC with a stable SPS. `.hevc`
  and `.h265` index progressive Main and Main 10 HEVC with a stable VPS and SPS.
  AVC IDRs can use a replacement PPS, including a different ID, or select a previously received PPS.
  HEVC accepts replacement of the same PPS identifier before IDR and before CRA or BLA following EOS.
  Both retain the active PPS on direct seek.
  Both use picture order and the SPS VUI rate or 25 frames per second. HEVC reuses
  IDR and CRA access points and preserves RADL and internal RASL in the display
  index. The initial CRA omits its undecodable RASL pictures. FFmpeg 9.1 comparisons
  cover 72 pictures through a POC wrap, three CRA entry points and an IDR with RADL.
- Landed: BLA opens a new POC range and clears preceding references. The index keeps
  permitted RADL pictures and skips BLA-associated RASL. FFmpeg 9.1 comparisons
  cover all three BLA variants and their seeks on stable parameter sets.
- Evidence: a CRA after EOS starts a fresh picture order range. The decode index retains
  pending pictures that earlier displayed pictures might reference, while display ranks
  omit the pending output and the new CRA's RASL pictures. FFmpeg 9.1 produces the same
  68 pictures with one boundary and 64 with two boundaries through a POC wrap.
- Landed: explicit picture output suppression excludes the picture from display ranks
  while preserving its references. The 96 × 64 fixture shows 8 of 9 pictures at the
  same hashes and seek targets as FFmpeg 9.1. A separate EOS/CRA replay control shows
  67 of 68 pictures and matches FFmpeg when seeking across the restart.
- Landed: BLA after EOS preserves pending pictures with `no_output_of_prior_pics_flag`
  clear and discards them with the flag set. FFmpeg 9.1 confirms 70/68 pictures for
  BLA_W_LP, 14/12 for BLA_W_RADL and 12/10 for BLA_N_LP. Seeks and direct starts at each
  BLA match the reference pictures. The tests derive these variants from the existing
  elementary streams and keep their original picture digests.
- Landed: MMCO 5 restarts AVC picture order for progressive POC type 2. The
  reset picture still decodes from its preceding IDR. A 12-picture FFmpeg 9.1
  oracle covers three resets, nonmonotone seeks and an independent second IDR.
- Landed: the same Annex B reset and seek behavior covers progressive POC type 1.
  A second SPS-edited 12-picture fixture uses a nonempty `[+2]` POC cycle and
  reuses the type-2 FFmpeg plane hashes. Sequential and nonmonotone reads, fresh
  seeks on and after all three reset pictures, and an independent cut at the
  second IDR preserve display ranks. Type-1 POC computation also applies offsets
  when its cycle is empty.
- Landed: MMCO 5 also restarts progressive POC type 0. The decoder and index
  use the rebased top-field order for the next picture. The 12-picture FFmpeg
  9.1 fixture preserves ranks, direct IDR starts and nonmonotone seeks. A
  separate POC test checks the half-modulo boundary and a negative bottom delta.
  A temporal-direct B picture uses its pre-marking POC and matches FFmpeg 9.1
  and JM 19.0 in a separate 12-picture fixture. The focused Release selection
  passes 41/41 tests with one and two runtime workers.
- Next: extend Annex B indexing across other parameter changes while preserving
  seek setup.
- Done when: these access points and configuration changes preserve stable
  display numbering and decode and seek against bounded reference fixtures.
