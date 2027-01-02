# Swag Scope PPTX Viewer Backlog

Reading and inspecting static PowerPoint presentations. This viewer target is based on the reading and slide-show capabilities documented by [PowerPoint for the web](https://support.microsoft.com/en-us/powerpoint/how-certain-features-behave-in-web-based-powerpoint) and the presentation content supported by [LibreOffice Impress](https://help.libreoffice.org/latest/en-US/text/simpress/main0503.html); it does not imply editing parity.

Reference product: [PowerPoint Reading View](https://support.microsoft.com/en-us/powerpoint/how-certain-features-behave-in-web-based-powerpoint). It is feature evidence for this viewer, not a code or runtime dependency.

### app.scope.pptx.002 — Finish approximated slide geometry and line ends

- Tags: #feature #conformance #rendering #office
- Evidence: every DrawingML preset with an outline draws from its formula and authored adjustments, custom
  outlines draw curves, arcs, guides, holes and several paths, and SmartArt draws the `dsp:drawing` saved with
  it (`drawing/presets.pptx`, `drawing/shapes.pptx`, compared with Impress 24.2). Fourteen presets keep a named
  approximation, among them the ellipse ribbons, the gears, `funnel`, `mathNotEqual`, `leftCircularArrow` and
  the action buttons, which lose their symbol. Arrowheads draw at their authored type and size
  (`paint/arrows-patterns.pptx`); a gradient or pattern stroke takes one color and is marked. Curved connectors follow the preset path where Impress reroutes them. SmartArt saved without a drawing
  lists its texts instead of laying them out. A picture cropped to an outline with a hole fills the hole, since
  the Pixel SVG rasterizer has no `clip-rule`. Path and shape gradients draw as a radial approximation, and
  shadows, glows and 3D effects are not drawn.
- Next: complete the approximated presets, and preserve the shape and text when unequal group scales would skew an already rotated child.
  Compare curved connectors with PowerPoint, and compare slide 8 of Revature's Java course with Impress: it
  holds two code panels, translucent highlights and grouped arrow callouts.
  [Published Java course](https://github.com/briandiazrevature/Rev-ppt/blob/6d122e009672da210f144d5826049c156a173620/Day_5.pptx).
- Recheck slide 7 of cluster-analysis, whose banner has wrapping disabled by the saved `wrap="none"` setting.
  Chap2-data slide 53's "Distance Matrix" title wraps and is covered by the table in Impress.
- Done when: common grouped drawings and connectors preserve authored placement and appearance,
  and unsupported geometry stays readable and is identified.
- Related: app.scope.pptx.008, std.gui.html.013

### app.scope.pptx.004 — Finish inherited PPTX typography and text effects

- Tags: #feature #conformance #rendering #font #office
- Evidence: master text styles now supply title and body color, weight, first-level alignment and
  per-level color, and DrawingML tint and shade interpolate in linear RGB. The Apache POI subtitle
  is `#898989` in Scope against `#8B8B8B` in Impress, which applies a plain 2.2 power curve rather
  than the sRGB one. The generated `master-inheritance.pptx` matches Impress 24.2 within three
  channel levels for title, subtitle, bullet and theme fills, and the layout's italic subtitle
  (`i="1"` in a list style) now reaches the slide. Bullets and numbering inherited over nine
  levels, run effects, theme and authored fonts and turned text draw (`text/typography.pptx`). Text
  columns, stacked text, picture bullets, text shadows, outlines and gradients, and double or wavy
  underlines are approximated and marked. Without a notice, the text view omits inherited numbers and
  the Wingdings arrowhead bullet takes a common mark. A
  horizontally flipped shape keeps its text unmirrored and a vertically flipped one turns it
  upside down, as Impress 24.2 does. The lecture title and subtitle take their alignment and ink from the correct slide
  layout level. Top, middle and bottom anchors, written on the shape or inherited from the layout and master,
  place text where Impress does (`text-anchor.pptx`); HtmlView now packs a column flex container
  by `justify-content`, which it ignored before. On slide 1, the right edge of `CS217` matched
  Impress within one pixel at a 1194 px canvas width, but Scope placed that line 109 px higher
  before that fix.
  [Published lecture](https://github.com/IbrarBabar/Object-Oriented-Programming/blob/79c0155a49921fc8281863dec1315f091440f4a4/Lecture%2001.pptx).
- Next: measure the lecture's slide 1 `CS217` line against Impress again. Then draw the
  approximated effects and show inherited numbers in the text view.
  Keep the existing autofit case as a control.
- Done when: inherited text hierarchy, fonts and supported numbering/effects appear correctly
  in slide and reading views and unsupported effects are named.
- Related: app.scope.pptx.002

### app.scope.pptx.006 — Add a full-screen reading mode

- Tags: #feature #ui #office
- Evidence: the shared shell has full screen. The presentation panel has title/gallery navigation,
  page jumps and a notes mode, but no slide-show mode: `PdfPresentation` in `viewerwindow.swg` shows
  pages full screen one at a time for the PDF viewer only. Hidden slides are already left out of
  the visible slides.
- Next: extend that presentation mode to slides as a full-screen read-only mode with keyboard navigation, Escape to return, and the current notes/navigation behavior preserved.
- Done when: a reader can start at the selected slide, advance and go back through the deck in full screen, and exit without losing the selected slide.

### app.scope.pptx.008 — Draw the remaining metafile records of slides

- Tags: #feature #conformance #rendering #image #office
- Evidence: `Metafile.convert` of Pixel draws the WMF, EMF and EMF+ pictures and object previews of
  slides. A picture that needs one of the records of
  [std.pixel.image.098](std.pixel.image.md) shows the notice of a simplified slide. `image38.emf` of
  `pptx/chap2-data.pptx` stays omitted, because its records fall outside its frame.
- Next: follow std.pixel.image.098.
- Done when: that entry is closed.
- Related: app.scope.pptx.002, app.scope.pptx.006, std.pixel.image.098

### app.scope.pptx.009 — Handle legacy PPTX table merges and additional style families

- Tags: #feature #conformance #rendering #office
- Evidence: merges, cell lines, insets, anchors, row heights and style regions follow Impress 24.2
  on `table-layout.pptx`. `gridSpan`, `rowSpan`, `hMerge` and `vMerge` are read from `a:tc`;
  `lnL`, `lnR`, `lnT` and `lnB` (width, color, dash, no line) win over a style, the thicker of two
  touching lines wins, and a table without a style is a thin black grid. Each cell takes its insets
  (0.1 in and 0.05 in by default) and `anchor`, a row is at least its authored height and grows for
  taller text, and the style regions `firstRow`, `lastRow`, `firstCol`, `lastCol`, `band1H`,
  `band2H`, `band1V` and `band2V` apply in Impress's order: a column region over a row region and a
  vertical band over a horizontal one. A line sits entirely inside the cell that draws it where Impress
  centres it on the edge, and a cell's line meets the next one at a single edge owner (the cell to the
  right or below), so thick lines shift the text by half their width. Spans written as
  `tcPr` attributes or elements (older fixtures such as `table.pptx`) and a legacy `hMerge` element
  keep the readable fallback. A table that names one of the built-in Medium Style 2 GUIDs (Accent 1 to
  6 and the plain `{073A0DAA-...}`) without defining it, as python-pptx writes for its default, takes
  the accent header, first and last rows and columns, 40% and 20% bands and white edges (within one
  or two channel levels of Impress). Impress resolves such a GUID only when the package carries a
  `tableStyles.xml` part, so a package without one stays a plain grid. Impress also draws the other
  families on the fixture's Office palette with these colors (header, first band, second band):
  Medium 1 accent header with `E9ECF3` bands and accent edges, Medium 3 a black or accent header with
  `E7E7E7` bands and no inside verticals, Medium 4 `E7E7E7` header and `CCCCCC` bands with a grid,
  Light 1 a bold header between accent rules with `DBE5F1` bands, Light 2 a filled header with
  an outline, Light 3 a black grid with `CCCCCC` bands (an accent header fill and outline in its accent form), Themed 1 an accent header with `B8CCE4`
  bands, Dark 1 and 2 black headers with gray bands; a `firstCol`, `lastRow` or `bandCol` flag changes
  these differently per family (`table-layout.pptx` slides 4 and 5). They still draw as a plain grid in
  Scope.
  [Published lecture](https://github.com/IbrarBabar/Object-Oriented-Programming/blob/79c0155a49921fc8281863dec1315f091440f4a4/Lecture%2001.pptx).
- Next: add the Light, Medium 1, 3 and 4, Dark and Themed families from `table-layout.pptx` slides 4
  and 5 (colors and edges per flag combination, accent variants), center lines on the cell edge,
  read `a:tcPr` fills that use `lumMod` and `lumOff`, and add a case for a table whose rows carry a
  taller authored height than their frame.
- Done when: supported merges and table effects retain authored structure and unsupported
  variants keep readable text and are named.
- Related: app.scope.pptx.008

### app.scope.pptx.010 — Extend combination charts and workbook-backed data

- Tags: #feature #conformance #rendering #office
- Evidence: cached clustered columns and a line with a secondary value axis share category slots and use
  their own authored ranges, units and number formats (`chart-secondary-axis.pptx`). The test holds out-of-range
  values in the reading view while clipping the drawn marks. Other mixed families, stacked columns with a line,
  combos on one value axis, radar, stock, bubble, surface, 3D and of-pie charts, multi-series doughnuts and
  non-positive pie values stay simplified. `chart-point-labels.pptx` exercises rich text, format,
  placement and deletion overrides against the two-axis chart's defaults. A focused test also
  covers cached linked label text. Freely positioned text and leader lines still lack display
  support. Impress ignores the authored title run size and shrinks data labels.
- Next: add rotated axis titles, trendlines and error bars, and series that exist only in the
  embedded workbook. Qualify additional combination families with authored slide fixtures.
- Done when: the additional chart forms render within the input limits, and unsupported variants
  keep readable values and are reported as simplified.
- Related: app.scope.pptx.008

### app.scope.pptx.011 — Preserve authored slide identities, sections and hidden slides

- Tags: #feature #conformance #ui #office
- Evidence: `Presentation` separates hidden slides, and the panel navigates only the visible array.
  The order parser deliberately skips extension section lists. [Apache POI's slide model](https://github.com/apache/poi/blob/trunk/poi-ooxml/src/main/java/org/apache/poi/xslf/usermodel/XSLFSlide.java)
  exposes a slide's hidden state independently of its identity.
- Next: preserve source slide IDs and section names, then add a deliberate “show hidden slides”
  reading choice and resolve supported internal links against the source order.
- Done when: default playback follows authored visible order, the reader can inspect hidden
  slides and sections on request, and links, page addresses and the reading position stay stable.
- Related: app.scope.pptx.006

### app.scope.pptx.012 — Search picture descriptions and drawn ODP chart labels

- Tags: #feature #ui #office
- Evidence: shared search reads the text a slide shows, or its speaker notes in the notes mode. The
  alternative descriptions stored with pictures are not shown, so they are not found. An ODP chart
  is one picture on the fitted slide; its series and values are found only in the text mode.
- Next: keep the description of a picture with its place on the slide, as the target of a match, and
  write ODP chart labels as positioned text, as PPTX charts do.
- Done when: PPTX and ODP find those words, and a match opens its slide and marks or outlines them.

### app.scope.pptx.013 — Render remaining background fills and master decorations

- Tags: #feature #conformance #rendering #office
- Evidence: the lecture's title layout renders its own blue and gray freeforms and suppresses
  the master ornament group as authored. The blue silhouette overlaps Impress by 99.2% by
  intersection over union. Theme and direct backgrounds draw gradients, patterns, crops, tiles and
  pictures up to 64 MiB. An unreadable fill leaves a plain background, picture effects are left out and
  a rectangular path gradient is drawn as an ellipse, each with the slide marked simplified.
  [Published lecture](https://github.com/IbrarBabar/Object-Oriented-Programming/blob/79c0155a49921fc8281863dec1315f091440f4a4/Lecture%2001.pptx).
- Next: draw picture effects and rectangular path gradients. Keep the lecture as a control for solid freeforms and master visibility.
- Done when: supported inherited and direct fills preserve their authored geometry and an unavailable
  decoration stays local to the slide.
- Related: app.scope.pptx.002, app.scope.pptx.004, app.scope.pptx.008

### app.scope.pptx.014 — Match Impress tile phase and outlines of picture-filled shapes

- Tags: #bug #conformance #rendering #image #office
- Evidence: `pptx/pictures-layout.pptx` matches Impress for crops, negative crops, rotation, flips,
  `alphaModFix`, ellipse, rounded and diamond masks, lines and SVG pictures, which are baked to a
  bitmap with the Pixel SVG rasterizer. Shape picture fills paint the whole picture over the frame,
  as Impress does. Tiled fills (`a:tile`) draw but differ: Impress starts the pattern at another
  phase (a 100 percent strip starts on a blue cell where Swag Scope starts on red), the mirrored
  150 percent tile with an offset lands elsewhere, and the 2 px shape outline is covered by the
  fill bitmap. Slide 53 of the chap2-data deck now also paints its underlying picture-filled
  rectangles, which peek out at the narrower table edges.
- Next: derive the tile origin from the frame and `algn` against more probes, draw the outline
  above the fill bitmap, and check whether Impress hides pictures fully covered by a table.
- Done when: the tile slides of `pictures-layout.pptx` agree with Impress and the chap2-data table
  slides show no stray picture edges.
- Related: app.scope.pptx.002, app.scope.pptx.013

### app.scope.pptx.015 — Finish paragraph spacing and line spacing of slide text

- Tags: #bug #feature #conformance #rendering #office
- Evidence: `a:spcBef`, `a:spcAft` and `a:lnSpc` (percent or points) now come from the paragraph, the shape's
  `lstStyle`, the layout and the master `txStyles`, at every list level, and reach the canvas as padding and line
  height, as Impress applies them (`paragraph-spacing.pptx`): no space above the first paragraph or below the last,
  percentages of the font size, empty paragraphs sized by their paragraph mark or level. Lines are 1.2 times the
  font size, the pitch Impress gives Carlito. The cluster-analysis callout, "What is not Cluster Analysis?" and
  chap2-data "Noise" slides now keep Impress's vertical rhythm within one percent of the slide height, and a text
  box's own `lstStyle` bullets and indents apply. `normAutofit` `fontScale` and `lnSpcReduction` were already
  applied; the "x0.5 scale" wrap of `slide-transforms.pptx` is the wider substitute face (Inter against Carlito),
  not autofit, since that box carries no `normAutofit`.
  The paragraphs of each table cell are now spaced as a body of their own, from their direct
  `a:spcBef`, `a:spcAft` and `a:lnSpc`; this was not compared with Impress.
- Next: compare the table cells of `paragraph-spacing.pptx` slide 5 with Impress, check whether
  `spcBef` and `spcAft` in points follow `fontScale`, and measure `defaultTextStyle` spacing for plain
  text boxes. Wrapped chap2-data text still differs by face width.
- Done when: the table cells agree with Impress on `paragraph-spacing.pptx`.
- Related: app.scope.pptx.002, app.scope.pptx.004

### app.scope.pptx.017 — Explain the deck search that answered wrong once

- Tags: #bug #test #concurrency
- Next: make `viewers/pptx/search.swg` print the match count, the first slide and whether the search is complete when
  its replaced-query case fails, then run `python tools/tool.py batches -bc safe --module apps/swagscope` until it
  does.
- Done when: the cause is fixed with a test that fails without the fix.
- Evidence: at `6ecab117d1`, on Linux, in that batch run, the case "Closing the window, or replacing its query, while
  the worker reads the deck" failed the requirement of line 148 (11 matches for `number 7`, the first on slide 7). It
  then passed eight times alone and twice in the whole batch run, with 11 matches. The log does not say which half
  of the requirement failed.
