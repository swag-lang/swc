# Swag Scope Shared Viewer Backlog

This backlog covers contracts, behavior, coverage, and product boundaries shared by several
Swag Scope viewers. A capability owned by one viewer lives in its `app.scope.<viewer>.md` file;
window lifecycle and document management live in [app.scope.md](app.scope.md), while operating-system
integration belongs to [platform.portability.md](platform.portability.md). Reusable engine work remains in the owning standard-module backlog.

## Reading-first delivery plan

Complete the formats already registered before adding more. A format counts as readable only when
its primary content opens in the intended order, navigation works, search or selection works where
meaningful, large or damaged input remains bounded, and unsupported content is named rather than
silently omitted. The [fixture matrix](../bin/apps/modules/swagscope/src/tests/datas/README.md)
records named and real-world variants; app.scope.viewers.009 tracks the remaining behavior and
performance checks per format. Implement every viewer and decoder in Swag without external viewer
libraries. Ship the built-in readers in one executable, with no separately installed codecs,
viewer packages, helper binaries, or network service required to open supported local files.

1. **Document fidelity.** Compare real Word, Excel, PowerPoint, LibreOffice and PDF files on the
   same corpus under app.scope.viewers.009. Start with authored pages and repeated sections in
   [DOCX](app.scope.docx.md) and [ODT](app.scope.odt.md), saved worksheet geometry and charts in
   [XLSX](app.scope.xlsx.md) and [ODS](app.scope.ods.md), and masters and drawings in
   [PPTX](app.scope.pptx.md) and [ODP](app.scope.odp.md). Keep the document ahead of its raw
   archive view. Include partial PDF rendering, bounded loading and explicit omissions in the
   comparison. [File Viewer Plus 7 documents and formats](https://fileviewerplus.com/support/supported_file_formats)
2. **PDF navigation, output and shared printing.** The bounded thumbnail rail and sequential,
   DPI-selectable export of up to 50 PDF pages are complete. Next extend the shared print path in
   app.scope.viewers.002 and add safe embedded-asset inspection in [PDF](app.scope.pdf.md). Use
   mixed text and scanned PDFs to establish search coverage before taking up OCR. Keep
   [EPUB](app.scope.epub.md) book-wide search and [CBZ](app.scope.comic.md) page layouts in their
   existing reader plans. [File Viewer Plus PDF controls](https://fileviewerplus.com/support/pdf_files),
   [scan and OCR workflow](https://fileviewerplus.com/whats_new)
3. **Formats that block opening.** Finish the ZIP integrity baseline and add TAR/GZIP first,
   then 7z and RAR under [Archive](app.scope.archive.md). Prioritize HEIC and embedded camera
   RAW previews for [Image](app.scope.image.md), WebM/VP9 in [Video](std.video.md), and qualify
   AAC-in-M4A in the coverage matrix for [Sound](app.scope.audio.md). AVIF, JPEG XL and AV1
   follow those first coverage gaps. [File Viewer Plus formats](https://fileviewerplus.com/file_types)
4. **Multi-file reading.** Build tabs under app.scope.001, then independently navigable
   side-by-side panes under app.scope.003 and multipage PDF/Office previews under app.scope.viewers.015.
   Compare folder search and preview navigation from the same directory and keep first-content
   latency, cancellation, keyboard use, Encre and Papier in the acceptance checks.
   [File Viewer Plus workspace](https://fileviewerplus.com/features), [folder search and previews](https://fileviewerplus.com/whats_new)

Additional format families such as DjVu, XPS, mail, Visio, Project, CAD and DICOM
remain product decisions after these priorities. Editing and batch conversion are separate
product capabilities. [File Viewer Plus coverage](https://fileviewerplus.com/support/supported_file_formats)

## Entries

### app.scope.viewers.015 — Explorer thumbnails do not yet reflect every reader

- Evidence: Image, Video, Comic, PDF, Sound (the sleeve its tags embed, else its waveform), EPUB
  (the cover its package names) and MIDI (its notes as a small piano roll, drums in a softer tone)
  can supply content thumbnails; a plugin decoder answering an empty image keeps the shared
  preview. Text, Code, Markdown and Subtitle still show a bounded source sample. Table draws a small
  CSV/TSV grid from at most 16 KiB; HTML and RTF draw text from their parsed documents;
  Archive, Binary, DOCX, ODT, ODS, ODP, EPUB without a cover, Font, Hex, PPTX and XLSX show neutral
  file facts. The old fallback's byte map
  was misleading for binary documents and is no longer used.
- Next: give each remaining visual reader a bounded thumbnail callback using its own decoded
  model: EPUB first spine page when no cover is named, Office first page/slide/sheet, and a font
  specimen. Keep archive and hexadecimal previews
  explicitly neutral when no single rendered page represents the file. Use the same page
  provider for a bounded scrollable PDF/Office preview after first-page previews work.
- Done when: every registered viewer either supplies a representative content image through its
  own decoder or deliberately declares a neutral preview; first-visible-preview latency,
  cancellation, damaged-file fallback, and both themes have focused coverage. A multipage
  preview releases stale requests when the selected file changes.
- Related: app.scope.viewers.009

### app.scope.viewers.003 — Viewer state is forgotten when a file or application closes

- Evidence: Markdown theme, reading width and zoom, and Video subtitle presentation already persist
  as global preferences in `ViewerWindow.onSerializeStateEvent`. `ViewerReadingState` also restores
  supported settings during an in-place reload. Per-file zoom, fit mode, wrapping, encoding,
  selected track, playback position/volume, page and scroll position have no identity-keyed restore
  contract and are reconstructed on reopening.
- Next: define versioned global defaults plus per-file state keyed by stable file identity, with an
  explicit list of safe fields each viewer may persist.
- Done when: every registered viewer restores its useful reading state, stale identity never
  applies state to a replacement file, and one command resets either the current viewer or all
  viewer preferences.

### app.scope.viewers.009 — The viewer family has no release-quality compatibility matrix

- Evidence: the 25 registered viewers have focused tests and viewer-specific goldens. The
  fixture matrix now names all 200 `viewer.*` files plus two standalone font variants, checks each
  entry's first viewer, and decodes the listed image inputs. EPUB, CBZ, DOCX, ODT, RTF, XLSX, ODS,
  PPTX and ODP have content and
  damaged-package cases. Seven complete, openly licensed published documents plus generated
  public-domain ODT/RTF story conversions add long-form checks for EPUB, office formats and PDF.
  Repository-generated examples now exercise a nested project ZIP/JAR, ELF and telemetry binary,
  multi-track MIDI, tagged field audio, a generated H.264 clip, a mixed text/scan PDF, an animated
  WebP and a two-page comic, a watershed SVG/ODP, an OFL font collection, and realistic code, text,
  subtitles, HTML and CSV. Their source, licence or generation steps and SHA-256 hashes are recorded
  in the fixture guide. Text covers queued encoding changes, cancellation and CRLF search offsets; shared
  document outlines have their own [integration suite](../bin/apps/modules/swagscope/src/tests/cases/functional/viewer.outline.swg).
  The earlier Release comparison covered the decoder APIs for images, sound, video, PDFs and
  fonts. Application first-content latency and document and text transformations remain open.
  The Nokia HEIF conformance image C013 decodes to its 300 x 300 clean aperture.
  Native HEIF sequence reading matches 85 displayed frames from eight Nokia
  conformance files. It retains reference-only samples, applies normal-rate
  edits and exposes the first visible frame through the Pixel image registry.
  Limiting prefetch reduces C026 first-frame CPU time from 50.50 to 27.29 ms,
  versus 23.95 ms in FFmpeg. C041 takes 36.69 ms versus 29.75 ms.
  Linux Release RGB8 decode takes 26.1 to 26.8 ms CPU for Swag and 36.0 to 37.3 ms
  for libheif 1.19.8 with its default chroma policy on the same pinned core. Scope draws
  the cropped picture after 33.2 ms in the median of three warm opens. The 300 x 300
  identity-derived item in C014 decodes in 25.0 ms against 26.8 ms for libheif 1.23.2.
  Selecting the four-source derived grid of C023 gives 101.1 ms against 110.0 ms,
  also at one core. In a C023 derivative whose four tile crops reference the same
  coded item, reusing that item reduces Swag wall time from 103.4 to 26.5 ms on one
  core and from 54.3 to 19.3 ms on four, with unchanged RGB8.
  [Nokia conformance corpus](https://github.com/nokiatech/heif_conformance/tree/6ff1e33481d325296d8a787432453ef3fa91f591)
  The FileSamples mirror adds 640 x 426 WBMP, XBM, PCX, Sun Rasterfile, Netpbm and
  Radiance inputs. Native Release medians for in-memory decode are 0.020 ms WBMP,
  0.73 ms XBM, 2.05 ms PCX, 0.022 ms Sun Raster RGB and 1.10 ms Radiance on one core.
  A 640 x 426 Sun Raster RLE derivative decodes in 0.107 ms against 0.986 ms for
  FFmpeg 7.1.5. SGI RLE decodes in 0.57 ms against 0.72 ms for FFmpeg RGB24
  and 0.58 ms for planar output. XWD decodes in 0.024 ms against 0.021 ms for
  FFmpeg and 3.60 ms for MagickWand Q16.
  FITS decodes in 0.13 ms against 0.44 ms for CFITSIO with RGB interleaving.
  On tiled FITS, the NGC 1316 galaxy opens in 0.67 ms versus 0.98 ms in
  CFITSIO. Rice and GZIP_1 FileSamples RGB derivatives decode in 3.50 and
  3.72 ms versus 5.70 and 5.51 ms with the same packed RGB output. Fifteen tiled
  fixtures match the reference samples, including partial tiles and GZIP_2.
  Seven quantized float32 and float64 cases match CFITSIO, including
  subtractive dither 1 and 2, no dithering, and a mixed Rice/GZIP tile table.
  Rice float32 with dither 1 takes 0.140 versus 0.165 ms. The float64
  Rice case with dither 2 takes 0.237 versus 0.273 ms.
  The new FITS primary writer reproduces nine sample arrays in CFITSIO
  4.6.2 and Astropy 7.2 at the same file sizes. On one core, the FileSamples
  RGB8 image encodes in 0.025 ms versus 0.193 and 0.847 ms. With preplanar
  input, CFITSIO takes 0.040 ms. The RGB8 HD input takes 0.196 ms versus
  1.519 and 2.946 ms. Grayscale 16-bit takes 0.112 versus 0.773 and 1.063 ms.
  The tiled writer adds Rice and GZIP_1 or GZIP_2 output, including .fz.
  Sixteen outputs agree with CFITSIO and Astropy. With 16-row Rice tiles,
  the FileSamples RGB8 raster takes 3.12 versus 7.37 ms in CFITSIO at
  the same size. The HorseHead observation takes 3.21 versus 7.96 ms.
  On Galactic Center, GZIP_2 takes 1.19 versus 1.48 ms at the same size.
  Interleaved FileSamples GZIP_1 comparisons overlap across runs.
  Feeding Gray16 directly into the Rice kernel preserves the entire
  file byte for byte. The HorseHead and noise cases improve from 3.08
  to 2.98 ms and 0.495 to 0.457 ms on one core.
  Independent GZIP tiles preserve the file bytes across one, two, and four
  workers. FileSamples GZIP_1 takes 6.74 ms wall versus 12.42 ms before and
  18.60 ms in CFITSIO. HorseHead takes 14.32 versus 24.79 and 28.13 ms.
  On a 3073 × 2117 control the same comparison is 95.15, 216.05, and 231.02 ms.
  Peak RSS rises from 56.2 to 73.8 MiB on that control. Converting Gray16
  GZIP_2 directly by tile saves 12.1 MiB and reduces two-worker wall time
  from 137.79 to 127.49 ms while preserving the complete file bytes.
  The FITS reader also accepts Astropy's lossless GZIP floating-point tables
  with explicit `NO_DITHER` and `NOISEBIT=0` and no per-tile scale columns.
  Eight original Astropy float32 and float64 files match their sample arrays.
  Direct float32 stores preserve signed zeros and NaN payloads. The 2047 × 1439
  Galactic Center grayscale image takes 0.97 versus 2.19 ms in CFITSIO for
  the primary raster. With GZIP_2, SIMD unshuffling cuts the native tiled
  load from 8.35 to 4.22 ms, against 12.19 ms in CFITSIO. The FileSamples
  RGBF32 derivative takes 0.20 versus 0.47 ms with ready planar CFITSIO
  output and 4.06 ms with interleaved output. For GZIP_2 writing, preparing
  GrayF32 samples per tile preserves the file bytes and reduces a large
  single tile from 15.65 to 11.97 ms CPU, versus 38.85 ms for CFITSIO.
  Peak RSS falls from 51.43 to 40.31 MiB.
  Independent GZIP tile decoding uses bounded workers and preserves the
  sequential error for an invalid tile CRC. On the same four-core affinity,
  GZIP_1 takes 43.03, 22.81 and 25.33 ms with one, two and four Swag workers,
  against 55.46 ms in CFITSIO. A rectangular GZIP_2 case takes 34.98, 17.94
  and 17.04 ms versus 39.65 ms in CFITSIO. Four workers add 0.65 MiB peak RSS
  on that raster.
  SIMD unshuffling of 64-bit FITS samples takes the large GZIP_2 strips
  from 30.45 to 14.27 ms CPU, versus 38.01 ms in CFITSIO, with exact
  displayed samples in three Astropy float64 fixtures. Converting the
  float64 strips to float32 per tile cuts the Galactic Center GZIP_2
  raster from 14.52 to 8.25 ms CPU, versus 34.39 ms in CFITSIO, with RSS
  falling from 40.93 to 19.92 MiB. Bounded unshuffling lowers a separate
  one-tile case from 17.64 to 9.98 ms, against 46.47 ms in CFITSIO, and
  reduces peak RSS from 60.82 to 38.32 MiB. The RGBF64 FileSamples derivative
  reduces peak RSS from 102.09 to 47.64 MiB with the same displayed samples.
  It takes 130.36 versus 212.67 ms CPU in CFITSIO with packed output.
  The native HCOMPRESS reader matches Astropy and CFITSIO on integer, quantized
  floating-point, and smoothed tiles. The HorseHead rectangles read in 18.90 versus
  30.17 ms CPU and its smoothed derivative in 20.79 versus 32.83 ms. The PLIO_1
  mask reader opens the HorseHead Gray8 derivative in 0.39 versus 1.14 ms. On the
  Galactic Center unsigned 16-bit mask it takes 0.075 versus 0.128 ms for P
  descriptors and 0.130 versus 0.185 ms for Q descriptors. CFITSIO reproduces
  the same unsigned values, including the format's scale/zero convention.
  Two workers reduce HCOMPRESS wall time from 16.76 to 9.13 ms on HorseHead
  rectangles, compared with 29.97 ms in CFITSIO. On the 2047 × 1439 case
  the times are 70.94, 38.61 and 118.59 ms. For a grayscale PLIO mask that size,
  direct projection reduces CPU time from 13.48 to 8.01 ms, versus 9.55 ms
  in CFITSIO 4.6.4. The PLIO writer stores the exact HorseHead Gray8 mask in
  0.49 ms CPU versus 1.41 ms in CFITSIO and 5.47 ms in Astropy, at 57,600 bytes.
  Direct F32 reconstruction reduces peak RSS from 42.73 to 20.48 MiB on the
  quantized Galactic Center F64 HCOMPRESS case while preserving all values.
  The lossless HCOMPRESS writer encodes HorseHead in 12.05 ms CPU versus
  21.41 ms in CFITSIO and 32.53 ms in Astropy. All write 1,097,280 bytes.
  The 2047 × 1439 case takes 52.02, 98.48 and 114.78 ms with the same size
  and pixels. Nine native outputs match both reference readers exactly.
  Batching HCOMPRESS symbols and using a narrow transform where the tile
  range permits reduces M13 time from 19.94 to 8.92 ms CPU at 1,330,560
  bytes. CFITSIO 4.6.4 and Astropy take 37.17 and 46.62 ms. The same
  pipeline writes HorseHead in 7.01 ms versus 21.87 and 34.94 ms. Two
  workers reduce Swag wall time on the large fixture from 32.18 to
  18.11 ms while preserving the stream.
  A uniform 1029 × 1021 tile takes 0.114 ms CPU, down from 2.12 ms,
  versus 5.30 ms in CFITSIO and 11.97 ms in Astropy. A vectorized first
  stage reduces M13 from 9.07 to 7.84 ms in a separate series, versus
  31.04 ms in CFITSIO. Thirty-one native tile packets remain identical.
  Identity float64 storage preserves signed zeros and NaNs when rendered
  to float32, verified by 36 values in primary, GZIP_1 and GZIP_2 files.
  PCX writes monochrome, Gray8 and RGB8 RLE. The FileSamples photo writes
  in 1.61 ms CPU versus 1.64 in FFmpeg and 5.05 in ImageMagick, with
  identical 861,288-byte files. Its decoded pixels stay exact after batched
  row output reduces time from 2.09 to 1.26 ms, against 2.13 in FFmpeg.
  The SGI writer covers 8- and 16-bit Gray, RGB, and RGBA, with raw and RLE
  rows. Fourteen outputs match FFmpeg samples exactly. The FileSamples
  photo takes 0.079 ms CPU to write raw versus 0.576 ms in FFmpeg and
  4.472 ms in ImageMagick. RLE writing takes 0.763 versus 3.69 and 2.73 ms
  at 817.1, 815.2, and 819.4 KB. RLE reading takes 0.362 versus 0.704 ms
  in FFmpeg on the photo and 4.430 versus 5.851 ms on a larger fixture.
  The single-frame MNG decodes in 2.63 ms against 5.31 ms for MagickWand Q16. PES
  stitch rasterization takes 0.59 ms against 1.17 ms for libembroidery with the same
  rasterizer rules and 21.77 ms for PyEmbroidery with Pillow.
  Native MNG-LC output writes the FileSamples raster in 31.31 ms versus
  83.99 ms in ImageMagick, at 520,724 versus 534,178 bytes. A four-frame
  sequence takes 125.73 versus 325.84 ms. Libmng reproduces every visible
  sample, alpha value, and frame delay over three loops of the alpha test.
  Native JPEG plus PNG alpha writes JNG in 1.67 versus 5.02 ms on the
  FileSamples pixels at 34.99 and 34.98 dB, with 93,801 versus 90,490 bytes.
  The PICT v2 raster decodes in 0.51 ms against 1.04 ms for FFmpeg QuickDraw and
  3.27 ms for MagickWand Q16.
  Photo CD Base takes 1.23 ms against 8.78 ms for MagickWand with sRGB conversion.
  On two Kodak Sampler images, the 4Base and 16Base PhotoYCC planes match pcdtojpeg
  with bilinear interpolation. Native 16Base RGB output takes 78 and 91 ms versus
  173 and 147 ms for pcdtojpeg, which applies a different RGB transfer.
  PFM with a nonunit scale decodes 640 x 426 RGB in 0.19 ms in both byte orders,
  down from 0.75 to 0.82 ms with bit-identical float samples.
  Native JPEG XR opens thirteen public imagecodecs samples and reproduces
  jxrlib output on 97 gray and RGB cases, 84 subsampled cases, and 24 alpha
  cases. On the small RGB8 fixture it takes 0.051 versus 0.055 ms CPU.
  The 513 × 357 lossless fixture takes 15.70 versus 12.19 ms.
  All 21 available imagecodecs samples open after adding CMYK and independent
  component layouts. Reusing one row of predictors preserves 214 outputs
  exactly. On a 2049 × 1537 FileSamples crop, peak RSS drops from 149 to
  91 MiB in 4:4:4 and from 113 to 56 MiB in 4:2:0. CPU drops from 152 to
  137 ms and from 154 to 141 ms. Jxrlib takes 89 and 54 ms respectively.
  Parallel tile decode and packed chroma reconstruction bring the same
  crop to approximately 101 ms in 4:4:4 and 69 ms in 4:2:0 on three cores.
  Jxrlib takes about 92 and 57 ms under that comparison. Eight packed RGB,
  fixed-point, and RGBE fixtures also match the reference output exactly.
  Direct reconstruction of blocks containing only DC coefficients brings
  the paired 4:2:0 and 4:4:4 wall times to 58.55 and 91.02 ms, against
  53.39 and 86.09 ms in jxrlib on the same three-core affinity. All
  240 comparisons remain exact, including the new precision cases.
  Scheduling independent filter rows brings the large 4:2:0 and 4:4:4
  renders to 48.98 and 75.14 ms, versus 54.88 and 86.27 ms in jxrlib
  on the same affinity. All four before-and-after photo outputs match.
  Direct spatial projection for interleaved GrayAlpha brings the 3.15 MP
  GrayAlpha8 case from 194.50 to 127.13 ms CPU, and GrayAlpha16 from 197.28
  to 155.14 ms. Jxrlib takes 101.93 and 129.38 ms. The 16-bit native peak
  falls from 93,028 to 43,280 KiB. All 264 raster comparisons match.
  The JPEG XR writer reproduces 181 synthetic and four FileSamples
  raster cases in Swag and jxrlib. The 2049 × 1537 RGB8 photo takes
  154.82 ms in Swag and 156.43 ms in jxrlib, producing 3,681,673 and
  3,681,711 bytes. Gray8 takes 61.83 versus 56.31 ms at similar size.
  With twelve matching spatial tiles and three Swag workers, the same
  3.15 MP RGB8 raster takes 95.29 versus 158.31 ms wall and Gray8 takes
  27.02 versus 59.31 ms. Encoded sizes differ by at most 33 bytes. Eighty
  additional integer and alpha cases match jxrlib pixel for pixel.
  The 8.19 MP FileSamples Bayer raster as Gray16 takes 78.71 versus
  131.90 ms with 24 matching tiles, with 27 bytes of size difference.
  Packing high-band codes reduces the RGB8 lossless wall time from 98.83
  to 87.19 ms in a paired repeat, against 162.35 ms for jxrlib. The 46
  checked files remain byte-for-byte identical. The JPEG XR writer keeps
  ICC metadata and adds adjustable color quantization with lossless alpha.
  At matching quantizer 44, the 3.15 MP FileSamples photo takes 53.54 ms
  versus 93.55 ms in jxrlib. Both give 37.66 dB RGB PSNR with 33 bytes
  of file-size difference. The 264 quantized test outputs match jxrlib
  sample for sample, including 16-bit and alpha layouts. Both overlap
  prefilters are available when writing. At quantizer 44 with the same
  3×3 grid, overlap level 1 takes 72.35 versus 121.82 ms at 37.30 dB and
  level 2 takes 74.87 versus 110.62 ms at 37.18 dB in jxrlib. The sizes
  differ by 33 bytes in both comparisons.
  Direct stores for large grayscale images cut peak RSS for the 8.19 MP
  Gray16 Bayer control from 99.67 to 43.38 MiB. On that run Swag took
  117.91 ms versus 118.77 ms in jxrlib, down from 193.74 ms before.
  The 255 paired rasters remain exact. Direct RGB stores reduce peak RSS
  for the lossless 3.15 MP photo from 94.20 to 30.13 MiB. The same run
  takes 143.69 versus 136.55 ms in jxrlib.
  The half- and full-float writers reproduce the FileSamples EXR derivatives
  with the same pixels as jxrlib, taking 27.33 versus 33.19 ms in RGBF16
  and 16.56 versus 18.54 ms in RGBF32. The PBM-derived bilevel case takes
  2.43 versus 3.33 ms. The RGB and RGBA integer writers also support 4:2:0
  and 4:2:2. The photo takes 72.73 versus 75.91 ms in 4:2:0 and 79.68
  versus 83.87 ms in 4:2:2 at the same quantizer and tiles. SIMD chroma
  preparation reduces the 4:2:2 overlap-level-2 case from 99.00 to 86.85 ms
  CPU versus 94.26 ms in jxrlib, with the encoded Swag bytes unchanged.
  Native JPEG 2000 decodes the 2717 x 3701 image in 213 ms on one core and 97 ms
  on four against 295 ms for OpenJPEG 2.5.3 on four. Swag produces identical pixels
  across worker counts and differs by at most one RGB8 level from the OpenJPEG
  reference. Peak RSS is 84 MiB with one worker and 132 MiB with four.
  Scope first paint for that JPEG 2000 image improves from 358 to 32 ms with a
  340 x 463 preview. Full-resolution display follows after 326 ms, down from
  358 ms before the preview and direct still-image path. These are medians of ten
  warm opens per version, with the same two cores in alternating order.
  JP2 sYCC color conversion alone takes 1.69 ms on 1920 × 1080 4:2:0 versus
  15.28 ms for OpenJPEG's converter and RGB8 packing. Full one-core decoding
  takes 397 vs 322 ms. Two ITU conformance images decode in 85 vs 66 ms and
  46 vs 37 ms, respectively. All three packed images match exactly. Profiling
  continues on packet and coefficient decoding for these codestreams. A SIMD
  RGBA8 path takes 1.90 ms on 1080p 4:2:0 and 0.70 ms on 768 × 512 4:4:4,
  down from 14.61 and 5.73 ms with identical pixels. A 2717 × 3701 4:2:0 photo
  with 48 tiles takes 1,079 ms on one worker and 512 ms on four, versus 757 ms
  for OpenJPEG on four. Swag output is exact across the worker counts. Peak RSS
  grows from 101 to 120 MiB. A single 1080p tile saves 8.29 MB of scratch by
  reconstructing directly into the component planes. Changes of packet
  progression match OpenJPEG on the conformance files `e1_colr.j2c` and
  `p0_07.j2k`, including their tile-part boundaries. The same renderer handles
  packets that overlap between progression ranges. Seven mixed-precision
  sYCC fixtures match independent rational conversion of the decoded planes.
  They include 4:4:4, 4:2:2, and 4:2:0, optional alpha, and odd tile origins.
  The lossless JP2 encoder matches OpenJPEG 2.5.3 codestream bytes outside its
  author comment on four fixtures with 8- or 16-bit gray, RGB, or RGBA. On four
  cores, the FileSamples 641 × 873 photo encodes in 94.77 ms in Swag against
  101.76 ms in OpenJPEG. The 1331 × 1009 crop takes 179.85 versus 144.69 ms.
  Balancing tiles and encoding the components of large single tiles in
  parallel speeds separate paired runs of the crop from 175 to 142 ms and
  the 517 × 349 RGBA16 fixture from 109 to 60 ms with byte-identical output.
  Interleaving Swag and OpenJPEG on the same cores measures 139 versus 134 ms
  on the crop and 66 versus 59 ms on RGBA16.
  Lossy 9/7 encoding measures similar file size at matched PSNR across nine
  settings and three images. At about 31 dB on the FileSamples crop, Swag spends
  102.24 ms CPU and writes 153,673 bytes versus 191.22 ms and 162,939 bytes in
  OpenJPEG 2.5.4. At 53.25 dB the same crop takes 241.12 versus 209.19 ms,
  with 856,502 versus 861,466 bytes. OpenJPEG reads the native output within
  one RGB8 level and four levels on the Gray16 control.
  Two 256-frame 128 x 128 MNG-LC animations decode in 17.46 and 46.23 ms against
  43.88 and 109.95 ms for libmng. The one-bit-alpha corpus matches libmng and
  Pillow exactly. The full-alpha corpus matches Pillow alpha with at most one
  RGB8 level of difference. Two-frame MNG JNG animations open in 161–175 µs
  with Swag versus 470–477 µs with libmng. Twelve authentic JNG samples and
  four synthetic cases match PNG alpha exactly and JPEG alpha within one level.
  For the Nokia C006 and C052 alpha HEIFs, Swag agrees with libheif on every
  alpha sample. At one core with bilinear chroma and RGBA8 output, Swag uses
  30.39 and 31.42 ms CPU versus 35.45 and 35.48 ms for libheif 1.23.2 with
  libde265 1.1.3. Monochrome 8- and 10-bit controls also preserve their alpha.
  A 3840 × 2160 grid assembled from Nokia tiles takes 297.81 ms in Swag and
  341.26 ms in libheif. A separate cropped grid matches alpha at every pixel.
  For the 2048 × 2048 Nokia MIAF003 HEVC 4:4:4 still, Swag takes 53.79 ms CPU
  versus 57.92 ms with libheif. At matching RGB8 settings, the mean and
  maximum channel differences are 0.53 and two levels.
  Packing alpha rows with SIMD preserves all RGBA8 bytes. In 44 paired
  one-core measurements, Nokia C006 drops from 32.99 to 30.27 ms and the
  assembled 4K alpha grid from 322.26 to 302.88 ms.
  On full-range monochrome HEIF, four test rasters match libheif exactly.
  The fused luma-to-RGB8 path brings the 1080p direct cases to 12.59 and
  12.67 ms versus 13.26 and 13.54 ms in libheif. The cropped grid takes
  0.13 versus 0.21 ms.
  JPEG primary items use the same JPEG decoder as the file registry. In two
  FileSamples JPEG and JFIF pictures remuxed into HEIF, Swag spends 1.08 and
  1.19 ms CPU. Libheif with libjpeg spends 2.15 and 2.95 ms at its defaults.
  Full-range 4:4:4 HEVC with an identity matrix reproduces libheif's RGB8
  bytes on four inputs. A FileSamples photo re-encoded as HEVC GBR takes
  about 11 ms against 14 ms in libheif. Direct GBR packing reduces the
  Full HD case from 29.64 to 28.56 ms against 32.54 ms in libheif.
  The .heif writer stores native JPEG still items with an opaque canvas.
  Against libheif 1.23.2 with libjpeg-turbo 3.2.1 using the same quantization
  tables, two FileSamples images encode in 1.44 and 1.49 ms CPU versus 2.53
  and 4.93 ms. A Full HD pattern takes 1.98 versus 12.23 ms.
  The three files are within 0.52% in size and 0.022 dB in RGB PSNR.
  Native HEVC Main12 4:2:0 stills include grid, alpha, and thumbnail paths.
  The FileSamples photo and Full HD motif converted from their 12-bit samples
  agree byte for byte with the FFmpeg-derived RGB8 references. Their CPU
  medians are 8.47 and 26.00 ms against 15.72 and 51.54 ms in libheif.
  Main12 4:2:2 and 4:4:4 also match independent RGB8 references for
  both the FileSamples photo and the Full HD motif. CPU on the photo is
  12.28 and 12.53 ms versus 16.22 and 16.44 ms in libheif. On the Full HD
  motif it is 34.37 and 51.92 ms versus 47.52 and 72.93 ms. Processing
  only the luma of HEVC alpha auxiliaries cuts the two Nokia test times
  from 29.60 to 28.15 ms and from 30.40 to 28.26 ms, preserving each RGB
  and alpha sample. The 4K alpha grid improves from 287.92 to 278.61 ms.
  HEIF overlay items compose their layers in order with signed offsets and
  canvas alpha. Seven Nokia overlays agree with an independent composition
  of their decoded layers. The C016 and C017 RGB8 items take 27.30 and
  14.73 ms against 32.77 and 18.66 ms in libheif. Their mean RGB differences
  are 0.42 and 0.21 out of 255 and come from layer decoding.
  Repeated placements of the same item share its decoded raster.
  The Nokia C021 wall time drops from 54.35 to 26.67 ms with identical
  output. Libheif rejects that file's repeated item reference.
  Native uncompressed HEIF handles the short RGB, RGBA and ABGR profiles
  and supported aligned interleaved rows. Ten outputs match libheif
  1.23.2. The RGB8 FileSamples remux takes 0.026 versus 4.79 ms CPU and
  the 1920 × 1080 RGB case takes 0.161 versus 40.44 ms.
  The uncompressed HEIF writer emits the same raw RGB and RGBA payloads
  as libheif. RGB FileSamples writes in 0.029 versus 0.764 ms, and Full HD
  RGB in 0.194 versus 9.160 ms. Full HD RGBA writes in 0.415 versus
  13.837 ms. Both readers reproduce all four sample arrays exactly.
  Uncompressed HEIF adds pixel-, component-, row-, and tile-component
  interleaving with 8-bit RGB or RGBA. Eighteen samples match libheif.
  The tiled planar FileSamples photo takes 0.042 versus 1.421 ms CPU.
  A Full HD row-interleaved image takes 0.297 versus 24.021 ms.
  Sixteen-bit RGB and RGBA samples match libheif in all four interleaves,
  including little-endian inputs. After vectorized word conversion,
  the 16-bit B-R-G FileSamples derivative takes 0.053 versus 7.424 ms CPU
  in libheif. The Full HD planar input takes 1.622 versus 40.52 ms.
  The 16-bit writer emits the same raw sample bytes as libheif, taking
  0.048 versus 1.810 ms for FileSamples RGB and 1.710 versus 30.636 ms
  for Full HD RGBA.
  Complete uncompressed HEIF items wrapped in Deflate or zlib open with
  Swag's compression code. Six sample arrays match libheif. The FileSamples
  Deflate derivative takes 2.92 versus 9.47 ms CPU, and a Full HD zlib
  control takes 0.78 versus 45.35 ms. Independently compressed tile and
  row units also open, including three original public fixtures with
  legacy range properties. A Full HD 4×4 zlib image decodes in 0.89 ms
  versus 43.46 ms in libheif, with identical samples.
  The native writer can also compress complete uncompressed items. At
  zlib level 6 the 1024-pixel photo takes 27.13 versus 44.28 ms in libheif
  and Full HD RGBA16 takes 304.16 versus 336.65 ms. On the 640-pixel photo
  it takes 27.08 versus 24.74 ms. The RGB8 and RGBA16 outputs interoperate.
  JPEG 2000 HEIF reads the public j2k32 in 0.039 versus 0.049 ms against
  libheif with OpenJPEG. The FileSamples photo remux still takes 62.93
  versus 48.51 ms, largely in native Tier-1 entropy decoding. Grouping MQ
  renormalization drops the same bare codestream from 63.65 to 59.12 ms
  with identical pixels. Tested RGB
  samples differ by at most one level. A 12-bit monochrome FileSamples
  derivative takes 10.84 versus 12.86 ms in libheif with libde265.
  Repeated placements of the same item share its decoded raster.
  The Nokia C021 wall time drops from 54.35 to 26.67 ms with identical
  output. Libheif rejects that file's repeated item reference.
  Native uncompressed HEIF handles the short RGB, RGBA and ABGR profiles
  and supported aligned interleaved rows. Ten outputs match libheif
  1.23.2. The RGB8 FileSamples remux takes 0.026 versus 4.79 ms CPU and
  the 1920 × 1080 RGB case takes 0.161 versus 40.44 ms.
  Eight authentic Wavefront RLA Ginsu images agree with OpenImageIO at the
  stored precision, including 8-, 10-, and 16-bit integers and 32-bit floats.
  The 10-bit normalization into RGB16 differs by at most one level. Ginsu
  RGB8 and RGBA8 take 194 and 198 µs CPU in the first Swag run, versus 686
  and 1,066 µs for OpenImageIO. A paired run reduces RGB10 from 412 to 332 µs
  and RGB16 from 344 to 307 µs with identical pixels.
  PFM output preserves stored float bits in either byte order. For the
  Cornell Box RGBF32 512 × 512 fixture, little-endian encoding takes 69 µs
  in Swag and 223 µs in FFmpeg with ready planar samples. On an RGBF32
  1080p control it takes 1.77 versus 4.27 ms.
  Packed 16-bit PBM thresholding reduces 2213 × 1234 encoding from 542 to
  402 µs with identical bytes. A wider byte swap reduces big-endian Cornell
  Box PFM from 114 to 85 µs in a separate paired run, with unchanged output.
  Eight XCF projections match the RGBA export of GIMP 3.0.4. The 48-layer
  GIMP fixture renders in 0.42 ms versus 13.22 ms, using a warm GIMP process.
  Five nested, masked, offset, or pass-through group projections also match exactly.
  They render in 1.47–5.80 ms with Swag and 18.96–30.43 ms with warm GIMP.
  Twenty-two files with HSV, HSL, luminance and LCH modes match GIMP channels
  to within one level. Seventeen of twenty Color Erase, Erase, Merge and Split
  projections in five compositing modes match exactly.
  Eight legacy HSV/HSL GIMP projections match exactly at 0.48–0.66 ms in
  Swag versus 4.24–4.86 ms in GIMP. SIMD LCH Color gives the same pixels as
  the Swag scalar path on a 1921 × 1281 photo and brings CPU time from
  223 to 75 ms versus 105 ms in GIMP.
  Eighteen Dissolve projections agree on visible RGBA, including masks,
  groups and offsets. The 1921 × 1281 fixture takes 95.2 ms in Swag and
  200.5 ms in GIMP.
  A packed two-layer path keeps byte-identical Dissolve pixels. It reduces
  the 1921 × 1281 photo from 96.14 to 39.08 ms in a separate CPU run.
  Four floating selections attached to raster layers take 1.48–2.80 ms
  versus 7.08–13.84 ms in GIMP. Five components differ by one level.
  Nine floating selections attached to layer or group masks agree within
  one level on at most five visible components per image. They take 1.50–2.16
  ms against 8.57–14.41 ms in GIMP. Direct RLE unpacking of the 16-bit XCF
  photo reduces Swag from 31.66 to 9.94 ms against 23.89 ms for GIMP, with
  identical visible pixels.
  Twenty additional files with modern blend modes take 0.44–1.32 ms with Swag
  and 10–23 ms with warm GIMP. Across all twenty, alpha matches exactly and
  17 color components differ by one level. On two overlapping 1921 × 1281
  photo layers, perceptual Overlay and Screen fall from 324 to 208 ms and
  309 to 157 ms with the same RGB8 output, versus 477 and 341 ms in GIMP.
  Eighteen 16-bit RGB and gray projections match GIMP’s floating projection
  within 1/65535 after rounding. RLE cases take 0.19–2.25 ms with Swag versus
  1.75–8.82 ms in the GIMP process. Eighteen 32-bit floating-point XCFs render
  within 3.25e-5 in color and 1.2e-7 in alpha of GIMP. The RLE cases take
  0.33–3.20 ms with Swag versus 1.90–5.56 ms in GIMP. Fifteen binary16 and
  U32 XCFs render within 3.01e-5 color and 1.2e-7 alpha of GIMP. A shorter RLE
  path improves a 1921 × 1281 layer from about 7.0 to 5.3 ms, with identical
  output. GIMP takes 46.8 ms on this file. A direct RGBA8 path produces the
  same pixels on two opaque photo layers. Multiply, Overlay, and Screen take
  15.6, 18.6, and 18.9 ms in Swag against 90.5, 233.7, and 237.1 ms in GIMP.
  Fourteen additional isolated or pass-through group projections differ by
  at most one level. Their CPU times are 0.24–2.00 ms against 5.68–16.79 ms
  for GIMP. Fifteen additional legacy blend projections match exactly and
  take 0.40–0.47 ms with Swag versus 3.90–5.35 ms with GIMP.
  Two Nuke DPX fixtures with packed 10-bit RGB or RGBA decode in 221 and
  280 µs with Swag. FFmpeg takes 467 and 659 µs in its native pixel layouts,
  or 607 and 834 µs for matching RGB16 and RGBA16 output. The matched pixels
  are exact. A 1920 × 1080 RGB10 control takes 1.69 vs 4.90 ms at RGB16.
  Scope first displays the Nuke RGB10 in 14.1 ms median across five warm opens.
  Eight encoder outputs are independently decoded to verify their stored codes.
  Packed 10-bit RGB is read by OpenImageIO and ImageMagick. Writing 1920 × 1080
  packed RGB10 takes 5.91 ms in Swag versus 30.72 ms in OpenImageIO with exact
  codes. On Nuke RGB16 converted to RGB10 Filled A, Swag takes 494 µs versus
  1,152 µs for FFmpeg. The Cineon Nuke 160 × 90 fixture exports exact RGB16
  in 11.85 µs with Swag, 135.85 µs with OpenImageIO, and 140.58 µs with
  ImageMagick. A 1080p big-endian RGB10 control takes 1.91 ms in Swag and
  18.48/21.86 ms in the two references. A shared packed normalization then
  reduces a paired Swag run from 1.72 to 1.32 ms with exact codes. Direct
  packed shuffles bring the 1080p control to 0.89 ms versus 17.61 ms for
  OpenImageIO and 21.30 ms for ImageMagick in a separate CPU1 run. Nuke
  Cineon 160 × 90 takes 5.69 µs versus 138.40 and 133.16 µs respectively.
  The DPX Nuke RGB10 takes 126 µs versus 561 µs in FFmpeg native layout
  or 870 µs at matching RGB16. The stored codes remain exact.
  Native Cineon encodes the Nuke RGB10 in 8.89 µs versus 71.07 µs for
  ImageMagick, with 43,200 sample codes verified by OpenImageIO. A 1080p
  RGB10 frame takes 1.38 ms in Swag versus 9.14 ms in ImageMagick. Dense
  RGB10 packs the Nuke fixture into 56,048 bytes versus 59,648 bytes for
  filled packing, with exact codes in OpenImageIO.
  [Nuke DPX fixtures](https://github.com/OpenImageIO/oiio-images/tree/d13e98f92b4e75ae7cd949cc5aa1df219560fb93/dpx)
  Two authentic SFW94 scans decode in 0.75 and 1.22 ms against 1.06 and 1.39 ms
  for Lipman with libjpeg-turbo 2.1.5. Both paths use in-memory input and nearest
  JPEG chroma, with at most three RGB8 levels of difference.
  The pinned mirror opens 48 of the 49 files in the raster audit, including
  the Nikon D3 NEF and COOLPIX P7100 NRW. Its `.erf` sample contains 817,920
  bytes of RGB pixels without a camera TIFF header. Authentic Epson R-D1 ERF
  is covered by the camera RAW tests.
  [FileSamples mirror](https://github.com/Shin-Aska/image-extension-dataset/tree/501d37367cceafbeaa0aff739ec29cc1d8c1dd2f/files)
  These tests still do not declare a complete matrix for real-world variants,
  malformed input, large files, cancellation, keyboard-only use, themes, DPI, memory ceilings, or
  selection-to-first-content latency under rapid adjacent-file browsing.
  The native uncompressed HEIF reader preserves YCbCr precision on 16-bit
  4:2:0, 4:2:2, and 4:4:4, and converts to RGB16. On identical RGB16 pixels,
  the planar 4:2:0 FileSamples derivative takes 0.66 ms CPU versus 3.47 ms
  with libheif and the same color conversion. Full HD takes 8.69 versus
  26.61 ms. The packed 10-bit y210, v210, and v410 cases match independent
  rasters. Full HD y210 takes 12.79 ms versus 34.14 ms through normalized
  planes and the same conversion. Alpha can be packed in 8-bit YUVA or be
  stored in a separate uncompressed grayscale item. An RGB8 plus alpha8
  Full HD case reads in 1.19 versus 43.81 ms in libheif, with exact samples.
  The planar YCbCr8 writer preserves CICP and independent Y, Cb, and Cr
  planes. Full HD 4:2:0 writes in 0.093 ms CPU versus 5.303 ms in libheif
  on the same samples, with eight fewer bytes in the file.
- Next: extend the fixture matrix beyond viewer selection and image decoding: map every fixture
  to content assertions, bounded-resource cases, interaction checks and visual states. Start with
  the weakest document readers and then fill behavior gaps in the archive and media variants from
  the delivery plan. For DOCX, require content assertions across generated and real Word-authored
  documents, each implemented or disclosed-unsupported feature in the DOCX backlog, its allowed
  external hyperlink schemes and unsafe-target cases, malformed package/relationship/optional-part
  cases, and bounded-load and replacement cases. Add matched open/render measurements for the
  unmeasured structured readers and compare DOCX, XLSX, PPTX and PDF against File Viewer Plus 7 on
  the same machine and inputs. Keep decoder timings separate from application first-content latency.
  Measure cold and warm first-content latency, replacement cancellation, peak resident
  memory and bytes read before first content; set absolute thresholds before making performance a
  regression gate.
- Done when: the application smoke validates every registered viewer in light and dark themes,
  the matrix names unsupported variants honestly, corpus licences are recorded, and regressions in
  format choice, cancellation, accessibility, resource bounds, or preview latency fail a focused suite.

### app.scope.viewers.014 — A lone release executable is not a verified delivery contract

- Evidence: the [application README](../bin/apps/modules/swagscope/README.md) says the build contains
  every viewer in one executable but allows the publisher to place standard-module runtime files
  beside it. No clean, offline launch check proves that the executable alone opens every supported
  format. Separately packaged viewer support would also violate the product boundary.
- Next: inventory the release executable's non-OS imports and run it from an otherwise empty
  directory on a clean offline Windows profile. Statically include or embed required Swag runtime,
  codec, font, and viewer assets; keep any parser worker as a mode of the same executable.
- Done when: one `swagscope.exe` with no adjacent payload opens representative fixtures for all
  twenty-five registered viewers offline, including after a clean reboot; a release gate checks its
  import closure and installed-file manifest, and no reader calls an external decoder or service.
- Related: app.scope.viewers.009, app.scope.viewers.011

### app.scope.viewers.005 — Automatic reload does not classify changes or offer a snapshot policy

- Evidence: `ViewerFileWatch` already polls size, creation time and last-write time off-thread,
  waits for two stable observations, and asks the host to reload. `ViewerReadingState` restores
  supported reading settings and scroll positions, and old searches are retired. Reload tests
  cover edits, truncation, atomic replacement, temporary deletion and PDF/Markdown state. The
  watcher still collapses successful changes to one Boolean and suppresses metadata errors; it
  exposes neither stable file identity, append/replace/delete/permission-loss classification, nor
  a user choice to retain a labelled snapshot.
- Next: extend the existing watcher with typed change observations and stable identity, then
  let viewers declare reload, append-following, or labelled-snapshot behavior.
- Done when: atomic replacement, append, truncation, deletion, and permission loss are
  distinguished; stale search results are retired; reload can preserve a valid logical position;
  and each viewer states whether live following is supported.
- Related: app.scope.hexa.008, app.scope.log.001

### app.scope.viewers.006 — File facts have no common host-wide inspection contract

- Evidence: Image and Video already publish grouped metadata through the shared `MediaInfoPanel`,
  with translated property labels, row selection and a copy command. The host also shows size and
  a viewer-supplied summary. Office documents (DOCX, PPTX, XLSX and their OpenDocument
  counterparts) add the title, author, creation day and saving program their package names, read
  by `Package.DocumentProperties` with the document on the loading worker (XLSX still reads them on
  the GUI thread the first time the sheet asks); EPUB and comic books add their own metadata. Canonical path,
  timestamps, file identity, hashes, detection evidence and warnings still lack one contract
  across all registered viewers. [File Viewer Plus](https://fileviewerplus.com/features) documents
  signature-based identification, MIME, MD5 and EXIF in its inspector. A proposed identification
  and a rendered or decoded file are distinct results in the comparison.
- Next: extend the existing information surface with host-owned file facts and optional viewer
  properties and warnings, including cancellable hashing and links back to the described content.
- Done when: facts are selectable and copyable, byte sizes and dates have exact forms, format
  detection explains its evidence, hashes are cancellable for large files, and viewers can link a
  property to the content it describes.
- Related: app.scope.image.003

### app.scope.viewers.011 — Attacker-controlled decoders share the application process

- Evidence: every registered viewer is a direct function callback compiled into `swagscope.exe`.
  A malformed image, font, document, archive, or media stream therefore reaches its decoder in the
  process that owns the window, history, clipboard access, and ordinary user token. Read-only and
  offline prevent intentional document actions, but they do not contain a parser defect.
- Next: define a brokered open/render/report contract over host-owned read-only ranges, then move one
  high-risk decoder family into a disposable mode of the same executable with CPU, memory, time,
  file, network, process, and write limits before generalizing the boundary.
- Done when: decoder crash, hang, resource exhaustion, and malformed output cannot terminate or
  corrupt the main window; the worker cannot open arbitrary paths, write, use the network, or spawn
  processes; results are versioned and size-checked; cancellation kills only the affected job; and
  failure leaves the file available through bounded hexadecimal inspection.
- Related: app.scope.viewers.004, app.scope.viewers.009, platform.portability.040,
  platform.portability.072

### app.scope.viewers.013 — Three decoder families cannot claim files independently of their extension

- Evidence: `choices` reads the head of a file once and lets a descriptor claim it from its own
  bytes, and `html`, `code`, `pdf`, `font`, `midi`, `archive`, and `text` do. `image`, `video`,
  and `sound` cannot: `Pixel.Image.decode`, `Video.Reader.open`, and `Audio.SoundFile.load` select
  a codec from the filename extension alone.
  A JPEG named `.dat` is therefore still offered as bytes only, and a viewer that claimed it from
  its signature would then fail to open it.
- Next: give the three decoder registries a content-based lookup, as a signature predicate declared
  beside the extension list each codec already publishes plus one `decoderFor(bytes)` entry point
  per module, then add the missing probes.
- Done when: a raster image, a video container, and a sound file are each offered their own viewer through a copy renamed to an extension
  nothing claims, and every viewer a probe offers can open the file it claimed.
- Related: app.scope.image.001

### app.scope.viewers.002 — Paginate additional Scope formats

- Evidence: the common Print command paginates PDF and source text documents. Office, Markdown,
  HTML, and hexadecimal views still submit a raster of their visible viewport. Scrolling
  changes what is printed, and a page range cannot reach offscreen content.
- Next: use the application-defined page source to paginate those viewers with their own
  layout rules and offer their page ranges in the shared dialog.
- Done when: each of those viewers can preview and print a range spanning content beyond
  its current position, with the applicable actual-size and fit-to-page choices.
- Related: std.gui.030, platform.portability.086

### app.scope.viewers.004 — Long viewer operations have no common progress and cancellation contract

- Evidence: viewers independently use workers and the host loading overlay, but parsing, indexing,
  waveform building, rendering, and search cannot consistently report units completed, yield a
  partial result, or distinguish cancellation from failure.
- Next: extend `Viewer.LifecycleApi` with cancellable phases, determinate or indeterminate progress,
  partial-publication rules, and a shared terminal status.
- Done when: opening and analysis operations remain interruptible, replacement files retire old
  work promptly, the overlay names the current phase, and cancellation never becomes an error.
- Related: std.gui.pdf.029

### app.scope.viewers.016 — Whole-file search has no inspectable result set or context projection

- Evidence: shared search supports case, whole-word, and regular-expression matching across the
  whole file, but exposes only one highlighted occurrence and a current/total counter. There is no
  retained matching-line view, surrounding context or whole-file match overview.
- Next: publish the streamed match index as a virtual result pane with configurable context lines
  and an optional matches-only projection over immutable source ranges.
- Done when: results show line, byte offset, matched text, and bounded before/after context;
  activating a row reveals the source; the overview represents the whole file; duplicate or
  overlapping matches remain unambiguous; context can be expanded locally; and closing the pane
  releases its index without changing the file.

### app.scope.viewers.017 — Regular-expression search has no declared resource budget

- Evidence: the generic file path reads chunks on timers but retains the complete source before
  evaluating a regular expression on the GUI thread. This preserves cross-chunk matches and
  document anchors at the cost of unbounded source retention. `Viewer.collectTextMatches` already
  skips zero-width matches and returns non-overlapping spans. `Parser.RegExp` has bounded DFA
  caches and a 20-million-step backtracking budget, but the viewer has no cumulative query memory,
  result-count or cancellation contract and cannot distinguish exhaustion from no match.
- Next: move evaluation behind a cancellable, budgeted query operation, retaining the existing
  anchor and nonzero-span semantics, and add adversarial plus boundary-spanning fixtures.
- Done when: regex compilation and matching have explicit time, memory, stack, and result
  limits; cancellation meets a measured latency; zero-length and overlapping matches advance
  deterministically; boundary-spanning results are correct or the documented maximum look-behind
  is enforced; and exhaustion is reported separately from no match.
- Related: app.scope.viewers.016, app.scope.viewers.004, app.scope.viewers.009

### app.scope.viewers.001 — Select-all in a streamed document silently means the resident window

- Evidence: the basic text and `Code` viewers use `RichEditCtrl`; Ctrl+A selects only their
  resident 256 KiB window. The Markdown viewer likewise selects only materialized blocks. The
  `Hexadecimal` viewer is the positive example because its bounded copy command names its 1 MiB
  limit before copying.
- Next: define one shared streamed-selection contract and apply it to basic text, Code, and
  Markdown without making a multi-gigabyte copy resident.
- Done when: select-all reaches the whole file or the copy command says exactly which bounded
  part will leave, before the user pastes it.

### app.scope.viewers.007 — Custom-painted viewers cannot expose a professional accessibility model

- Evidence: image, waveform, piano-roll, font-map, video-overlay, and hexadecimal surfaces paint
  meaning without semantic children. The toolkit itself still has no accessibility bridge, so
  keyboard focus alone cannot describe values, ranges, selection, or playback state.
- Next: specify the semantic tree and keyboard contract for every custom viewer while platform.portability.048 builds
  the toolkit bridge, beginning with roles, names, values, bounds, and change notifications.
- Done when: each viewer has an accessibility fixture, all actions are keyboard reachable,
  focus order is stable, animation and playback state are announced without flooding, and the
  shipped platform bridge exposes the same model.
- Related: platform.portability.048, app.scope.hexa.014

### app.scope.viewers.008 — Viewer commands need consistent discovery and state

- Evidence: Keyboard Shortcuts lists application commands and named actions in the active viewer.
  Some operations still live in compact menus, context menus, or raw key handlers with separate
  applicability checks. Disabled actions do not consistently say why they are unavailable.
- Next: connect the remaining operations and their applicability to the named viewer actions.
- Done when: every non-pointer-only action can be found and invoked by name, and the lens,
  compact controls, menus, and key handlers share its applicability and presentation.
- Related: app.scope.hexa.016

---

### app.scope.viewers.018 — Reading marks and notes have no document-independent home

- Evidence: PDF, EPUB, Markdown, HTML and Office readers have selection or location models but
  no read-only-source highlight and note store. [Okular](https://docs.kde.org/stable_kf6/en/okular/okular/annotations.html)
  annotates many document formats; [calibre](https://manual.calibre-ebook.com/viewer.html)
  groups book highlights by chapter. Writing marks into every input format would create a separate
  editing and compatibility contract.
- Next: define stable location anchors and a versioned local sidecar store for highlights, notes
  and named bookmarks, starting with EPUB and PDF; expose source change/conflict status.
- Done when: marks survive reopen and layout changes across supported readers, navigate back to
  the intended content, can be exported, and never silently alter an original document.
- Related: app.scope.epub.001, app.scope.viewers.003

### app.scope.viewers.019 — Text documents have no read-aloud path

- Evidence: [Okular](https://docs.kde.org/stable_kf6/en/okular/okular/menutools.html),
  [Acrobat Reader](https://helpx.adobe.com/uk/acrobat/using/reading-pdfs-reflow-accessibility-features.html)
  and [calibre](https://manual.calibre-ebook.com/viewer.html) can speak document text. Swag Scope
  exposes no such action or spoken-position cue across its text-bearing viewers.
- Next: establish one reading-order and sentence-position contract, first for EPUB and tagged PDF;
  choose a built-in Swag speech path or an operating-system facility already present on the host,
  without a downloaded voice, helper executable or viewer dependency.
- Done when: supported documents can speak current selection or continue from the reading position,
  highlight the spoken passage, pause and resume, and clearly report when the host has no voice;
  opening and visual reading never depend on speech availability.
- Related: app.scope.epub.001, std.gui.pdf.042, app.scope.viewers.014

### app.scope.viewers.020 — Container previews have no shared provenance or resource budget

- Evidence: Archive extracts stored and Deflate ZIP members into temporary files and opens them
  through `EmbeddedViewer`. That host uses the complete registry, including Archive, so its model
  is not restricted to one container level. Each child shows a member title, but there is no
  composed container path, source byte-range/compression provenance, or shared extraction budget
  across descendants. RIFF, SCC, and Binary report assets do not use this child-file contract.
- Next: replace the temporary-path-only seam with a virtual child-file contract carrying parent
  identity, member path, source offset, compression, sizes, checksum, and a shared resource budget.
- Done when: nested supported content retains its complete container path and parent route,
  decompression work and resident bytes are bounded across levels, traversal names cannot choose
  output paths, and raw extraction remains an explicit action.
- Related: app.scope.archive.001

## Format coverage

`Today` uses **full** for a dedicated renderer, **structure** for a decoded `Binary` tree,
**signature** for identification and entropy only, **text** or **code** for those fallbacks, and
**none** for no format-specific interpretation beyond generic byte inspection. The owning backlog is linked from each unfinished row.

#### Text and documents

| Family | Extensions | Today | Missing | Entry |
| --- | --- | --- | --- | --- |
| Plain text | `.txt` | full, streamed | non-resident ranges | [app.scope.text.005](app.scope.text.md) |
| Key/value configuration | `.ini` `.cfg` `.conf` `.properties` `.env` | code and raw text | sections, keys, dialect diagnostics | [app.scope.config.002](app.scope.config.md) |
| Other encodings | UTF-16/32, Windows-1252 | full, detected and overridable | legacy encodings and diagnostics | [app.scope.text.004](app.scope.text.md) |
| Source code | registered extensions, common build/config names, and shebang scripts | full, lexer coloring, explained detection, per-file persistent overrides | outline, folding, overview | [app.scope.code.001](app.scope.code.md), [app.scope.code.002](app.scope.code.md), [app.scope.code.003](app.scope.code.md) |
| Markdown | `.md` `.markdown` | rendered and raw text with filterable heading outline | current-section tracking, synchronized source, resource diagnostics | [app.scope.markdown.001](app.scope.markdown.md) |
| HTML | `.html` `.htm` `.xhtml` | rendered, code, and raw text | DOM/source/resource inspection; advanced engine layout | [app.scope.html.002](app.scope.html.md), [HTML roadmap](std.gui.html.md) |
| Archived HTML | `.mht` `.mhtml` | generic fallbacks | qualify a local page and embedded resources in the format matrix | [app.scope.viewers.009](app.scope.viewers.md), [app.scope.html.004](app.scope.html.md) |
| JSON and JSON Lines | `.json` `.jsonl` | code and raw text | semantic tree, paths, schema facts | [app.scope.json.001](app.scope.json.md) |
| XML | `.xml` `.xsd` `.xsl` `.xslt` | code and raw text | namespace-aware tree and paths | [app.scope.xml.001](app.scope.xml.md) |
| YAML and TOML | `.yaml` `.yml` `.toml` | code and raw text | typed tree and paths | [app.scope.config.001](app.scope.config.md) |
| Diff and patch | `.diff` `.patch` | text | parsed files/hunks, intraline and side-by-side views | [app.scope.diff.001](app.scope.diff.md) |
| Log | `.log` | text | entries, start-at-tail/follow, queries, structured fields, timelines | [app.scope.log.001](app.scope.log.md), [app.scope.log.002](app.scope.log.md) |
| Subtitles | `.srt` `.vtt` `.ass` `.ssa` | searchable cue timeline, overlap markers, cue-aware copy/export with parser-loss counts | source/styled modes, media check | [app.scope.subtitle.002](app.scope.subtitle.md), [app.scope.subtitle.003](app.scope.subtitle.md) |
| Tabular text | `.csv` `.tsv` `.tab` | table up to 32 MiB, and raw text | bounded streaming, dialect, sort/filter, types | [app.scope.table.001](app.scope.table.md), [app.scope.table.002](app.scope.table.md) |
| PDF | `.pdf` | page rendering, bookmarks, page-label navigation, responsive page thumbnails in the outline, bounded page-range PNG export | partial pages, facing pages, region/table selection, embedded-asset inventory | [app.scope.pdf.001](app.scope.pdf.md), [app.scope.pdf.006](app.scope.pdf.md), [app.scope.pdf.009](app.scope.pdf.md), [std.gui.pdf.038](std.gui.pdf.md) |
| DOCX | `.docx` | inherited typography, styled headings/outline, paragraphs, tables, pictures, numbered/bulleted lists, bounded default header/footer text, referenced footnotes/endnotes, classic comments, nested tables, vertical merges across grid spans and safe HTTP(S)/mailto hyperlinks | authored pages, per-section layout, comment-range fidelity, complex tables/drawings and other external-link schemes | [app.scope.docx.001](app.scope.docx.md), [app.scope.docx.003](app.scope.docx.md), [app.scope.docx.004](app.scope.docx.md) |
| XLSX | `.xlsx` | virtual sheets, authored geometry, row/column defaults and common cell/numeric styles | unsaved blank-region styles, frozen panes and search | [app.scope.xlsx.001](app.scope.xlsx.md) |
| PPTX | `.pptx`, `.ppsx`, `.pptm` | fitted slides, basic geometry, one-level uniform groups, simple solid connectors, static tables with horizontal and vertical merges, signed bar/column/line charts, positive single-series pies and masters, title list, slide gallery in the outline, text and notes modes; VBA remains inert; legacy presentations and templates receive explicit rejection | table widths/styles/legacy `hMerge`, complex grouped geometry and connector arrowheads, area/scatter/combo/stacked charts and authored chart colors, advanced text fidelity, omission details, full-screen reading and lazy slides | [app.scope.pptx.002](app.scope.pptx.md), [app.scope.pptx.004](app.scope.pptx.md), [app.scope.pptx.005](app.scope.pptx.md), [app.scope.pptx.006](app.scope.pptx.md), [app.scope.pptx.008](app.scope.pptx.md), [app.scope.pptx.009](app.scope.pptx.md), [app.scope.pptx.010](app.scope.pptx.md) |
| ODT | `.odt` | styled prose, headings/outline, lists, simple tables and embedded pictures | authored pages, drawings and annotations | [app.scope.odt.001](app.scope.odt.md) |
| ODS | `.ods` | native sheets, saved formatted values, inherited cell paint and common geometry | complete number styles, drawings, exact geometry and search | [app.scope.ods.001](app.scope.ods.md) |
| ODP | `.odp` | fitted slides, basic styles/masters, positioned text/pictures, title list, text and notes modes | complete drawings, master placeholders and lazy slides | [app.scope.odp.001](app.scope.odp.md) |
| Legacy Office | `.doc` `.xls` `.ppt` | signature | out of scope | — |
| EPUB | `.epub` | chapters, EPUB 2/3 contents, passage-preserving zoom/columns and back/forward | book search, persistent position, paged/flow reading | [app.scope.epub.001](app.scope.epub.md), [app.scope.epub.002](app.scope.epub.md) |
| Comic book | `.cbz` | natural-order single image pages, page jump and optional right-to-left keys | spreads, continuous scroll and saved position | [app.scope.comic.001](app.scope.comic.md) |
| RTF | `.rtf` | formatted prose, inline PNG/JPEG pictures, simple tables and named omissions | richer fidelity and encoding coverage | [app.scope.rtf.001](app.scope.rtf.md) |
| Mail | `.eml` `.msg` | printable mail as text; CFB signature for binary MSG | — | — |
| Notebook | `.ipynb` | ordered Markdown/code cells, plain text outputs/errors, heading outline; active MIME content omitted | cell search, metadata and attachments | [app.scope.notebook.001](app.scope.notebook.md) |
| reStructuredText, AsciiDoc | `.rst` `.adoc` | text | — | — |

#### Images

| Family | Extensions | Today | Missing | Entry |
| --- | --- | --- | --- | --- |
| Raster | `.bmp` `.gif` `.ico` `.jpg` `.png` `.qoi` `.tga` `.tiff` `.webp` | full | pixel, histogram, comparison, progressive huge-image tools | [app.scope.image.001](app.scope.image.md) |
| Vector | `.svg` | full | masks, radial focal points | std.pixel.image.010, std.pixel.image.008 |
| Metadata | EXIF, ICC, XMP | PNG text and EXIF; JPEG/WebP ICC color space, PCS and `desc`/`mluc` names; namespace-qualified XMP title, creator, description, rights, subject, dates and creator tool | other ICC formats, other XMP schemas, color management | [app.scope.image.003](app.scope.image.md) |
| Netpbm | `.pnm` `.pbm` `.pgm` `.ppm` `.pam` `.pfm` | ASCII and packed bitmaps, integer grayscale and RGB up to 16 bits, PAM alpha, floating point PFM | multiple images in one stream | — |
| Legacy raster | `.pcx` `.ras` `.sun` `.sunras` `.xbm` `.wbmp` `.wbm` | PCX monochrome, palette and RGB, PCX monochrome and RGB or gray writing, raw and byte-run Sun raster, X10/X11 and WBMP type 0 monochrome | PCX DCX and CGA palette controls | — |
| SGI and X Window Dump | `.sgi` `.rgb` `.rgba` `.bw` `.xwd` | SGI raw and RLE grayscale, RGB and RGBA; XWD indexed and packed RGB ZPixmap | XWD XY pixmaps and DirectColor ramps | [app.scope.viewers.009](app.scope.viewers.md) |
| FITS | `.fits` `.fts` `.fit` `.fz` | Compatible primary and IMAGE HDU rasters, tiled Rice, GZIP, HCOMPRESS and PLIO, quantized floats, scale, offset and names, primary and tiled writing | Higher-dimensional data | [app.scope.viewers.009](app.scope.viewers.md) |
| MNG and JNG | `.mng` `.jng` | Full-canvas PNG and JNG frames, MNG-LC delays and loops, PNG and JPEG alpha, native MNG-LC and JNG writing | Object composition, partial frames and JNG with only 12-bit JPEG | [app.scope.viewers.009](app.scope.viewers.md) |
| XPM and PICON | `.xpm` `.picon` | XPM2 text and XPM3 C arrays, X11 colors and transparency | XPM1 | [app.scope.viewers.009](app.scope.viewers.md) |
| Brother embroidery | `.pes` `.pec` | Transparent stitch previews with thread changes and jump commands | Design editing and conversion | [app.scope.viewers.009](app.scope.viewers.md) |
| Macintosh QuickDraw | `.pict` `.pct` | PICT v2 full-frame RGB and RGBA component PackBits raster | Drawing commands, indexed pictures, PICT v1 and embedded JPEG | [app.scope.viewers.009](app.scope.viewers.md) |
| JPEG 2000 | `.jp2` `.j2k` `.j2c` `.jpc` | Part 1 gray, RGB and sYCC 4:4:4, 4:2:2 or 4:2:0 with straight alpha, indexed palettes, all packet orders and progression changes, tile parts and 5/3 or 9/7 | Part 2 and HTJ2K | [app.scope.viewers.009](app.scope.viewers.md) |
| JPEG XR | `.jxr` `.wdp` `.hdp` | Bilevel, grayscale, RGB, 4:2:0 and 4:2:2, spatial or frequency packets, separate or interleaved alpha, CMYK and independent components, packed RGB, integer and floating samples, integer, floating, and bilevel writing with 4:2:2 and 4:2:0, optional frequency packets and flexbit trimming | Image sequences and other encoding layouts | [app.scope.viewers.009](app.scope.viewers.md) |
| Seattle FilmWorks | `.sfw` | SFW94A embedded JPEG pictures | SFW93A and PWP albums | [app.scope.viewers.009](app.scope.viewers.md) |
| Kodak Photo CD | `.pcd` | Image Pac levels through 16Base, stored orientation and Photo CD Overview pages | 64Base | [app.scope.viewers.009](app.scope.viewers.md) |
| WordPerfect Graphics | `.wpg` | First indexed or RGB raster in WPG1 and WPG2 | Vector records and image transforms | [app.scope.viewers.009](app.scope.viewers.md) |
| HEIF | `.heic` `.heif` `.hif` `.hej2k` `.heics` `.heifs` | Native HEVC stills, grids, overlays and identity-derived items, JPEG and JPEG 2000 items, 8- and 16-bit uncompressed gray, RGB and YCbCr with alpha, Deflate and zlib, thumbnails, whole-pixel apertures, rotation and mirroring. The image registry opens the first displayable image of supported HEVC sequences, and Video reads the track | HDR transfer, fractional apertures, rotated grid tiles and HEVC writing | [app.scope.viewers.009](app.scope.viewers.md) |
| AVIF | `.avif` | Single-tile SDR palettes through Video and Scope. Gray8, Gray10 and Gray12 reading, Gray8, Gray10 and RGB8 writing, and full-range RGB8 identity color | General AV1 blocks, other sampling, alpha, HDR and sequences | std.pixel.image.026 |
| JPEG XL | `.jxl` | Native unsigned modular gray and RGB stills with alpha, lossless palette or direct writing, EXIF, ICC and gamma, and single-group squeeze and predicted palettes | VarDCT, float, multi-group squeeze, global predicted palettes and animation | std.pixel.image.027 |
| Digital film | `.dpx` `.cin` | DPX single-element gray, RGB and alpha, and Cineon 4.5 interleaved gray and RGB | Multiple elements, DPX RLE and YCbCr, and Cineon line-interleaved or signed samples | [app.scope.viewers.009](app.scope.viewers.md) |
| High dynamic range | `.exr` `.hdr` `.rgbe` | EXR images and indexed parts, Radiance RGBE in linear RGBF32 | Radiance XYZE | — |
| Wavefront rendered raster | `.rla` | Active window, grayscale or RGB with optional matte, unsigned integers through 16 bits and little-endian 32-bit floats | Auxiliary channels, additional images, field rendering and RPF validation | [app.scope.viewers.009](app.scope.viewers.md) |
| Layered | `.psd` `.xcf` | PSD composite and indexed layer selector, XCF v0 through v23 projection, RGB and gray through 32-bit integer or float, nested groups, masks, modern blends and supported clip modes | Floating selections, active effects and further blend modes | [app.scope.viewers.009](app.scope.viewers.md) |
| GPU textures | `.dds` `.ktx2` | indexed levels, layers, faces, slices and visible-first bounded thumbnails; BC1–BC7 decode and owned compressed payloads | direct BC4/BC5/BC7 upload and Basis Universal | std.pixel.image.042 |
| Camera RAW | `.crw` `.cr2` `.cr3` `.nef` `.nrw` `.arw` `.srf` `.sr2` `.raf` `.pef` `.erf` `.orf` `.rw2` `.rwl` `.srw` `.mrw` `.x3f` `.3fr` `.fff` `.iiq` `.dcr` `.kdc` `.dng` | embedded previews, calibrated DNG Bayer with uncompressed and lossless JPEG strips and tiles, companded Apple ProRAW LinearRaw development, and supported Sony, Nikon, Canon, Pentax, Epson, Olympus and Fujifilm sensor paths | additional sensor layouts and operations | [app.scope.image.010](app.scope.image.md) |

#### Audio and video

| Family | Extensions | Today | Missing | Entry |
| --- | --- | --- | --- | --- |
| WAV PCM and float | `.wav` | full, streamed | professional transport/analysis | [app.scope.audio.001](app.scope.audio.md) |
| Raw YUV4MPEG2 video | `.y4m` | full, silent, streamed by frame | the format carries no sound | — |
| Motion JPEG video | `.avi` `.mp4` `.m4v` `.mov` | full with supported container audio and generic chroma sampling | professional transport/inspection | [app.scope.video.001](app.scope.video.md) |
| Compressed audio | `.mp3` `.flac` `.aac` `.ac3` `.eac3` `.ec3` `.dts` `.ogg` `.oga` `.opus` | full, streamed | professional transport/analysis | [app.scope.audio.001](app.scope.audio.md) |
| MP4 audio | `.m4a` | AAC elementary streams and AAC in video containers | standalone AAC-in-M4A playback and MP4 tags | [app.scope.viewers.009](app.scope.viewers.md), [app.scope.audio.008](app.scope.audio.md) |
| Video containers | `.mp4` `.mkv` `.webm` `.mov` `.avi` | AVI structure; others identified | ISO-BMFF and EBML trees | [app.scope.binary.011](app.scope.binary.md) |
| Video playback | `.avi` `.mp4` `.m4v` `.mov` `.mkv` | Motion JPEG, uncompressed AVI, H.264, H.265, MPEG-4 Part 2 | professional transport/inspection; VP9 and AV1 | [app.scope.video.001](app.scope.video.md), [std.video.010](std.video.md), [std.video.011](std.video.md) |
| MIDI | `.mid` `.midi` | piano roll and structure | playback, event lanes, scalable timeline, optional score | [app.scope.midi.001](app.scope.midi.md), [app.scope.midi.014](app.scope.midi.md) |

#### Binaries, containers, and developer artifacts

| Family | Extensions | Today | Missing | Entry |
| --- | --- | --- | --- | --- |
| Windows images | `.exe` `.dll` `.sys` | structure | — | — |
| COFF and archives | `.obj` `.lib` `.a` | structure | — | — |
| ELF and Mach-O | `.so` `.elf` `.dylib` | structure | — | — |
| WebAssembly | `.wasm` | structure | — | — |
| RIFF | `.wav` `.avi` | structure | — | — |
| Swag chunk container | `.scc` | structure through `Core.Scc` | — | — |
| ZIP family | `.zip` `.jar` `.apk` `.vsix` | full tree and stored/Deflate entry preview | nested provenance, archive-wide integrity, encrypted/variant policy | [app.scope.viewers.020](app.scope.viewers.md), [app.scope.archive.002](app.scope.archive.md) |
| Other archives | `.7z` `.rar` `.tar` `.gz` `.xz` `.zst` `.cab` `.msi` | signature | listing, `tar`/`gzip` first | [app.scope.archive.001](app.scope.archive.md) |
| TrueType fonts | `.ttf` `.ttc` | specimen, collection-face selector, and character map | glyph/metric/coverage inspection | [app.scope.font.002](app.scope.font.md), [app.scope.font.003](app.scope.font.md) |
| CFF and web fonts | `.otf` `.woff` `.woff2` | CFF OpenType specimen; WOFF1 font engine | WOFF1 viewer routing; WOFF2 support | [std.truetype.002](std.truetype.md) |
| Program databases | `.pdb` | signature | MSF streams and CodeView match | [app.scope.binary.014](app.scope.binary.md) |
| Databases | `.sqlite` `.db` | signature | schema and bounded table browse | [app.scope.binary.012](app.scope.binary.md) |
| Certificates and keys | `.pem` `.der` `.crt` `.p12` | printable PEM as text; binary inspection otherwise | ASN.1 and X.509 decode | [app.scope.binary.013](app.scope.binary.md) |
| Managed code | `.class` `.dex` | signature | — | — |
| Crash dumps | `.dmp` | none | — | — |
| Disk images | `.iso` `.vhd` | none | — | — |
| Unknown | any | size and entropy; signature only when recognized | — | — |

---
