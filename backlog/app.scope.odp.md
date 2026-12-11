# Swag Scope ODP Viewer Backlog

Reading and inspecting OpenDocument presentations.

### app.scope.odp.001 — Finish Impress master and drawing inheritance

- Evidence: page dimensions, basic master backgrounds and shapes, style inheritance, fitted
  canvas and speaker notes work. Master placeholder samples stay hidden. The reader simplifies
  unresolved placeholder geometry, groups, transforms and non-uniform authored page sizes.
  [LibreOffice's master-page guide](https://help.libreoffice.org/latest/en-US/text/simpress/guide/masterpage.html).
- Next: compare a deck with inherited placeholders, slide overrides and nested transformed groups;
  preserve read order and use the shared ODF drawing path for object placement.
- Done when: placeholder geometry and common grouped objects follow their slide and master
  properties, with explicit notices for omitted geometry.
- Related: app.scope.odg.001, app.scope.viewers.009

### app.scope.odp.002 — Defer ODP slide, preview and note loading

- Evidence: `Odp.load` scans `content.xml` and builds every slide before presenting the first
  one. The shared panel already creates visible gallery previews on demand.
- Next: index document order and bounded slide offsets, then use the shared presentation model
  to load selected slides, visible thumbnail neighbors and the selected slide's notes.
- Done when: large decks can show the first slide without rendering later slides, cancelling or
  switching documents releases work, and an unavailable slide leaves the remaining deck usable.
- Related: app.scope.pptx.005, app.scope.viewers.004

### app.scope.odp.003 — Show static Impress tables, charts and rich slide objects

- Evidence: slide 2 of Linux Terminal for Beginners now keeps the named JPEG’s centered crop,
  its two option columns and illustrations on the fitted canvas, and readable automatic ink.
  Impress still preserves the centered title, authored paragraph spacing and the thought
  cloud’s curved outline and tail. Scope simplifies embedded charts, objects and other paint.
  [Published lesson](https://github.com/Tornike-Skhulukhia/linux_terminal_for_beginners/blob/0e6467c4611e7d8bce7149da5ee6b3b116a0c281/1/1.odp).
- Next: preserve inherited title alignment, paragraph spacing and cloud callout geometry. Add
  smaller repeating bitmap tiles, authored offsets and automatic ink for other bitmap formats.
  Cover a style-inherited table, an embedded chart and an authored poster on the fitted canvas.
- Done when: representative fills, callouts, chart/table content and posters preserve
  their authored appearance and placement, unsupported media and animation are named, and the
  text and notes views remain usable.
- Related: app.scope.odg.002, app.scope.pptx.008, app.scope.pptx.010
