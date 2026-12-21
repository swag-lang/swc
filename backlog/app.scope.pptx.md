# Swag Scope PPTX Viewer Backlog

Reading and inspecting static PowerPoint presentations. This viewer target is based on the reading and slide-show capabilities documented by [PowerPoint for the web](https://support.microsoft.com/en-us/powerpoint/how-certain-features-behave-in-web-based-powerpoint) and the presentation content supported by [LibreOffice Impress](https://help.libreoffice.org/latest/en-US/text/simpress/main0503.html); it does not imply editing parity.

Reference product: [PowerPoint Reading View](https://support.microsoft.com/en-us/powerpoint/how-certain-features-behave-in-web-based-powerpoint). It is feature evidence for this viewer, not a code or runtime dependency.

### app.scope.pptx.002 — Complete PPTX group transforms and remaining slide geometry

- Evidence: groups apply flips, translation, independent axis scales and rotation about the group
  centre; unflipped and flipped nested groups compose, and a non-uniform scale is refused only when
  it would skew a rotated child. A group with a known transform keeps the authored positions of
  supported members when another member's artwork is simplified. Text and strokes keep their
  authored size inside a scaled group, as LibreOffice 24.2 draws them (`slide-transforms.pptx`).
  Straight connectors (`line`,
  `straightConnector1`, flips, rotation, group rotation and arrowheads) and elbow connectors
  (`bentConnector2` to `bentConnector5` with `adj1` to `adj3`, flips and rotation) draw from their
  preset polyline. Impress 24.2 routes `bentConnector3` identically but reroutes the other
  presets with its own algorithm when they are not glued, so Scope follows the preset path.
  Filled shapes paint their flips and rotation, including within groups. Their text stays
  selectable and follows the authored turn. As in Impress, a horizontal flip keeps letters
  unmirrored and a vertical flip turns them upside down.
  Preset dashes on straight and elbow connectors draw as a repeating pattern along the polyline
  (`connector-dashes.pptx`); dashed outlines on other shapes still use the approximate CSS border.
  Curved connectors (`curvedConnector*`), curves, named guides, stroked and
  multiple contours, unsupported graphic frames and SmartArt remain simplified. Filled, unstroked
  custom polygons with one closed numeric contour use their authored path. Slide 8 of Revature's
  Java course now keeps its fitted canvas and the “Default Constructor” text. Impress shows two
  code panels, translucent highlights and grouped arrow callouts on that reference slide.
  [Published Java course](https://github.com/briandiazrevature/Rev-ppt/blob/6d122e009672da210f144d5826049c156a173620/Day_5.pptx).
- Recheck cluster-analysis slide 10 with vertical flips applied to the polygon of its unlabeled
  triangle markers and slide 7's banner with wrapping disabled by the saved `wrap="none"` setting.
  Chap2-data slide 53's "Distance Matrix" title wraps and is covered by the table in Impress.
  `geometry.pptx` needs a master list, layout list and content types to load in Impress (a trimmed
  copy matched Scope).
- Next: compare the fitted Revature slide's grouped artwork against Impress. Cover curved
  connectors and other presets, and preserve the shape and text when unequal group scales
  would skew an already rotated child.
- Done when: common grouped drawings and connectors preserve authored placement and appearance,
  and unsupported geometry stays readable and is identified.
- Related: app.scope.pptx.008, std.gui.html.013

### app.scope.pptx.004 — Finish inherited PPTX typography and text effects

- Evidence: master text styles now supply title and body color, weight, first-level alignment and
  per-level color, and DrawingML tint and shade interpolate in linear RGB. The Apache POI subtitle
  is `#898989` in Scope against `#8B8B8B` in Impress, which applies a plain 2.2 power curve rather
  than the sRGB one. The generated `master-inheritance.pptx` matches Impress 24.2 within three
  channel levels for title, subtitle, bullet and theme fills, and the layout's italic subtitle
  (`i="1"` in a list style) now reaches the slide. Text direction and arbitrary theme-font faces
  remain incomplete. A
  horizontally flipped shape keeps its text unmirrored and a vertically flipped one turns it
  upside down, as Impress 24.2 does. The lecture title and subtitle take their alignment and ink from the correct slide
  layout level. Top, middle and bottom anchors, written on the shape or inherited from the layout and master,
  place text where Impress does (`text-anchor.pptx`); HtmlView now packs a column flex container
  by `justify-content`, which it ignored before. On slide 1, the right edge of `CS217` matched
  Impress within one pixel at a 1194 px canvas width, but Scope placed that line 109 px higher
  before that fix.
  [Published lecture](https://github.com/IbrarBabar/Object-Oriented-Programming/blob/79c0155a49921fc8281863dec1315f091440f4a4/Lecture%2001.pptx).
- Next: measure the lecture's slide 1 `CS217` line against Impress again. Then test additional
  numbering, text direction, italic and underline defaults, and gradient or pattern text fills.
  Keep the existing autofit case as a control.
- Done when: inherited text hierarchy, fonts and supported numbering/effects appear correctly
  in slide and reading views and unsupported effects are named.
- Related: app.scope.pptx.002

### app.scope.pptx.005 — Decode requested slides in large presentations

- Evidence: the viewer can display the first visible slide while the worker decodes later slides.
  It still walks the entire presentation and retains all decoded slide content before the full
  deck can be navigated or printed, and the declared slide list is capped at 200 items.
- Next: index slide paths and visibility separately, then load the selected slide and its visible
  previews on demand. Share layout, master and theme data across loads of the same file revision.
  Defer notes and full-deck printing work to their respective consumers.
- Done when: opening the first slide does not decode content from unrelated slides, a distant
  slide is directly reachable, and slide memory is bounded by the active view and preview cache.
  Cancellation, hidden slides, saved positions and printing honor the same declared slide order.
- Related: app.scope.odp.002, app.scope.viewers.004, app.scope.viewers.009

### app.scope.pptx.006 — Add a full-screen reading mode

- Evidence: the shared shell has full screen. The presentation panel has title/gallery navigation,
  page jumps and a notes mode, but no dedicated slide-show mode with author-defined slide order
  and hidden-slide behavior.
- Next: add a full-screen read-only mode with keyboard navigation, Escape to return, and the current notes/navigation behavior preserved.
- Done when: a reader can start at the selected slide, advance and go back through the deck in full screen, and exit without losing the selected slide.
- Related: app.scope.pptx.005

### app.scope.pptx.008 — Report remaining PPTX omissions and assess static WMF preview

- Evidence: “Graph Data” in `viewer.chap2-data.pptx` reports two omitted WMF previews. The
  “Euclidean Distance” slide reports an omitted OLE coordinate plot while retaining its tables.
  These fixtures can distinguish a named local omission from generic slide simplification.
- Next: inventory other omitted visible constructs and expose concise per-slide details. Add a
  bounded inert WMF path if feasible, keeping actions, playback and macros inert.
- Done when: each simplified slide identifies its omitted visible content and the viewer states
  its static-reading limits.
- Related: app.scope.pptx.002, app.scope.pptx.006

### app.scope.pptx.009 — Handle legacy PPTX table merges and additional style families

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

- Evidence: `Presentation` separates hidden slides, and the panel navigates only the visible array.
  The order parser deliberately skips extension section lists. [Apache POI's slide model](https://github.com/apache/poi/blob/trunk/poi-ooxml/src/main/java/org/apache/poi/xslf/usermodel/XSLFSlide.java)
  exposes a slide's hidden state independently of its identity.
- Next: preserve source slide IDs and section names, then add a deliberate “show hidden slides”
  reading choice and resolve supported internal links against the source order.
- Done when: default playback follows authored visible order, the reader can inspect hidden
  slides and sections on request, and links, page addresses and the reading position stay stable.
- Related: app.scope.pptx.005, app.scope.pptx.006

### app.scope.pptx.012 — Search slide text and speaker notes across a deck

- Evidence: slides and notes share a panel and authored speaker text is available through the
  lens. The outline only filters slide titles and the shared presentation adapter does not
  register content search for either deck format.
- Next: add a bounded index of visible slide text, stored alternative descriptions and notes,
  with targets that identify slide ID and text region.
- Done when: PPTX and ODP can search slide text and notes independently, selecting a result opens
  the intended slide/region, and searching in a large deck preserves cancellation and lazy loads.
- Related: app.scope.pptx.005, app.scope.odp.002

### app.scope.pptx.013 — Render remaining inherited background fills and master decorations

- Evidence: the lecture's title layout renders its own blue and gray freeforms and suppresses
  the master ornament group as authored. The blue silhouette overlaps Impress by 99.2% by
  intersection over union. Cropped and tiled bitmap fills, additional bitmap effects, and
  gradient backgrounds remain outside the supported theme-fill path.
  [Published lecture](https://github.com/IbrarBabar/Object-Oriented-Programming/blob/79c0155a49921fc8281863dec1315f091440f4a4/Lecture%2001.pptx).
- Next: compare a deck with a cropped or tiled inherited theme background and add its authored
  fill geometry. Keep the lecture as a control for solid freeforms and master visibility.
- Done when: supported inherited fills preserve their authored geometry and an unavailable
  decoration stays local to the slide.
- Related: app.scope.pptx.002, app.scope.pptx.004, app.scope.pptx.008

### app.scope.pptx.014 — Match Impress tile phase and outlines of picture-filled shapes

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

- Evidence: `a:spcBef`, `a:spcAft` and `a:lnSpc` (percent or points) now come from the paragraph, the shape's
  `lstStyle`, the layout and the master `txStyles`, at every list level, and reach the canvas as padding and line
  height, as Impress applies them (`paragraph-spacing.pptx`): no space above the first paragraph or below the last,
  percentages of the font size, empty paragraphs sized by their paragraph mark or level. Lines are 1.2 times the
  font size, the pitch Impress gives Carlito. The cluster-analysis callout, "What is not Cluster Analysis?" and
  chap2-data "Noise" slides now keep Impress's vertical rhythm within one percent of the slide height, and a text
  box's own `lstStyle` bullets and indents apply. `normAutofit` `fontScale` and `lnSpcReduction` were already
  applied; the "x0.5 scale" wrap of `slide-transforms.pptx` is the wider substitute face (Inter against Carlito),
  not autofit, since that box carries no `normAutofit`.
- Next: put extra line space above the first line as Impress does (CSS splits it), scale `spcBef` and `spcAft`
  with `fontScale`, apply spacing inside table cells (`paragraph-spacing.pptx` slide 5), and measure
  `defaultTextStyle` spacing for plain text boxes. Wrapped chap2-data text still differs by face width.
- Done when: the table cells and first-line offsets agree with Impress on `paragraph-spacing.pptx`.
- Related: app.scope.pptx.002, app.scope.pptx.004
