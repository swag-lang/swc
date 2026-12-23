# Swag Scope ODP Viewer Backlog

Reading and inspecting OpenDocument presentations.

Reference product: [LibreOffice Impress Guide](https://books.libreoffice.org/en/IG75/IG75-ImpressGuide.pdf). It is feature evidence for this viewer, not a code or runtime dependency.

### app.scope.odp.001 — Finish Impress master and drawing inheritance

- Evidence: page dimensions, basic master backgrounds and shapes, style inheritance, fitted
  canvas and speaker notes work. Master placeholder samples stay hidden. Presentation-style
  paragraph alignment, gradient and hatch fills and backgrounds, rotated shapes and
  `draw:textarea-vertical-align` (`top`, `middle` and `bottom` on rectangles, custom shapes,
  ellipses and presentation placeholders, `text-anchor.odp`) work.
  Each outline level takes its type, label and margins from the master's outline styles
  (`odp/objects/outline.odp`).
  LibreOffice 24.2 collapses a frame that omits its geometry instead of inheriting the master's,
  while Scope deliberately reads its text in the reading layout. Impress ignores
  `draw:transform` on `draw:g` and never writes it, and so does Scope. The reader simplifies
  unresolved placeholder geometry and non-uniform authored page sizes.
  Slide 2 of Open Decision Framework Community keeps its master banner, footer rule and logo
  and resolves the slide-local decimal field to `2`, as Impress does.
  [Published presentation](https://github.com/open-organization/open-decision-framework/blob/b825bc97a3788dabbb796c23f52e69c2720b04b5/ODF-community.odp).
  The mapsforge barcamp droidcon deck's Agenda slide now also resolves `2` from its visible
  master field. Unsupported decorations still put this deck in the reading layout, which
  places the number in the text flow.
  [Conference presentation](https://github.com/mapsforge/mapsforge/blob/071132dfce3b75e19af7efda4caf15be2ed9a02c/docs/presentations/barcamp%20droidcon%202010.odp).
  [LibreOffice's master-page guide](https://help.libreoffice.org/latest/en-US/text/simpress/guide/masterpage.html).
- Next: compare a deck with inherited placeholders and slide overrides;
  preserve read order and use the shared ODF drawing path for object placement. Compare and
  resolve alternate number formats, adjusted and relative page fields, and stale page counts.
- Done when: placeholder geometry and common grouped objects follow their slide and master
  properties, slide fields agree with Impress and omitted geometry is named.
- Related: app.scope.odg.001, app.scope.viewers.009

### app.scope.odp.002 — Defer ODP slides, ODG pages and their previews and notes

- Evidence: `Odp.load` scans `content.xml` and builds every slide before presenting the first
  one. The same renderer projects the entire content of ODG and FODG drawings before showing
  a page. The shared panel creates visible gallery previews on demand.
- Next: index document order and bounded slide offsets, then use the shared presentation model
  to load selected slides, visible thumbnail neighbors and the selected slide's notes.
- Done when: large decks and drawings show their first slide or page without decoding the
  others. Cancelling or switching documents releases work, and an unavailable page leaves the
  rest of the document usable.
- Related: app.scope.pptx.005, app.scope.viewers.004

### app.scope.odp.003 — Show static Impress tables, charts and rich slide objects

- Evidence: slide 2 of Linux Terminal for Beginners now keeps the named JPEG’s centered crop,
  its two option columns and illustrations on the fitted canvas, and readable automatic ink.
  Impress still preserves the centered title, authored paragraph spacing and the thought
  cloud’s curved outline and tail. Static tables and embedded charts are drawn
  (`odp/objects/objects.odp`), without the default grey chart wall and the box of the legend.
  Dashes, line markers and solid fill and stroke opacity draw as Impress 24.2 does on straight
  lines, plain boxes and ellipses (`drawing-paint.odp` page 4: lines are SVG pictures and box
  strokes SVG overlays centered on the outline), and now on any outline. Gradient and hatch
  transparency remain simplified. Square, rectangular, radial and
  ellipsoid gradients and hatches, including hatch page backgrounds, draw as stepped polygons
  because HtmlView paints only `linear-gradient(`, with no radial or repeating gradient and no
  CSS transform.
  [Published lesson](https://github.com/Tornike-Skhulukhia/linux_terminal_for_beginners/blob/0e6467c4611e7d8bce7149da5ee6b3b116a0c281/1/1.odp).
  Open Decision Framework Community’s Overview slide used tighter paragraph spacing and
  generic black bullets in Scope, where Impress keeps the section gaps and gray list markers. Spacing
  and markers now follow the styles, and this deck has not been compared again.
  [Published presentation](https://github.com/open-organization/open-decision-framework/blob/b825bc97a3788dabbb796c23f52e69c2720b04b5/ODF-community.odp).
- Next: compare the two published decks again. Then smaller repeating bitmap tiles, authored offsets,
  automatic ink for other bitmap formats, posters, and gradient and hatch transparency.
- Done when: representative fills, callouts, chart/table content and posters preserve
  their authored appearance and placement, unsupported media and animation are named, and the
  text and notes views remain usable.
- Related: app.scope.odg.002, app.scope.pptx.008, app.scope.pptx.010
