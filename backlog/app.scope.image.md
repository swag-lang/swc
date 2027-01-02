# Swag Scope Image Viewer Backlog

The current viewer already navigates sibling images, pans, zooms, fits, shows actual pixels,
rotates in either direction, mirrors either axis, resets its temporary transform, and presents
GIF, APNG, and WebP animations on a timeline. The same selector browses TIFF pages, ICO variants,
PSD layers, texture subresources, and OpenEXR parts. This backlog owns professional inspection around the codecs;
missing codec and pixel-format work remains in [std.pixel.image.md](std.pixel.image.md), while
render primitives remain in [std.pixel.md](std.pixel.md).

Reference product: [XnView MP](https://www.xnview.com/en/image-viewer/) and [Gwenview](https://docs.kde.org/trunk_kf6/en/gwenview/gwenview/introduction.html). It is feature evidence for this viewer, not a code or runtime dependency.

### app.scope.image.001 — Step, copy and measure an image probe with decoded sample precision

- Tags: #feature #ui #image
- Evidence: `ImageView.pixelAt` maps pointer positions to decoded picture pixels through pan,
  zoom and the temporary transform. Ctrl+Shift+C copies the last probe's straight 8-bit color
  as hex. Source channel depth, palette index, keyboard stepping, copying coordinates with the
  values and distance/angle measurements are unavailable.
- Next: let the keyboard move a probe one pixel at a time at high zoom and copy its reading, then
  add a non-destructive line/rectangle measurement overlay.
- Done when: stored and converted channel values are distinguished, alpha and out-of-bounds states
  are explicit, keyboard movement reaches individual pixels at high zoom, and distance/size can be
  reported in pixels and physical units when resolution metadata exists.

### app.scope.image.002 — Image analysis lacks advanced scopes and palette inspection

- Tags: #feature #ui #image
- Evidence: the histogram panel counts the whole picture or its visible area at stored precision,
  isolates each channel, and marks clipping at chosen thresholds. Decoders expand indexed colors,
  so a palette and the pixels using an entry are lost. [darktable's scopes](https://github.com/darktable-org/dtdocs/blob/master/content/module-reference/utility-modules/shared/scopes.md)
  also include waveform, RGB parade and vectorscope.
- Next: keep the palette and indices of a PNG or GIF beside its decoded pixels.
- Done when: palette entries link to image pixels, and a waveform, parade and vectorscope read the
  same pixels as the histogram.

### app.scope.image.003 — Expose source and display color management in the Image viewer

- Tags: #feature #conformance #ui #rendering #image
- Evidence: a picture shows in sRGB according to its ICC profile or code points. The information panel names
  the profile and says whether the colors were converted, and a color read from a converted picture is marked `sRGB`.
  The panel does not expose the transfer function, primaries, display target or clipping, and the conversion
  cannot be turned off to read the stored samples.
  For monochrome FITS decoded to floating-point physical values, Scope uses a finite linear
  display range and lists its black and white endpoints for a single image. Normal Pixel decoding
  retains the physical samples. Compare the [Horsehead Nebula plate](https://raw.githubusercontent.com/astropy/astropy-data/268364ef8954367a4d3defadd6bf5fc8b1445542/tutorials/FITS-images/HorseHead.fits).
  The marker follows the item in view, but the slot reserved for it is measured on the first item, so a set that mixes
  profiles can cut it. A picture shown while the full one loads is converted without the marker.
  Converting 24 megapixels takes 50 to 90 ms for a matrix profile at 8 bits, 160 to 200 ms at 16 bits, and 240 to
  460 ms for a lookup profile, on four busy cores; the lookup grid has not been vectorized across pixels.
- Next: define the information and soft-proof controls, then connect them to the color conversion
  and HDR work tracked in std.pixel.001, std.pixel.image.019 and std.pixel.002.
  Add selectable display ranges for scientific frames, including an outlier-resistant stretch
  and manually entered physical endpoints. [Astropy](https://github.com/astropy/astropy/blob/main/astropy/visualization/interval.py)
  exposes manual limits and the ZScale contrast algorithm.
- Done when: the panel names source and display color spaces and untagged assumptions, lets the
  reader compare with conversion disabled, explains tone mapping and clipping, and preserves
  the meaning of source values during screenshots.
- Related: std.pixel.001, std.pixel.image.019, std.pixel.002, std.pixel.003

### app.scope.image.004 — Preserve encoded coordinates across EXIF and temporary transforms

- Tags: #feature #conformance #ui #image
- Evidence: JPEG/PNG and supported RAW opens normalize EXIF orientation. The original tag remains
  in the information sheet, and the probe reports coordinates in the decoded upright picture.
  Selection, measurements and exports need the mapping back to encoded pixel coordinates.
- Next: compose encoded-to-upright and upright-to-view transforms, then expose both coordinate
  spaces in the inspector and export contract.
- Done when: probe, selection and measurement agree for all eight EXIF orientations combined
  with temporary rotation/mirror, and rendered export declares the applied orientation.
- Related: app.scope.image.009

### app.scope.image.005 — Zoom lacks a navigator and a comparison scale across pictures

- Tags: #feature #ui #image
- Next: add a viewport navigator, and an option to keep the zoom and centre from one picture to the next.
- Done when: the navigator can locate and move the viewport, and next/previous can preserve zoom
  and the image-center coordinates when requested.

### app.scope.image.006 — Extend image comparison with diagnostics and per-pixel deltas

- Tags: #feature #ui #image
- Evidence: comparison has linked framing, fit/pixel alignment and amplified RGB and opacity
  differences, which mark the areas only one picture covers and name differing sizes. The dual probe
  gives the two source values; there is no explicit delta, heat-map scale or color-space mismatch
  policy. The difference is computed on the GUI thread, as large as the memory of the machine allows.
- Next: display the color-space differences, then add a per-pixel delta and a heat map with a
  declared scale. Reuse the probe work in app.scope.image.001. Move a large difference off the GUI
  thread.
- Done when: readers can inspect both source values and their delta and distinguish absolute
  difference from a scaled heat map, including when sizes or color spaces differ.
- Related: app.scope.image.001

### app.scope.image.007 — Expose animation timing, raw frames and playback speed

- Tags: #feature #ui #image
- Evidence: the frame summary shows one delay. It does not give a timeline timestamp, raw
  rectangle, disposal or blend information, or a dropped-frame count.
- Next: expose frame metadata through the cached movie and add playback rates from 0.25x to 4x
  within the existing cycle, repeat and folder-continuation policy.
- Done when: timestamps, dropped frames, disposal and blending are visible, raw and composited
  frames can be compared, and invalid timing or disposal reports a warning.

### app.scope.image.009 — Export decoded pictures, frame ranges and rendered views explicitly

- Tags: #feature #conformance #ui #image
- Evidence: Copy Image already copies the upright picture. Pixel and rendered-view copying,
  decoded image export and frame export remain open. The output needs clear orientation,
  color conversion, alpha and compositing rules. [File Viewer Plus 7](https://fileviewerplus.com/features)
  can export individual GIF and APNG frames.
- Next: define raw, decoded-source, and rendered-view interchange products and expose only the forms
  the codec/pixel stack can produce faithfully.
- Done when: raw extraction never transcodes, decoded-source and rendered-view outputs state their
  pixel format, orientation, color space, alpha and frame/page policy, rendered output declares
  conversions, and large exports are cancellable.

### app.scope.image.010 — Keep previews and readable tiles when a large image is incomplete

- Tags: #feature #robustness #memory #rendering #image
- Evidence: reduced JPEG and RAW previews can publish during full decode. Supported addressable
  BMP/TIFF inputs already open from a bounded fit overview and use visible tiles, covered in
  `viewers/image/largeimage.swg`. A bad overview read falls back to full decode and the viewer
  has no region-level finding model for damaged inputs.
- Next: preserve a usable overview, publish per-region validity for a partially damaged raster,
  and schedule visible region requests before offscreen work as additional readers become available.
- Done when: a damaged fixture shows valid and unavailable regions distinctly, replacement
  cancels outstanding requests, and transforms and decoder memory ceilings remain in force.
- Related: app.scope.viewers.004, std.pixel.image.038, std.pixel.image.039

### app.scope.image.016 — Inspect and copy source image metadata by namespace

- Tags: #feature #conformance #security #ui #image
- Evidence: Picture uses selected EXIF, ICC, PNG text and XMP facts in the information sheet.
  Unknown tags, duplicate or conflicting values, IPTC and private maker metadata are unavailable
  as source records. [ExifTool](https://github.com/exiftool/exiftool) exposes grouped tags and
  machine-readable extraction across image formats.
- Next: expose a read-only metadata tree beginning with one JPEG carrying EXIF, XMP and IPTC.
  Preserve namespace, tag ID, origin, repeat values and a bounded raw representation.
- Done when: a photographer can distinguish original and derived facts, find image coordinates or
  copyright tags by source group, export selected records, and inspect warnings when metadata is
  truncated. Sharing can omit location and other selected private fields.
- Related: app.scope.image.003, app.scope.viewers.006

### app.scope.image.017 — Choose a RAW preview and compare it with sensor development

- Tags: #feature #ui #rendering #image
- Evidence: the RAW viewer can publish an embedded thumbnail and replace it with a supported
  sensor development. It labels a half-resolution sensor preview, but readers cannot choose a
  valid embedded preview independently, compare the two, or see development parameters.
  [LibRaw](https://github.com/LibRaw/LibRaw) exposes raw sensor data and embedded thumbnails independently.
- Next: keep independently named embedded and developed renditions on the same document, and
  report their source dimensions and applied orientation before adding comparison.
- Done when: a RAW fixture with distinct renditions can show each by choice; development facts
  state the available demosaic, color and scaling policy, and a missing rendition does not hide
  the one that can be read.
- Related: app.scope.image.003, app.scope.image.006, app.scope.image.010

### app.scope.image.018 — Select and copy text recognized in a picture

- Tags: #feature #ui #i18n #image #font
- Evidence: a screenshot or a photo of a document shows text the reader can neither select nor
  copy.
- Next: run std.neural.012 on the current picture on request, overlay the recognized lines on
  their regions, and let the user select, copy and search them like text. Register
  `scope.image.recognizeText`.
- Done when: recognized lines align with the pixels at every zoom and rotation, selection follows
  reading order, low-confidence lines are distinguishable, and the overlay can be hidden.
- Related: std.neural.012, app.capture.048, app.scope.search.004
