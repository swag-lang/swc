# Swag Scope Font Viewer Backlog

The Font viewer opens TrueType and supported OpenType faces, selects readable members of a
collection, and presents an editable specimen and a paged Unicode map. Font parsing, shaping,
hinting and color-glyph engines are tracked in [std.truetype.md](std.truetype.md).

Reference product: [FontForge metrics view](https://fontforge.org/docs/ui/mainviews/metricsview.html). It is feature evidence for this viewer, not a code or runtime dependency.

### app.scope.font.004 — Inspect localized SFNT names and validate original table records

- Tags: #feature #conformance #ui #i18n #font
- Evidence: the information sheet shows the selected face's family, style, units per em,
  version, designer, copyright and OS/2 weight and embedding permissions. It also shows the
  best readable full and PostScript names, unique identifier, manufacturer, vendor ID,
  description, license text and license URL when the font declares them (`TrueType.FaceIdentity`).
  ABeeZee Regular's visible identity agrees with the same font's TTX dump. The Lens now shows and
  copies the original SFNT or TTC directory. All 19 BIZ UDGothic Regular tags, offsets, lengths and
  recorded checksums agree with TTX. Individual localized records, source dates, PANOSE,
  width/classification and the declared OS/2 code pages are still absent. Longer two-column readings can still be elided.
  [ABeeZee Regular](https://github.com/google/fonts/blob/main/ofl/abeezee/ABeeZee-Regular.ttf) ·
  [BIZ UDGothic Regular](https://github.com/google/fonts/blob/01ac47e0b1cddbc298334c69a5dfafb0205ffa28/ofl/bizudgothic/BIZUDGothic-Regular.ttf) ·
  [FontTools TTX](https://github.com/fonttools/fonttools/blob/main/Doc/source/ttx.rst).
- Next: expose each localized name record and the remaining technical properties. Validate stored
  checksums and link table entries to their source ranges, including tables the engine does not decode.
- Done when: all name records retain platform/language IDs, permissions are explained without
  legal inference, table inventory has offset/size/checksum status, full values can be read and
  copied, and damaged metadata produces findings while leaving the specimen usable.
- Related: app.scope.viewers.006

### app.scope.font.006 — Font metrics cannot be visualized on the specimen

- Tags: #feature #ui #rendering #font
- Evidence: specimen text is rendered without baseline, ascent/descent, line gap, em square, advance,
  bearings, bounding boxes, kerning deltas, or pixel-grid overlays. The selected glyph drawing
  shows its baseline, pen positions, side bearings, ink box and the face's `hhea` ascender and
  descender.
- Next: add optional typography guides to the specimen using exact face metrics, then the
  typographic and Windows metrics and the line gap.
- Done when: font versus typographic/Windows metrics are distinguished, baseline and advances
  align with rendered output, pixel grid and hinted/unhinted outlines can be compared where
  available, and overlays scale correctly at every sample size.

### app.scope.font.007 — OpenType shaping features, script, and language cannot be inspected

- Tags: #feature #ui #i18n #font
- Evidence: editable sample text draws the loaded face through the ordinary Pixel font path.
  The viewer exposes neither run metadata nor feature selection. [HarfBuzz's `hb-shape`](https://github.com/harfbuzz/harfbuzz/blob/main/docs/usermanual-utilities.xml)
  exposes script, language, direction, clustering and font features.
- Next: define a viewer shaping trace and control surface that can expose supported features as the
  shaping engine gains them, beginning with current kerning/ligature behavior.
- Done when: chosen script, language, direction, features, glyph IDs, clusters, advances, and
  positioning are visible; toggles update the specimen; unsupported tables/features say so; and
  original text-to-glyph mapping remains inspectable.
- Related: std.truetype.003, std.truetype.008, std.truetype.009, std.truetype.012

### app.scope.font.008 — Variable-font axes and named instances cannot be explored

- Tags: #feature #design #ui #rendering #font
- Evidence: the engine opens default TrueType and CFF2 variable-font instances; axis and metric
  variations remain unavailable. The viewer exposes no axis ranges, named instances or STAT/avar
  information.
- Next: specify the axis/instance viewer model and connect it when std.truetype.015 exposes variation-aware
  faces and glyph metrics.
- Done when: axes show tag/name/min/default/max/current values, named instances select exact
  coordinates, specimen/map/metrics update together, out-of-range input is rejected, and two
  instances can be compared.
- Related: std.truetype.015

### app.scope.font.009 — Color glyph inspection and vertical specimen controls

- Tags: #feature #ui #rendering #font
- Evidence: the specimen and character map paint COLR version-0 layers with the first CPAL
  palette. The glyph detail names the outline table and lists the COLR version-0 layers with their
  colors, and names the SVG and bitmap tables it does not decode. It lacks palette and strike
  selection, and a fallback outline comparison. The glyph detail reports the vertical advance of a
  face with vertical metrics; the specimen has no vertical mode.
- Next: add palette selection to the glyph detail. Add a vertical specimen
  mode and expose the remaining glyph sources as the engine gains them.
- Done when: available source layers/strikes/palettes are listed, vertical specimen and metrics
  are correct, fallback is labelled, and the glyph inspector links to underlying tables.
- Related: std.truetype.017, std.truetype.018, std.truetype.019, std.truetype.024

### app.scope.font.010 — Make specimen presets and size controls configurable

- Tags: #feature #ui #i18n #font
- Evidence: the sample text is editable, but specimen sizes are compiled constants and there are no
  multilingual presets, paragraph/waterfall/glyph modes, point-versus-pixel/DPI choice, line-height,
  letter-spacing, background/foreground, or compare string.
- Next: make specimen layout a reusable profile with direct size entry and curated script/test
  presets that do not assume the font covers them.
- Done when: sizes and units are editable, waterfall/paragraph/single-glyph modes exist,
  direction and basic spacing controls are explicit, missing characters are marked, profiles reset,
  and app.scope.viewers.003 can persist safe preferences.

### app.scope.font.011 — Font structural problems are not collected as actionable findings

- Tags: #feature #robustness #ui #font
- Evidence: the viewer can skip broken collection members and reports their count. A recovery in
  one face still has no per-table finding for bad checksums, out-of-bounds records, inconsistent
  metrics, broken cmap mappings, or invalid glyph contours/components.
- Next: add a severity-based validation report from loader recovery points and cross-table checks,
  with byte-range links into Binary/Hex.
- Done when: partial fonts show every safe face/glyph plus findings, checks state their scope,
  each finding identifies table/record/byte range, and clean files list the validation profile used.
- Related: app.scope.hexa.002, app.scope.binary.006

### app.scope.font.012 — Glyphs and specimens cannot be copied or exported with provenance

- Tags: #feature #ui #font
- Evidence: the lens copies the selected Unicode character as text, and the readings of a glyph or
  of the coverage. Those copies do not name the face or the rendering settings, and raster and
  outline products cannot be copied.
  [File Viewer Plus 7](https://fileviewerplus.com/open/ttf) exports a TTF specimen as an image.
  Scope's sampler can attach face and glyph identity to the equivalent output.
- Next: add textual identity copy and rendered specimen/glyph image export first, followed by vector
  outline export only where the source can be represented faithfully.
- Done when: copied text, glyph ID/name, Unicode mappings, raster output, optional outline, and
  coverage report state face index, variation coordinates, size, features, palette, and conversion;
  restricted embedding is surfaced before exporting font-derived data.

### app.scope.font.014 — Compare revisions or faces with matched glyphs and metrics

- Tags: #feature #ui #font
- Evidence: `Viewers.Typeface` replaces the specimen and map when choosing a collection member.
  Scope has no font comparator; [FontForge](https://github.com/fontforge/fontforge/blob/master/doc/sphinx/ui/menus/elementmenu.rst#compare-fonts)
  compares added and removed glyphs, outlines, bitmap glyphs, names, substitutions and positioning.
- Next: compare two chosen faces through code-point and glyph-name matching. Start with a
  coverage delta and paired outlines at the same em scale.
- Done when: changed mappings, outlines and advances are independently navigable. Aliases,
  unmatched glyphs and incompatible outline representations remain explicit, and the same specimen
  text can be compared on both faces without changing either file.
- Related: app.scope.font.007
