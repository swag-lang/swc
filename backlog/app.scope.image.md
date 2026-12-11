# Swag Scope Image Viewer Backlog

The current viewer already navigates sibling images, pans, zooms, fits, shows actual pixels,
rotates in either direction, mirrors either axis, resets its temporary transform, and presents
GIF, APNG, and WebP animations on a timeline. The same selector browses TIFF pages, ICO variants,
PSD layers, texture subresources, and OpenEXR parts. This backlog owns professional inspection around the codecs;
missing codec and pixel-format work remains in [std.pixel.image.md](std.pixel.image.md), while
render primitives remain in [std.pixel.md](std.pixel.md).

### app.scope.image.007 — Expose animation timing, raw frames and playback speed

- Evidence: the frame summary shows one delay. It does not give a timeline timestamp, raw
  rectangle, disposal or blend information, or a dropped-frame count.
- Next: expose frame metadata through the cached movie and add playback rates from 0.25x to 4x
  within the existing cycle, repeat and folder-continuation policy.
- Done when: timestamps, dropped frames, disposal and blending are visible, raw and composited
  frames can be compared, and invalid timing or disposal reports a warning.

### app.scope.image.003 — Expose source and display color management in the Image viewer

- Evidence: ICC inspection in the information panel covers profile identity. It does not expose
  the active transfer function, primaries, display target or clipping.
- Next: define the information and soft-proof controls, then connect them to the color conversion
  and HDR work tracked in std.pixel.001, std.pixel.image.019 and std.pixel.002.
- Done when: the panel names source and display color spaces and untagged assumptions, lets the
  reader compare with conversion disabled, explains tone mapping and clipping, and preserves
  the meaning of source values during screenshots.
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

### app.scope.image.010 — Publish visible image tiles progressively and retain undamaged regions

- Evidence: the viewer can publish reduced JPEG and RAW previews while full decode runs, with
  row-boundary cancellation in JPEG and lossless JPEG Bayer. It still needs general progressive
  or region publication for large standalone rasters. Preserve view transforms, the `DecodeOptions`
  ceilings and the default 64 MiB animation cache budget.
- Next: choose one large standalone raster format and connect its progressive or region decoder
  to background publication. Prioritize visible tiles and add a partially damaged input.
- Done when: metadata and a bounded preview appear before full decode where possible, visible
  tiles take priority, replacement cancels promptly, and damage is marked without losing valid regions.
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
