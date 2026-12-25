# HTML Backlog

This backlog covers the HTML engine in `std/modules/gui/src/controls/html` — the
parser, the CSS cascade, the layout engine, the painter, and the `HtmlView` widget on top of
them. It is measured against the embedded engines it competes with — litehtml, Sciter and
Ultralight — with a browser as the reference for what a page means. This engine is an offline,
script-free document viewer that opens no connection: it reads local documents, and lays out a
remote page from the text and resources its host fetches.

The engine lives beside its widget inside `gui`; the view owns document selection and copying.
[README.md](README.md) has the entry format.


## Entries

### std.gui.html.001 — Add horizontal scrolling to bounded overflow regions

- Tags: #feature #ui #rendering #html
- Evidence: Scope can pan to the right edge of the original PostgreSQL 17.12 `CREATE TABLE`
  and `CREATE INDEX` pages, as Chromium does on the same HTML and stylesheet. The outer
  viewport tracks unwrapped inline runs and visible overflowing boxes independently of CSS
  layout width. Regression tests cover keys, hit testing, selection, search, fragment links
  and viewport resize. Bounded CSS regions track their vertical offset only.
  [PostgreSQL 17.12 documentation package](https://deb.debian.org/debian/pool/main/p/postgresql-17/postgresql-doc-17_17.12-0+deb13u1_all.deb).
- Next: add horizontal content extents and per-region offsets for bounded overflow, including
  a horizontal thumb and input that targets the region under the pointer or focus.
- Done when: an `overflow-x: auto` region can expose the right edge of wide text and tables,
  `overflow-x: hidden` stays clipped, selection and links follow the region's scroll position,
  and its scroll gestures preserve the outer document offset.

### std.gui.html.002 — Keep table row spans within their row group

- Tags: #bug #conformance #rendering #html
- Evidence: `layoutTable` places bounded positive `colspan` and `rowspan`, distributes intrinsic
  width and height, and has functional tests for both. It flattens `thead`, `tbody` and `tfoot`
  for placement and clamps a zero row span to one, losing the group boundary and the zero-span
  rule. [HTML table processing model](https://html.spec.whatwg.org/multipage/tables.html#table-processing-model).
- Next: retain row-group boundaries in placement and resolve `rowspan="0"` to the remaining
  rows in that group while keeping numeric spans bounded.
- Done when: fixtures cover adjacent row groups, zero and positive spans at their boundaries,
  overflow handling, and the existing widths and heights of ordinary spans.
- Related: std.gui.html.003

### std.gui.html.003 — Complete table sizing, spacing and borders

- Tags: #feature #conformance #rendering #html
- Evidence: Scope honors absolute and percentage widths on `col` and `colgroup` in
  auto-layout tables, including `span` and a group width for columns without their own
  width. The original IPython table declares 30.8%, 23.1%, 23.1% and 23.1%. Scope and
  Chromium render those column proportions, and the GUI tests preserve intrinsic
  widths and merged-cell sizing.
  [IPython 9.11.0 documentation package](https://deb.debian.org/debian/pool/main/i/ipython/python-ipython-doc_9.11.0-4_all.deb).
  [CSS table width algorithms](https://www.w3.org/TR/CSS22/tables.html#width-layout).
- Evidence: definite pixel widths on cells contribute to intrinsic sizing. Percentage
  widths and HTML `width` hints on cells still do not size the column. Table layout is
  still automatic, caption placement is always above the rows, and cell borders meet
  without `border-spacing` or collapsed-border conflict resolution.
- Next: apply percentage and presentational cell widths, support `table-layout: fixed`,
  and add separated and collapsed border geometry plus `caption-side`.
- Done when: fixed layout sizes columns from the first row and declarations, horizontal
  and vertical spacing separate borders as authored, collapsed borders resolve a shared
  edge once, and caption placement agrees with browser fixtures above and below the grid.
- Related: std.gui.html.002, std.gui.html.014

### std.gui.html.004 — Complete grid line placement and track sizing

- Tags: #feature #conformance #rendering #html
- Evidence: named rectangular areas place the original Rust 1.90.0 `Vec` breadcrumb, title,
  and version/source line in three rows, as Chromium does on the same document. The named-area
  path sizes declared rows and supports gaps and empty-cell placement. Numeric `grid-column` and
  `grid-row` are parsed and still have no effect on placement. [Rust 1.90.0 offline documentation](https://static.rust-lang.org/dist/rust-docs-1.90.0-x86_64-unknown-linux-gnu.tar.xz).
- Next: resolve explicit line positions, including negative and named lines, and `span` values.
  Size implicit tracks and declared rows outside named-area templates, include intrinsic
  contributions from spanning items, and resolve `auto-fill` and `auto-fit` from available width.
- Done when: browser-checked `html.flex-grid.html` fixtures cover explicit and implicit positions,
  line-based spans, named and negative lines, and width-dependent repetition alongside named areas.

### std.gui.html.005 — Complete flex ordering, alignment and column wrapping

- Tags: #bug #feature #conformance #rendering #html
- Intent: four parsed properties never reach flex layout. `order` is stored and never sorted on.
  `align-content` never distributes the cross axis of a wrapped container. `align-items:
  baseline` falls through to start alignment because `layoutFlexLine` only handles center, end
  and stretch. And a column container ignores `justify-content` entirely — `layoutFlexColumn`
  stacks from the top whatever the document asks — and cannot wrap.
- Evidence: Scope and Chromium place the sidebar to the left of the article in the original Python
  3.13 `pathlib` and What's New pages. Both use the flex container's width to resolve the authored
  `margin-left: -100%`. The row flex regressions cover signed percentages, auto margins, flexible
  sizing, and line wrapping.
  [Python 3.13 documentation package](https://deb.debian.org/debian/pool/main/p/python3.13/python3.13-doc_3.13.5-2+deb13u5_all.deb).
- Next: apply order, align-content, baseline alignment, and column justify-content in flex layout
  and cover each in the flex fixture. Include margins on the row cross axis and column main axis,
  and implement column wrapping.
- Done when: items lay out in `order` order, a wrapped container distributes its lines per
  `align-content`, row items align on their first baselines, a column container distributes free
  main-axis space per `justify-content`, and cross-axis margins and wrapped columns match browser
  geometry.

### std.gui.html.006 — Keep fixed boxes attached through clipping and stacking contexts

- Tags: #bug #conformance #ui #rendering #html
- Evidence: the full-width ebook banner in the original French Debian Administrator's Handbook
  stays anchored while the page scrolls in Scope and Chromium. Scope uses the same viewport
  coordinates to paint, hit-test links, select text, reveal matches and scroll any internal
  scrollbar in fixed boxes reached through unclipped ancestors. Scope computes scroll extents from
  the scrolling contents.
  [Debian Handbook 11.20220922, `fr-FR/sect.apt-get.html`](https://deb.debian.org/debian/pool/main/d/debian-handbook/debian-handbook_11.20220922_all.deb)
- Evidence: the shared traversal still applies a clipping ancestor's offsets and cutout to
  its fixed descendants and uses parent-local paint order.
- Next: resolve viewport-fixed descendants across ancestor overflow clips and share their order
  with stacking-context painting and hit testing.
- Done when: the fixed descendant of an independently scrolling clip stays attached to its CSS
  containing block, and its visible region, pointer hit, selection and wheel target agree.
- Related: std.gui.html.013, std.gui.html.023

### std.gui.html.007 — Respect bidirectional order and alignment in HTML

- Tags: #bug #feature #conformance #rendering #i18n #html
- Evidence: the Arabic Debian Administrator’s Handbook declares `dir="rtl"` around its
  APT chapter. From left to right, Chromium displays `apt`, `apt-get`, `aptitude` in the
  title. Scope displays `aptitude`, `apt-get`, `apt`, matching a Chromium diagnostic that
  sets only the heading to `direction: ltr`. This comparison isolates ordering using the
  Latin runs. Scope also shows placeholders for Arabic glyphs on the same page.
  [Debian Administrator’s Handbook 11, `ar-MA/sect.apt-get.html`](https://deb.debian.org/debian/pool/main/d/debian-handbook/debian-handbook_11.20220922_all.deb)
- Evidence: `dir` and `direction` map logical margin and padding in horizontal flow. The
  text layout still draws Arabic and Hebrew in logical order and treats `text-align: start`
  as left. `dir="auto"` and `unicode-bidi` are unhandled, and the toolkit's text stack lacks
  complex script shaping.
- Next: carry paragraph direction into bidirectional run ordering and start/end alignment while
  identifying the residual shaping limit.
- Done when: the paragraph direction follows `dir`/`direction`, RTL runs within a line are
  reordered per the bidirectional algorithm's paragraph-and-run level, and `start`/`end`
  alignment follows direction. The original APT title serves as the mixed-run ordering check,
  with font fallback and shaping covered by their own tests.
- Related: platform.portability.058, std.truetype.012

### std.gui.html.009 — Extend inline SVG sizing and document integration

- Tags: #feature #conformance #rendering #image #html
- Evidence: bounded, complete inline SVG vectors use the existing SVG raster and tile path.
  Scope and Chromium render the menu, home and sign-in icons from the same original Octicons
  HTML, including authored dimensions and inherited `currentColor`. The vector parser
  applies SVG styles separately from the HTML cascade. Ordinary inline SVG files use the
  missing-image path for raster references. A marked first-spine Calibre cover can resolve
  a bounded local raster through an explicit publication resource policy.
  [Primer Octicons](https://github.com/primer/octicons).
- Next: support HTML-to-SVG descendant cascade and viewport sizing. Normalize names and
  attributes in SVG embedded in HTML and resolve raster references within the document's
  local resource root. Preserve meaningful titles or an explicit fallback for unsupported
  figures. Keep scripts and remote resources passive.
- Done when: a percentage-sized figure and a responsive SVG icon with unquoted attributes
  match Chromium, the Pro Git cover displays its authored viewport and local raster, and
  unsupported figures with meaningful labels retain legible fallbacks.
- Related: app.scope.epub.008.

### std.gui.html.010 — Complete CSS background layers and radial gradients

- Tags: #feature #conformance #rendering #html
- Evidence: one local picture, raster or vector, is placed, sized and repeated as authored and
  resolves from its own stylesheet's folder, above or below one linear gradient. Further pictures of
  a layered declaration, `space` and `round` repetition, `background-origin`, `background-clip`,
  the size and position of a gradient, and radial gradients are not painted.
- Next: retain the ordered layers in the computed style and paint each with its own placement.
- Done when: browser-checked cases cover layer order, origin and clip boxes, sized gradients and
  radial gradients that honor their color stops.
- Related: std.gui.html.028, std.gui.html.029

### std.gui.html.011 — Complete CSS shadow painting

- Tags: #feature #conformance #rendering #html
- Evidence: Scope paints a single outset `box-shadow` on laid-out boxes, including offset,
  spread, blur and a color or `currentColor`. The original GLM `to_string` reference gains its
  gray shadow below the function panel. Shadow ink stays outside the caster and the document's
  scroll extent and hit targets follow its boxes.
  [GLM 0.9.9.8 API package, `group__gtx__string__cast.html`](https://deb.debian.org/debian/pool/main/g/glm/libglm-doc_0.9.9.8+ds-9_all.deb)
- Evidence: blurred shadows use the toolkit's uniform-radius falloff. Text shadows, inline
  boxes, inset shadows, shadow lists, different rounded corners and box masks still need coverage.
- Next: paint ordered shadow lists and inset shapes, keep rounded corners and clip or mask
  composition consistent, and reuse the text painter for `text-shadow`.
- Done when: the browser comparison covers mixed inset and outset shadows, individual corner
  radii, masked content and blurred text while geometry and selection remain stable.
- Related: std.gui.html.029

### std.gui.html.012 — Finish patterned and mixed-width CSS border geometry

- Tags: #feature #conformance #rendering #html
- Evidence: `paint.swg` paints dashed, dotted and double sides, with two thin strokes for `double`
  from three pixels of width, and uniform rounded outlines in all three styles. Only a solid side
  is mitred on the corner diagonal: dashed, dotted and double sides stay rectangles that overlap
  at corners. Mixed-width rounded sides and the joins of patterned
  sides around rounded corners do not share the uniform-outline behavior. A `double` border thinner
  than three pixels stays solid.
- Next: join patterned and double sides consistently at corners and compare mixed-width, mixed-colour
  and rounded cases against a browser reference.
- Done when: patterned sides join consistently around corners, mixed-width rounded sides keep the
  uniform-outline behavior, and fixtures protect the dashed, dotted and double cases.

### std.gui.html.013 — Apply CSS transforms to boxes and hit targets

- Tags: #feature #validate #conformance #ui #rendering #html
- Evidence: the French Debian Administrator’s Handbook puts its download link above the
  fixed banner with `top: -37px`, rotates it by 45 degrees around the upper-left corner,
  and clips it to a 149-pixel square on wide viewports. Chromium shows the diagonal ribbon.
  Rotations in degrees, scales, and translations in pixels or percentages now affect box
  painting, text selection and pointer hits without changing flow. A rotated overflow clip uses
  its axis-aligned bounds. Fixed descendants of a transformed box still use the viewport for
  positioning.
  [Debian Administrator’s Handbook 11, `fr-FR/sect.why-debian.html`](https://deb.debian.org/debian/pool/main/d/debian-handbook/debian-handbook_11.20220922_all.deb)
- Next: validate the Handbook ribbon on both sides of its 1000-pixel breakpoint. Clip at the
  actual rotated edges and use the transformed box as the containing block of fixed descendants.
  Track transformed scrollbar drags, angle units and transform functions outside the current subset.
- Done when: the original ribbon appears and its link is clickable within the clip, the
  narrow layout keeps its horizontal banner, and translate and scale cases preserve their
  authored origin, flow dimensions, and transformed hit geometry.
- Related: std.gui.html.006, std.gui.html.023

### std.gui.html.014 — Legacy presentational HTML support is incomplete

- Tags: #feature #conformance #rendering #html
- Evidence: the remaining attributes legacy documents style themselves with — cell dimensions,
  `valign`, `bgcolor`, `border`, `cellpadding`, `cellspacing`,
  `hspace`, `vspace`, `nowrap`, and `<font color size face>` — are stored and never consulted,
  and the legacy elements `<center>`, `<font>`, `<big>`, `<strike>`, `<tt>` are unknown tags
  that default to unstyled inline. Saved mail, old manuals and tool-generated HTML from the
  attribute era lose the presentation carried by those unsupported features.
- Next: map the listed legacy attributes and element defaults into computed style and protect the
  result with an attribute-era fixture.
- Done when: the presentational attributes map to the computed style with the precedence of
  a zero-specificity author rule, the legacy elements carry their traditional default styles,
  and a fixture from the attribute era renders with its table borders, cell padding and centered
  blocks.
- Related: std.gui.html.003

### std.gui.html.015 — Cascade layers collapse into source order

- Tags: #bug #conformance #rendering #html
- Evidence: `@layer` blocks are parsed by `HtmlStyleSheet.parseAtRule`, unwrapped into
  plain source order, so a sheet that uses layers to de-prioritize its reset cascades in the
  wrong order.
- Next: retain declared layer order in the cascade and cover ordinary and important precedence with
  focused tests.
- Done when: layers retain their declared order, ordinary layered rules order below unlayered
  rules, and important declarations reverse layer precedence, with focused cascade tests.

### std.gui.html.016 — Extend CSS-wide resets past the inherited text subset

- Tags: #feature #conformance #html
- Evidence: `applyWideKeyword` handles `inherit`, `initial` and `unset` for selected text
  properties. The tests cover inherited link color and unset color. Background, layout and other
  properties have no shared default/copy handling, and `all`, `revert` and `revert-layer` lack
  cascade semantics. [CSS Cascading and Inheritance](https://www.w3.org/TR/css-cascade-5/#defaulting-keywords).
- Next: centralize per-property initial and inheritance metadata and make origin and layer
  fallback explicit in the cascade before implementing the revert variants.
- Done when: inherited and noninherited properties, shorthand resets, `all`, fallback to a former
  origin and fallback to a former layer have independent tests.
- Related: std.gui.html.015

### std.gui.html.019 — Verify parser limits and graceful truncation

- Tags: #test #security #robustness #html
- Evidence: the byte cap and element depth cap bound source storage and nesting. Existing tests
  cover implicit structure and recovery from misnested formatting. There is no focused coverage
  tying recovery and parser diagnostics to byte limits, long attribute values or CSS value budgets.
- Next: add fixtures that cross the documented limits and assert the resulting document state
  and availability of diagnostics through `HtmlView`.
- Done when: existing content remains readable after truncation, parser and stylesheet state are
  consistent, and the host can distinguish preserved content from content omitted by a limit.

### std.gui.html.020 — Rebaseline parsing on the large Rustdoc fixture

- Tags: #optim #test #html
- Evidence: the earlier profile of `html.rustdoc-large.html` (8.15 MB) measured about 130 ms for
  Swag and 64 ms for Rust `tl`. It preceded the source-size reservations in `reserveForSource`.
- Next: repeat the same parsing comparison and profile tokenizer scanning, text storage and
  attribute storage separately. Record the workload and measurement outside the backlog.
- Done when: parsing the fixture takes under 100 ms under the reproduced conditions, or a
  documented profile identifies the next independently measurable cost.

### std.gui.html.023 — `z-index` does not hoist a positioned descendant into its stacking context

- Tags: #bug #design #conformance #ui #rendering #html
- Evidence: `paintChildren` orders positioned *siblings* by `stackingLevel` within their parent, and
  `hasStacked` is set on a box only when one of its own children carries a non-zero level. A
  positioned box nested under static ancestors therefore paints at its tree level: a `z-index: 10`
  badge inside a plain wrapper still draws under a later sibling of that wrapper, which is the
  ordinary overlay and dropdown idiom. Hit testing, scroll-region lookup and selection repeat the
  same walk shape, so the order has to be shared rather than fixed in the painter alone.
- Next: decide where the stacking context is built. Collect each context's positioned descendants once after layout and share its order
  across the four walks. Track which features create a stacking context, including a positioned
  element with a level and `opacity` below one.
- Done when: a positioned descendant paints, hit tests and selects at its stacking-context
  level rather than its tree level, the boxes that create a context are documented, and a golden
  holds the overlay idiom.
- Related: std.gui.html.006

### std.gui.html.027 — Read WOFF2 fonts and choose split faces per character

- Tags: #feature #conformance #rendering #i18n #font #html
- Evidence: `@font-face` loads local and embedded TrueType, OpenType and WOFF files under the
  stylesheet's resource root and picks a face by weight and style. The Rust 1.90.0 offline book
  ships WOFF2 only, which the font reader does not decode, so its Font Awesome icons still show
  missing-glyph marks. A family split by `unicode-range` draws every run with the file that covers
  Latin letters, and faces stay cached for the life of the process.
  [CSS Fonts font resources](https://www.w3.org/TR/css-fonts-4/#font-resources).
  [Rust 1.90.0 offline documentation](https://static.rust-lang.org/dist/rust-docs-1.90.0-x86_64-unknown-linux-gnu.tar.xz).
- Next: decode WOFF2 in the font reader, then split runs at `unicode-range` boundaries.
- Done when: the Rust Book navigation icons draw from the bundled font, and a family split into
  Latin and Cyrillic files draws each script from its own file.
- Related: std.gui.html.010

### std.gui.html.028 — Complete layered CSS imports and diagnostics

- Tags: #feature #conformance #robustness #html
- Evidence: Scope loads the versioned local CSS links in the published Python 3.13 `pathlib`
  manual and applies the nested `basic.css` import. Relative imports use their stylesheet's
  directory and keep source order and enclosing media conditions. The loader bounds the active
  import chain and local reads. It evaluates `supports()` qualifiers, skips layered imports and gives
  no diagnostic for missing files, cycles or limits.
  [Python 3.13 documentation package](https://deb.debian.org/debian/pool/main/p/python3.13/python3.13-doc_3.13.5-2+deb13u5_all.deb).
  [CSS Cascade Level 5](https://www.w3.org/TR/css-cascade-5/#at-import).
- Next: resolve `layer` qualifiers with the existing media conjunction and expose
  file-resolution failures in the document's diagnostic surface.
- Done when: imported rules obey both conditional and layer ordering, and missing files, cycles,
  and size limits have focused diagnostics.
- Related: std.gui.html.010, std.gui.html.015, std.gui.html.027

### std.gui.html.029 — Apply CSS masks to the composed element

- Tags: #feature #conformance #rendering #html
- Evidence: `paintDecorations` uses a decoded mask image to shape the box's background color,
  including SVG data URLs. The mask is centred and fitted within the box and does not apply to
  its text, images or descendant painting. [CSS Masking rendering model](https://www.w3.org/TR/css-masking-1/#the-mask-image-rendering-model).
- Next: apply bounded group coverage to the composition of a box and its visible contents,
  preserving the current CSS icon case. Add mask sizing and position alongside background layers.
- Done when: a mask clips text, background and child content consistently, simple CSS icon masks
  retain their pixels, and unsupported or missing mask sources have a documented result.
- Related: std.gui.html.010

### std.gui.html.030 — Add a print media context for HTML output

- Tags: #feature #conformance #rendering #api #html
- Evidence: `HtmlMediaState` describes only an interactive screen, so callers cannot request a
  print layout. The Rust ownership chapter ships separate local print rules to remove screen
  navigation and adapt the page to paper.
  [Rust 1.90.0 offline documentation](https://static.rust-lang.org/dist/rust-docs-1.90.0-x86_64-unknown-linux-gnu.tar.xz).
- Next: resolve authored rules for a print medium and its page dimensions through an HTML print
  or export path without changing the open screen layout.
- Done when: a document's local `media="print"` sheet and `@media print` rules apply to its print
  layout and the same document keeps its screen navigation in the interactive view.

### std.gui.html.035 — Support vertical writing modes in HTML layout

- Tags: #feature #conformance #ui #rendering #i18n #html
- Evidence: `HtmlComputedStyle` maps logical margin and padding for horizontal writing. Layout
  has one horizontal inline axis and writes each line on a vertical stack. Documents using
  `writing-mode: vertical-rl` or `vertical-lr` still use horizontal text flow.
  [CSS Writing Modes](https://www.w3.org/TR/css-writing-modes-4/#block-flow).
- Next: carry the computed writing mode into box and line layout, then use its axes for logical
  margins, padding and vertical line placement.
- Done when: vertical right-to-left and left-to-right columns match browser-checked CJK examples,
  and selection geometry and keyboard movement follow the displayed axes.
- Related: std.gui.html.007, app.scope.epub.005

### std.gui.html.036 — Complete HTML interaction selectors and link focus

- Tags: #feature #conformance #ui #a11y #html
- Evidence: Scope and Chromium reveal the GNU Bash manual's heading link through
  `span:hover a.copiable-link` and preserve its layout and fragment. Scope applies `:hover`
  to `visibility` at paint and hit-test time.
  [GNU Bash manual source package](https://deb.debian.org/debian/pool/main/b/bash/bash-doc_5.2.37-2_all.deb).
- Evidence: links with destinations in standalone HTML support Tab and Shift+Tab with a visible
  focus indicator, and Enter follows the normal link path. The original Click Utilities page
  traverses its two `echo()` occurrences in the same order as Chromium and opens the local API
  section. The GUI regression covers `tabindex` order, hidden links, off-screen inline links,
  exiting the document, and fragment activation.
  [Click documentation, `utils.html`](https://deb.debian.org/debian/pool/main/p/python-click/python-click-doc_8.2.0+0.really.8.1.8-1_all.deb).
- Next: apply the remaining `:hover` declarations and add `:active`, `:focus`, `:focus-visible`,
  and `:focus-within` with targeted restyling. Extend link focus to embedded HTML and reveal it
  within nested scrolling regions.
  [Selectors Level 4](https://www.w3.org/TR/selectors-4/#useraction-pseudos).
- Done when: browser comparisons cover inherited paint and geometry when hover or focus moves,
  and keyboard traversal reveals and activates links in embedded documents and clipped regions.
- Related: std.gui.html.038

### std.gui.html.037 — Complete base URL handling for offline HTML

- Tags: #feature #conformance #security #html
- Evidence: the file viewer resolves the first local `base href` in the document head for linked
  stylesheets, images and relative file navigation, within any enclosing publication root.
  The original LibreOffice Draw help chapter again shows its styled masthead, command card and
  media when opened directly from its installed directory tree.
  [LibreOffice French help 25.2.3, `fr/text/sdraw/01/insert_layer.html`](https://deb.debian.org/debian/pool/main/libr/libreoffice/libreoffice-help-fr_25.2.3-2+deb13u12_all.deb)
- Evidence: local paths and fragments are percent-decoded for every resource and link. An unsupported
  base URL keeps the document directory, and a fragment-only link stays in the page under any base.
- Next: resolve fragment destinations against a base naming another document and treat relative links
  under a nonlocal base as remote.
- Done when: a fragment resolves against a local base naming a document, and a remote base keeps its
  relative destinations passive without opening files of the same name nearby.
- Related: std.gui.html.028

### std.gui.html.038 — Complete HTML disclosure semantics and keyboard access

- Tags: #feature #conformance #ui #a11y #html
- Evidence: clicking an authored first summary opens and closes its disclosure in file-backed
  and standalone HTML views. The Click “Windows Console Notes” changelog reveals the original
  note and can collapse again. The open attribute updates styling, the marker and visibility
  of direct text, while text selection and links in the summary retain their normal behavior.
  [Click documentation, `wincmd.html`](https://deb.debian.org/debian/pool/main/p/python-click/python-click-doc_8.2.0+0.really.8.1.8-1_all.deb)
- Next: give summaries a keyboard focus stop and activation, provide the default summary for
  bare details, implement exclusive named groups, and propagate expanded height to embedded
  Markdown fragments.
- Done when: the first summary, a synthesized fallback, and summaries in a named group match
  browser behavior for focus, pointer and keyboard activation. Expanding embedded details
  reveals the full content and preserves the outer reader's scroll anchor.
- Related: std.gui.html.036

### std.gui.html.039 — Place inline floats on the active line

- Tags: #bug #conformance #rendering #html
- Evidence: the original Sphinx 8.1.3 Logging and Project API pages use
  `.viewcode-link { float: right }` for their `[source]` links. Chromium puts the link on
  the same line as `getLogger`, `SphinxLoggerAdapter`, `warning`, and `doc2path`. Scope
  puts those links one line below. Chromium already drops the link for the longer
  `Project` signature when the two cannot share the line.
  [Sphinx 8.1.3 manual, `extdev/logging.html` and `extdev/projectapi.html`](https://deb.debian.org/debian/pool/main/s/sphinx/sphinx-doc_8.1.3-5_all.deb)
- Next: preserve an inline float's position in the sequence of runs. Place it beside the
  active line when the laid-out text, float margins, and existing exclusions leave room.
  Keep the existing block-float behavior and preserve `clear`, source order, and link hit
  targets.
  [CSS 2.2 float placement](https://www.w3.org/TR/CSS22/visuren.html#float-position)
- Done when: the original short signatures match Chromium's single-line placement and the
  longer signatures and narrow viewports move the float to a later line without overlap.

### std.gui.html.040 — Render CSS list marker images

- Tags: #feature #conformance #rendering #html
- Evidence: the French Debian Administrator’s Handbook imports `Common_Content/css/common.css`
  through `default.css`. Its first list uses `list-style-image: url("../images/dot.png")`
  with `circle` as the marker fallback. Chromium paints all five original 5×6 PNG markers.
  Scope and a Chromium diagnostic that disables only `list-style-image` show hollow circles.
  [Debian Administrator’s Handbook 11, `fr-FR/sect.why-debian.html`](https://deb.debian.org/debian/pool/main/d/debian-handbook/debian-handbook_11.20220922_all.deb)
- Next: carry the winning image and stylesheet resource base through inheritance, resolve it
  through the local image cache, and paint it at its intrinsic size on the first list line.
  Apply the same margin and baseline rules to inside and outside markers. Use the declared
  text marker when the image is disabled or unavailable.
- Done when: the original five markers match Chromium, a nested list can select its own image,
  and a missing or disallowed URL uses the authored text fallback without changing item order.
- Related: std.gui.html.010, std.gui.html.028

### std.gui.html.041 — Raise the inline children of superscript and subscript text

- Tags: #bug #conformance #rendering #html
- Evidence: layout reads `vertical-align` from the style of each text item, and the property does not
  inherit, so `<sup><a href="#n">1</a></sup>` stays on the baseline while `<a href="#n"><sup>1</sup></a>` is
  raised. Browsers raise both. The Word reader writes its note and comment marks in the first form.
- Next: carry the shift of an aligned inline box to its inline descendants when their line is placed.
- Done when: both forms draw the mark at the same height, and nested shifts add up as in Chromium.

### std.gui.html.042 — Split HTML attributes on ASCII white space only

- Tags: #bug #conformance #i18n #html
- Evidence: `parser.swg` and the class reader of `document.swg` test single bytes with
  `Latin1.isSpace`, which accepts 0x85 and 0xA0. Those bytes also end UTF-8 characters:
  `Р` is `D0 A0`. An unquoted attribute value or a class name holding one is cut inside
  the character. The page's text reader had the same defect and no longer does.
- Next: give the module one HTML white-space test (tab, line feed, form feed, carriage
  return, space) and use it at these sites.
- Done when: `class="РР"` matches `.РР`, and `id=РР` is found by its fragment.

### std.gui.html.043 — Keep relative offsets and negative margins out of the following flow

- Tags: #bug #conformance #rendering #html
- Evidence: `layoutBlockChildren` in `controls/html/layout.swg` continues at the bottom of a child's box
  after `position:relative` has moved it, so a `top` offset also moves the blocks that follow. Adjoining
  margins collapse with `Math.max` alone, so a negative margin beside a zero one is ignored. Swag Scope
  works around both when it places slide text.
- Evidence: some one-pixel borders disappear at fractional positions, as in the text boxes of
  `viewer.pptx.typography.lines.paper.png`, which show only two or three of their four sides.
- Next: continue the flow from the box's place before its relative offset, add the largest positive and the
  smallest negative of adjoining margins, and snap thin borders to at least one device pixel.
- Done when: focused layout tests cover the three cases and that golden shows every side of its boxes.

### std.gui.html.044 — Refine the loading of host-supplied resources

- Tags: #optim #investigate #html #net
- Evidence: `HtmlView.setRemoteText` lays out a page whose sheets, pictures and fonts its host
  supplies. Pictures, including SVG, are decoded by the pass that lays them out, and
  each batch of sheets or fonts reads the rules and lays the page out again. Only the example
  `web1` hosts such a page, and no official application does. On a virtual display without a
  graphics card, `web1` took seconds to show its first page; the resources then came in 16 ms, and
  the time of the window start and of the first layout were not separated.
- Next: measure on real pages, through `web1`, the cost of the repeated layouts and of the decoding
  before changing either.
- Done when: a page with many resources stays responsive while they arrive.
- Related: std.core.075

### std.gui.html.045 — Let HTML forms be filled and submitted

- Tags: #feature #ui #api #html
- Evidence: `form`, `input`, `select`, `textarea` and `button` are parsed, but no control takes
  input and nothing is submitted, so a web page offers no search and no sign-in.
- Next: show text fields, checkboxes, radio buttons, lists and buttons with their state and
  keyboard focus, then hand the host the method, URL and encoded fields of a submission.
- Done when: a search form and a sign-in form of a local server work by keyboard and pointer, and
  the view still opens no connection.
- Related: std.gui.html.036

### std.gui.html.046 — Choose the picture of `srcset` and `picture`

- Tags: #feature #conformance #rendering #image #html
- Evidence: the engine reads the `src` of a picture only; it reads neither `srcset` nor the
  `source` elements of `picture`, which web pages use for resolution and format.
- Next: select one candidate from the density, the laid-out width and the media and type
  conditions, and request that one only.
- Done when: the cases of the HTML standard for width and density descriptors pick one candidate
  each, and a page that gives only `srcset` shows its picture.

### std.gui.html.047 — Show what stands for embedded content

- Tags: #feature #ui #rendering #html
- Evidence: `iframe`, `video`, `audio`, `object` and `canvas` are recognized and not played or
  loaded.
- Next: draw each with its size, its poster or fallback content and its address, which activates
  as a link.
- Done when: a page with a frame and a video keeps its layout and lets the reader reach both.

### std.gui.html.048 — Print a host-supplied page with its resources

- Tags: #bug #rendering #api #html
- Evidence: `HtmlPrintLayout` lays a print out from the source text alone, so a page set by
  `HtmlView.setRemotePage` would print without its sheets and pictures.
- Next: hand the print layout the resources the view already holds.
- Done when: printing a page from a local server gives its sheets, pictures and fonts, and asks the
  host for nothing already held.
- Related: std.gui.html.030

### std.gui.html.049 — Show the settled state of CSS animations and transitions

- Tags: #feature #rendering #html
- Evidence: the engine reads no `@keyframes`. Content that a page hides until an animation reveals
  it can stay hidden.
- Next: collect such pages, then apply the final values of a finite animation that keeps them.
- Done when: the collected pages show their content, without any motion.

### std.gui.html.050 — Decide whether pages run scripts

- Tags: #feature #design #investigate #security #html
- Evidence: the engine runs no script, so a page built by script shows empty or partial. Running
  scripts needs a JavaScript engine, a document model they can change, event and network
  interfaces and a sandbox, each far larger than the rest of this backlog.
- Next: measure on the pages the readers want how many are unreadable without scripts, then decide:
  stay script-free, or adopt an existing engine.
- Done when: the decision and its grounds are written in the header of this file.
