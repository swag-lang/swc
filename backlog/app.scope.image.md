# Swag Scope Image Viewer Backlog

The current viewer already navigates sibling images, pans, zooms, fits, shows actual pixels,
rotates in either direction, mirrors either axis, resets its temporary transform, and presents
GIF, APNG, and WebP animations on a timeline. The same selector browses TIFF pages, ICO variants,
PSD layers, texture subresources, and OpenEXR parts. This backlog owns professional inspection around the codecs;
missing codec and pixel-format work remains in [std.pixel.image.md](std.pixel.image.md), while
render primitives remain in [std.pixel.md](std.pixel.md).

Reference product: [XnView MP](https://www.xnview.com/en/image-viewer/) and [Gwenview](https://docs.kde.org/trunk_kf6/en/gwenview/gwenview/introduction.html). It is feature evidence for this viewer, not a code or runtime dependency.

### app.scope.image.001 — Step, copy and measure an image probe with decoded sample precision

- Evidence: `ImageView.pixelAt` maps pointer positions to decoded picture pixels through pan,
  zoom and the temporary transform. Ctrl+Shift+C copies the last probe's straight 8-bit color
  as hex. Source channel depth, palette index, keyboard stepping, copying coordinates with the
  values and distance/angle measurements are unavailable.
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
  inspect indexed palettes. [darktable's scopes](https://github.com/darktable-org/dtdocs/blob/master/content/module-reference/utility-modules/shared/scopes.md)
  include per-channel histograms, waveform, RGB parade and vectorscope.
- Next: compute cancellable bounded histograms and add temporary channel/transparency overlays.
- Done when: histogram scope states whole image or selection, high-bit-depth data is binned
  without forced 8-bit loss, channels and alpha can be inspected independently, clipping thresholds
  are configurable, and palette entries link to image pixels.

### app.scope.image.003 — Expose source and display color management in the Image viewer

- Evidence: ICC inspection in the information panel covers profile identity. It does not expose
  the active transfer function, primaries, display target or clipping.
  For monochrome FITS decoded to floating-point physical values, Scope uses a finite linear
  display range and lists its black and white endpoints for a single image. Normal Pixel decoding
  retains the physical samples. Compare the [Horsehead Nebula plate](https://raw.githubusercontent.com/astropy/astropy-data/268364ef8954367a4d3defadd6bf5fc8b1445542/tutorials/FITS-images/HorseHead.fits).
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

- Evidence: JPEG/PNG and supported RAW opens normalize EXIF orientation. The original tag remains
  in the information sheet, and the probe reports coordinates in the decoded upright picture.
  Selection, measurements and exports need the mapping back to encoded pixel coordinates.
- Next: compose encoded-to-upright and upright-to-view transforms, then expose both coordinate
  spaces in the inspector and export contract.
- Done when: probe, selection and measurement agree for all eight EXIF orientations combined
  with temporary rotation/mirror, and rendered export declares the applied orientation.
- Related: app.scope.image.009

### app.scope.image.005 — Zoom lacks navigator, numeric entry, interpolation choice, and comparison scale

- Next: extend the zoom control with arbitrary percentages, fit-width and fit-height, a viewport
  navigator, nearest/smooth sampling and a pixel-grid threshold.
- Done when: the navigator can locate and move the viewport, sampling and the pixel grid are
  explicit, and next/previous can preserve zoom and the image-center coordinates when requested.

### app.scope.image.006 — Extend image comparison with diagnostics and per-pixel deltas

- Evidence: comparison has linked framing, fit/pixel alignment and amplified RGB differences.
  The dual probe gives the two source values; there is no explicit delta, heat-map scale or
  color-space mismatch policy.
- Next: display the size and color-space differences, then add a per-pixel delta and a heat map
  with a declared scale. Reuse the probe work in app.scope.image.001.
- Done when: readers can inspect both source values and their delta and distinguish absolute
  difference from a scaled heat map, including when sizes or color spaces differ.
- Related: app.scope.image.001

### app.scope.image.007 — Expose animation timing, raw frames and playback speed

- Evidence: the frame summary shows one delay. It does not give a timeline timestamp, raw
  rectangle, disposal or blend information, or a dropped-frame count.
- Next: expose frame metadata through the cached movie and add playback rates from 0.25x to 4x
  within the existing cycle, repeat and folder-continuation policy.
- Done when: timestamps, dropped frames, disposal and blending are visible, raw and composited
  frames can be compared, and invalid timing or disposal reports a warning.

### app.scope.image.009 — Export decoded pictures, frame ranges and rendered views explicitly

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

- Evidence: a screenshot or a photo of a document shows text the reader can neither select nor
  copy.
- Next: run std.neural.012 on the current picture on request, overlay the recognized lines on
  their regions, and let the user select, copy and search them like text. Register
  `scope.image.recognizeText`.
- Done when: recognized lines align with the pixels at every zoom and rotation, selection follows
  reading order, low-confidence lines are distinguishable, and the overlay can be hidden.
- Related: std.neural.012, app.capture.048, app.scope.search.004
