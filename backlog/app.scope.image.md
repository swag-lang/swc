# Swag Scope Image Viewer Backlog

The current viewer already navigates sibling images, pans, zooms, fits, shows actual pixels,
rotates in either direction, mirrors either axis, resets its temporary transform, and presents
GIF, APNG, and WebP animations on a timeline. The same selector browses TIFF pages, ICO variants,
PSD layers, texture subresources, and OpenEXR parts. This backlog owns professional inspection around the codecs;
missing codec and pixel-format work remains in [std.pixel.image.md](std.pixel.image.md), while
render primitives remain in [std.pixel.md](std.pixel.md).

### app.scope.image.007 — Animated images have no frame-step, speed, or disposal inspection

- Evidence: GIF, APNG, and WebP playback share play/pause, a frame slider, and frame count. The
  shared playback mode now stops after a cycle, repeats, or continues through the folder, with
  manual seeking kept separate from cycle completion. Ctrl+Page Up and Page Down step one frame,
  named Previous and Next Frame in the lens for an animation, and a paused animation's summary
  gives the delay of the frame in view, the encoded one or the default the movie plays it at.
  Timestamps, playback speed, disposal/blend metadata, composited-versus-raw frame view, and
  dropped-frame indicators remain absent.
- Next: expose animation frame metadata and complete the transport around the existing cached movie.
- Done when: timestamps are visible, 0.25x–4x rates work with the existing loop policy, raw and
  composited frames can be compared, and invalid timing/disposal warns.

### app.scope.image.003 — Color management and HDR state are invisible to the reader

- Evidence: the image information panel now inspects WebP ICC and sequenced JPEG ICC profiles for
  their source color space, PCS, and supported `desc`/`mluc` identity, explicitly without implying
  conversion. std.pixel.001/std.pixel.image.019 still record that the pixel stack has no color
  conversion pipeline; transfer function, primaries, display target, and out-of-gamut/clipping status
  are not interpreted.
- Next: define the viewer information and soft-proof controls now, then connect them to the pixel
  color pipeline as it lands.
- Done when: source and display color spaces are named, embedded profiles can be inspected,
  untagged assumptions are explicit, color conversion can be toggled for diagnosis, HDR content
  has a declared tone-map/output path, and screenshots never silently redefine source values.
- Related: std.pixel.001, std.pixel.image.019, std.pixel.002, std.pixel.003

### app.scope.image.004 — Source orientation is not distinguished from the temporary view transform

- Evidence: the viewer has a complete non-destructive dihedral view transform and its information
  panel reports EXIF orientation, but there is no normalized orientation value. Coordinate consumers have no
  shared source-to-display coordinate contract.
- Next: define one coordinate mapping for image dimensions, pan, selection, probes, animation
  frames, and the products in app.scope.image.009, with normalized source orientation applied
  during loading.
- Done when: source orientation and temporary orientation are stated separately; every image
  coordinate consumer agrees with the displayed transform; raw export keeps source bytes; and
  rendered export declares the applied orientation.
- Related: app.scope.image.009

### app.scope.image.010 — Huge and damaged images cannot degrade progressively

- Evidence: `Movie.maxCacheBytes` now bounds cached frames to 64 MiB by default and `DecodeOptions`
  bounds input, frame count, and per-image storage. Swag Scope can show a small embedded RAW
  preview or a reduced JPEG raster while the worker decodes the largest preview. For calibrated
  DNG Bayer data, it can develop a smaller first picture using the same samples as the full raster.
  The larger raster preserves the view transform and zoom. Closing or switching viewers can
  cancel JPEG and lossless JPEG Bayer decoding at a row boundary.
- A warm Linux Release headless run reduced the first render from 105 to 14 ms for a Canon
  5D Mark IV CR2 and from 82 to 12 ms for a Nikon Z6 NEF. A synthetic 271 MB DNG with
  only a 30-megapixel JPEG rendered an 840 × 560 first frame in 40 ms, down from 112 ms.
  For a DNG built from Ricoh GR III Bayer data, the first render went from 124 to 17 ms
  with a 750 × 500 first picture. The full 3000 × 2000 preview followed in 116 ms.
  A derivative of the same Ricoh capture in 384 uncompressed U16 tiles first renders in 24 ms
  and finishes in 42 ms with three cores available. The native one-core raster takes 36.8 ms,
  compared with 260.6 ms for LibRaw 0.21.4 at the same crop. The Swag raster is identical to
  the original uncompressed strip layout. Four real iPhone HEIC files first render their
  embedded previews in 8 to 13 ms in a warm headless run. For a JPEG 2000 HEIF
  primary with no thumbnail, both progressive loading and Explorer can decode a
  smaller native resolution directly. The rotated RGBA16 test checks the exact
  7 × 9 level. In Video, a 1920 × 1080 HEIF derivative takes 17.32 ms for the
  480 × 270 preview and 67.52 ms for the full image. OpenJPEG decodes the same
  reduced raw codestream in 13.13 ms. Cancellation of an in-progress HEIF
  grid waits for its current tiles to finish. The 48-tile iPhone 13 median cancellation wait
  fell from 600 to 4 ms when requested after 25 ms of work.
- The Nikon COOLSCAN IV ED NEF opens its 869 x 593 embedded JPEG through Nikon Scan
  maker-note offsets. The one-core Linux Release median is 4.44 ms for the NEF and
  8.59 ms for resident ExifTool extraction and libjpeg-turbo with the same JPEG payload.
  Scope first displays the preview in 10.0 ms in the median of seven warm opens.
  [Nikon Scan sample](https://github.com/sdcb/Sdcb.LibRaw.TestData/blob/3126723f0f79aa9dd7333fe0a46503d36ada78cf/files/nikon_coolscan_load_raw_NEF_from_Nikon_Scan_4.0.3_at_600dpi.nef)
- A real iPhone 12 Pro DNG with its embedded JPEG and mask omitted exercises the LinearRaw
  path. Swag reconstructs all 36,578,304 raw samples identically to Adobe DNG SDK and the
  half-resolution sRGB preview differs from Adobe by 0.104 levels on average at the same
  sample centers. On one pinned core, median Linux Release decode is 491 ms for Swag.
  Adobe DNG SDK 1.7.1 takes 883 ms for decode, linearization and render at the same output
  dimensions with its own resampling. LibRaw 0.21.4 takes 906 ms to develop RGB and select
  the same sample centers. With four cores available, Swag takes 178 ms, or 76 ms for a
  672 x 504 raster. Scope displays the LinearRaw derivative in 200 ms on a warm open.
  The original DNG uses its rendered JPEG and first displays in 73 ms in the same test.
  Vectorizing the color transforms reduces paired one-core medians from 495 to 372 ms
  and reduced-raster medians from 213 to 200 ms. Eight of 9,144,576 RGB values round
  differently by one level, and the raw samples remain exact. On four cores Scope first
  displays the LinearRaw image in 162 ms in the median of three warm opens.
  A 10-bit Huffman lookup for RGB tiles reduces paired tile-decode medians from 173.2
  to 161.9 ms and the full preview from 373.6 to 353.6 ms on one core. Full and reduced
  RGB8 checksums and all source samples are identical across the lookup widths.
  [CC0 source capture](https://raw.pixls.us/getfile.php/4264)
- A Nikon D6 and Z6 without stored previews develop half-resolution Bayer previews.
  On one core the D6 12-bit and 14-bit rasters take 34.49 and 34.94 ms with Swag
  against 161.08 and 155.19 ms with LibRaw 0.21.4. The Z6 takes 139.76 vs 558.60 ms.
  The output geometry matches and each renderer uses its own color pipeline. Full and
  reduced Swag outputs match DNGs made from the independently decoded mosaics.
- Combining group sign reads, SIMD wavelet reconstruction and Bayer packing takes
  Nikon Z6III HE DX unpacking from 161.78 to 102.64 ms on one core. In the paired
  comparison with ticoraw 0.2.0, Swag takes 99.19 ms against 214.25 ms. All
  10,688,000 raw samples match, as do the samples in 48 synthetic profiles.
  SIMD unpack of long four-bit bands reduces the 6048 × 4032 raw-group
  control from 198.94 to 181.34 ms. The real Z6III capture retains its measured
  decode time and all 55 tested mosaics are exact.
- A Nikon D4S sRGB small NEF without a stored preview develops its 2464 × 1640
  YCbCr sensor image in 23.64 ms on one core versus 52.72 ms using LibRaw unpack
  and the same sRGB conversion. All 12,122,880 output bytes match. Scope first
  displays an 822 × 547 preview in 14.7 ms and the full image in 47.4 ms,
  medians of six warm headless opens with three cores.
- A Fujifilm XF10 RAF with unusable embedded JPEGs renders directly from the
  mapped 14-bit mosaic. On a 43 MB capture, Scope first displays 750 × 500 in
  23.7 ms and the full 3000 × 2000 preview in 53.5 ms, medians of six warm opens.
  On one core this crop renders in 25.39 ms in Swag versus 214.28 ms in LibRaw.
  A DNG constructed from LibRaw's independently unpacked mosaic has the same
  pixels as the RAF when rendered with the same calibration. Reading pairs of
  packed samples speeds the four reduced sizes by 5–12% with identical pixels.
- The Sony ARW2 sensor path reproduces 24,337,152 camera-linearized Bayer samples
  from an α7 III and 5,271,552 from an α7S exactly against LibRaw. On one core,
  native Swag takes 10.23 and 2.21 ms versus 129.31 and 23.61 ms for LibRaw.
  Without a stored JPEG, the α7 III develops a calibrated 3000 × 2000 preview
  in 36.77 ms versus 279.01 ms in LibRaw at the same crop using its own color
  processing. Seven preview sizes match a reference DNG built from LibRaw's
  sensor samples with the same calibration. Scope first displays 750 × 500
  in 27.3 ms and the full preview in 130.2 ms across warm headless opens.
  The Sony ZV-E1's 54 lossless JPEG Bayer tiles have 14,155,776 exact samples
  against LibRaw. In an interleaved one-core run, sensor unpacking takes
  55.23 ms in Swag versus 223.13 ms in LibRaw.
  Independent tile workers reduce Swag to 19.93 ms on three cores with
  identical Bayer samples. A derived uncompressed α7 III fixture also
  matches LibRaw's Bayer samples, taking 6.18 ms versus 39.89 ms on one core.
  The full developed crop matches a DNG built from that mosaic and calibration.
  With its preview JPEGs unavailable, the ZV-E1 can develop the 2120 × 1416
  recorded crop. It matches the equivalent DNG at four preview sizes.
  On the same crop, Swag develops the ZV-E1 in 77.55 ms against 311.13 ms
  in LibRaw using its own processing. The DSLR-A330's classic Sony ARW
  stream reproduces 10,119,040 samples exactly in 50.28 ms versus 189.95 ms
  in LibRaw with one core.
  The FileSamples Nikon D3 uses the complete 2832 × 4256 embedded JPEG.
  Its preview directory holds a final YCbCr positioning entry beyond the
  declared entry count. The decoded output matches the extracted JPEG.
  Swag also reproduces all 12,195,072 Bayer samples from this D3 using its
  existing Huffman path. On one core it takes 71.53 ms versus 179.23 ms
  in LibRaw, with the complete native-endian mosaic matching byte for byte.
  The COOLPIX P7100 NRW has three usable JPEG sizes. The 640 × 480 rendering
  takes 0.67 ms versus 0.98 ms in LibRaw and libjpeg-turbo. Full 3648 × 2736
  rendering takes 20.58 versus 21.51 ms. Native Bayer unpacking preserves
  all 10,054,016 samples and takes 2.27 versus 40.92 ms with one core.
  Sony DSC-R1 SR2 and DSC-F828 SRF unpack in 2.09 and 2.17 ms versus 15.20
  and 10.53 ms in LibRaw. Their full stored mosaics and CFA layouts match.
  On a 900 × 600 headless Scope surface, the FileSamples D3 paints its
  color-managed 212 × 320 preview in 10.6 ms versus 67.7 ms for the previous
  708 × 1064 reduced JPEG. The paired run alternates four batches of six opens.
  The first open takes 22.3 versus 71.1 ms. The full 2832 × 4256 image takes
  96.0 versus 154.3 ms warm.
  Native 24 MP Sony α7III ARW2 unpacking takes 5.67 ms with three workers,
  down from 9.15 ms, with identical Bayer samples.
  DSC-R1 and α7S fallback previews are developed from the sensor when the
  embedded JPEGs are unavailable. Swag takes 9.92 ms for the 1962 × 1304
  DSC-R1 and 6.49 ms for the 1392 × 936 α7S. LibRaw takes 86.14 and
  58.69 ms with its own color pipeline at the same output dimensions.
  The 54-tile ZV-E1 lossless JPEG kernel takes 49.04 ms versus 61.85 ms,
  with all 14,155,776 Bayer samples identical.
  The Nikon Huffman kernel keeps the next bit at a fixed position. On the
  FileSamples D3 it takes 47.73 ms versus 66.57 ms. Two other Nikon captures
  improve from 56.45 and 79.43 ms to 38.75 and 56.73 ms. All mosaics match.
  Through the public Nikon sensor loader, an interleaved D3 benchmark takes
  49.81 ms versus 67.89 ms before the change and 177.52 ms in LibRaw.
  The three 12,195,072-sample outputs are byte-identical. Direct lossless
  sample storage and padded curve lookup reduce the public sensor decode on
  D3S from 41.90 to 36.92 ms CPU, versus 184.36 ms in LibRaw. D4 takes
  53.87 versus 57.60 ms before and 266.02 ms in LibRaw. On the FileSamples
  D3, the same paired series measures 46.55 versus 48.38 and 194.03 ms.
  Five independent controls agree with LibRaw on all 69,435,776 samples.
  With no embedded preview, Nikon D3, D3S and D4 develop calibrated Bayer previews.
  The D3 Capture rotation keeps the derived preview upright. Matching-crop
  RGB8 development in the public API takes 75.04, 61.06 and 87.54 ms CPU,
  versus 303.89, 288.66 and 414.31 ms in LibRaw with its color pipeline.
  Panasonic DC-S5 C7 sensor decoding matches all 24,288,768 samples in LibRaw.
  Its public sensor decode takes 9.33 versus 28.77 ms. The JPEG-free RW2 develops
  a 3000 × 2000 native RGB8 image in 41.11 versus 245.28 ms with the same crop.
  Pixel delivers a 750 × 500 preview callback in 14.06 ms in the public API
  comparison. In a separate interleaved series, reading the preview's Bayer
  rows directly reduces that callback from 31.55 to 15.38 ms wall time.
  The full image and five checked crop sizes keep the same RGB8 pixels.
  In the headless Scope viewer, opening the 43.5 MB JPEG-free RW2 paints the
  750 × 500 preview in 22.03 ms and the 3000 × 2000 final image in 70.83 ms.
  Both are medians over 20 warm runs pinned to three cores.
  Native Panasonic C4/C6 decoding matches 57,988,224 sensor samples in
  LibRaw across the FileSamples FZ70, G9, LX7 and GH5M2. Their CPU times
  are 19.31, 26.77, 2.54 and 46.89 ms, against 119.70, 143.50, 13.02
  and 80.69 ms. FZ70 RGB8 development at the same crop takes 44.37
  versus 265.71 ms. Reusing the preview rows brings the first callback
  from 30.26 to 12.70 ms on FZ70, 38.80 to 13.04 ms on G9, and 62.62 to
  18.47 ms on GH5M2, with the same final pixels. The DC-S9 C8 decoder
  matches all 24,160,256 sensor samples. The native kernel takes 89.13 ms
  versus 316.10 ms in LibRaw with its C8 implementation.
  Two workers reduce the isolated C8 kernel from 86.84 to 47.77 ms wall time.
  The public API returns the same 24,160,256 samples with either worker count.
  With the embedded JPEG removed, the calibrated DC-S9 preview matches five
  developments of the reference mosaic. The first 750 × 500 Pixel callback
  takes 69.83 ms wall time with two workers versus 91.56 ms with one. The final
  3000 × 2000 render takes 87.63 versus 118.00 ms.
  The 27.68 MB JPEG-free DC-S9 paints its 750 × 500 preview in 84.59 ms
  and its 3000 × 2000 final image in 99.37 ms in the headless Scope viewer.
  The 43.52 MB DC-S5 takes 21.85 and 70.60 ms in the same series. Each is
  the median of 20 warm opens on three cores.
  A low-bit-first C8 reservoir reduces the public DC-S9 sensor decode from
  85.04 to 79.01 ms on one worker and the public preview decode from 87.26
  to 83.87 ms. The full 24,160,256-sample mosaic remains exact against the
  pinned LibRaw output (LibRaw sensor decode: 300.48 ms). In 40 headless
  Scope first-paint samples on three workers, the same JPEG-free RAW improves
  from 79.14 to 69.87 ms for the 750 × 500 preview and from 89.89 to 84.32 ms
  for the 3000 × 2000 final image; every open completes with the expected
  dimensions and no decode failure.
  Sony α7R III uncompressed Bayer develops the recorded crop from a
  JPEG-free 85.77 MB capture. Three-core Scope paints the oriented 442 × 663
  preview in 14.91 ms and the 2652 × 3976 final image in 49.88 ms, warm.
  The native sensor API takes 15.89 ms on one core versus 75.59 in LibRaw
  and produces all 42,560,000 samples exactly. One-core full development
  takes 38.64 versus 325.96 ms with the same crop and output dimensions.
  Direct word loads and bounded row jobs speed up reduced Bayer
  development for the α7R III. The 1988 × 1326 render takes 32.92 versus
  36.80 ms with one worker and 20.21 versus 39.59 ms with three.
  Both produce identical RGB pixels.
  The DSLR-A330 develops a 1939 × 1300 preview when JPEGs are unavailable.
  The recorded crop and RGB output dimensions match the LibRaw comparison,
  with 59.41 ms CPU in Swag and 262.43 ms in LibRaw. The revised entropy
  reservoir reduces the native kernel from 48.35 to 43.47 ms and preserves
  the complete Bayer mosaic.
  Pentax K10D and K-5 PEF reproduce their Bayer samples exactly in
  36.71 and 80.61 ms on one core, against 166.50 and 297.60 ms in
  LibRaw. Without usable JPEG data, matched-crop development takes
  52.84 and 101.73 ms versus 252.79 and 417.47 ms, with fully developed
  RGB checked against equivalent DNGs.
  Canon EOS 350D, 5D Mark II, 5D Mark IV, and 5DS now expose their
  lossless JPEG Bayer strips and develop previews when the stored JPEG
  is unavailable. All 114,145,056 sensor samples agree with LibRaw,
  including the 52.66 MP FileSamples 5DS mosaic and unequal slice widths.
  Twenty preview rasters match equivalent uncompressed DNGs byte for byte.
  On the 350D Swag takes 30.08 ms CPU to unpack and 43.18 ms to develop,
  versus 165.90 and 216.17 ms in LibRaw at matched geometry.
  Scope AOT first displays the JPEG-less 5D Mark IV at 448 × 672 in
  158.0 ms and the JPEG-less FileSamples 5DS at 724 × 483 in 355.9 ms
  on the same three-core affinity. The full previews follow at 184.1
  and 394.0 ms. On one core the 5DS SOF3 decode accounts for 265.9 ms
  of 272.6 ms measured through the native reduced-preview API.
  EOS 40D sRAW uses a separate 2:1 luma and chroma path. The authentic
  1944 × 1296 file matches LibRaw's camera-linear RGB and takes 22.29
  versus 107.61 ms to unpack on one core. Scope can develop it when the
  stored JPEG is unavailable and preserves the recorded orientation.
  The FileSamples 5DS sensor takes 263.50 ms CPU in Swag and 1244.13 ms
  in LibRaw. At matched 4344 × 2896 preview geometry, development takes
  332.72 versus 1650.26 ms. Sharing identical Huffman tables for equal
  sensor slices reduces the first native 724 × 483 callback from 272.98
  to 260.65 ms wall. All four mosaics remain exact. The unequal-slice
  5D Mark II takes 126.18 versus 127.41 ms before the specialization.
- Next: connect progressive or region decoding to background publication, beginning with one large
  standalone raster format and retaining the existing cache ceilings.
- Done when: metadata and a bounded preview appear before full decode where possible, visible
  tiles have priority, cancellation is prompt, and partial damage is marked without discarding valid
  regions.
- Related: app.scope.viewers.004, std.pixel.image.038, std.pixel.image.039

### app.scope.image.001 — The pixel probe cannot be copied, stepped or measured with

- Evidence: the pointer over a picture reads its pixel (counted in the stored picture through
  zoom, pan, rotation and mirror, `ImageView.pixelAt`) and its straight 8-bit color and opacity
  into a slot of its own before the zoom on the reading line. The slot is reserved at the width
  of the widest reading for the picture, so nothing else on the line moves as the pointer comes
  and goes; it gives way, rather than cut the summary, where the line is too narrow for both
  (`Viewer.Host.createYieldingReading`), and embedded previews leave it out. The color of the pixel read last can be copied as `#RRGGBB`, or
  `#RRGGBBAA` when it is not opaque, from the lens, which names it and where it is, or with
  Ctrl+Shift+C. Stored channel depth, premultiplied versus straight values, palette index,
  physical resolution, keyboard stepping between pixels, a copy of the whole reading, and distance
  or angle between points are absent.
- Next: let the keyboard move a probe one pixel at a time at high zoom and copy its reading, then
  add a non-destructive line/rectangle measurement overlay.
- Done when: stored and converted channel values are distinguished, alpha and out-of-bounds states
  are explicit, keyboard movement reaches individual pixels at high zoom, and distance/size can be
  reported in pixels and physical units when resolution metadata exists.

### app.scope.image.002 — Image analysis has no histogram, channel, clipping, or transparency views

- Evidence: the viewer renders the composite only. For a still picture with 8-bit alpha, the
  information sheet says whether the alpha hides anything: none of it, or the share of pixels it
  makes wholly transparent and the share it lets show through. It cannot isolate R/G/B/A or
  luminance, show per-channel histograms, mark clipped shadows/highlights, visualize alpha, or
  inspect indexed palettes.
- Next: compute cancellable bounded histograms and add temporary channel/transparency overlays.
- Done when: histogram scope states whole image or selection, high-bit-depth data is binned
  without forced 8-bit loss, channels and alpha can be inspected independently, clipping thresholds
  are configurable, and palette entries link to image pixels.

### app.scope.image.005 — Zoom lacks navigator, numeric entry, interpolation choice, and comparison scale

- Evidence: the information band now exposes a clickable percentage with common presets, actual
  size, and fit. There is no arbitrary numeric entry, fit-width/height, overview navigator,
  pixel-grid threshold, nearest-versus-smooth sampling control, or lockable scale across sibling
  images.
- Next: add arbitrary numeric entry, a small optional navigator, and sampling mode to the existing
  zoom control.
- Done when: numeric zoom, Fit All/Width/Height, pixel grid, and sampling policy are explicit;
  the navigator shows and moves the viewport; and next/previous can preserve zoom and image-center
  coordinates when requested.

### app.scope.image.006 — Images cannot be compared side by side, overlaid, or by difference

- Evidence: sibling navigation replaces the current image. There is no synchronized pair, flicker,
  opacity wipe, difference/heat map, alignment, or per-pixel delta readout.
- Next: build a two-image comparison surface with synchronized transform and an explicit
  alignment anchor, reusing app.scope.003's paired presentation and app.scope.image.001's probe.
- Done when: side-by-side, overlay, flicker, absolute difference, and heat-map modes work;
  pan/zoom can synchronize; size/color-space mismatches are stated; and the pixel probe reports
  both values plus delta.
- Related: app.scope.003, app.scope.image.001

### app.scope.image.009 — The displayed image cannot be copied or exported with an explicit transformation policy

- Evidence: Copy Image already copies the upright picture. Pixel and rendered-view copying,
  decoded image export and frame export remain open. The output needs clear orientation,
  color conversion, alpha and compositing rules. [File Viewer Plus 7](https://fileviewerplus.com/features)
  can export individual GIF and APNG frames.
- Next: define raw, decoded-source, and rendered-view interchange products and expose only the forms
  the codec/pixel stack can produce faithfully.
- Done when: raw extraction never transcodes, decoded-source and rendered-view outputs state their
  pixel format, orientation, color space, alpha and frame/page policy, rendered output declares
  conversions, and large exports are cancellable.
