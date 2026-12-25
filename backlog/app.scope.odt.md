# Swag Scope ODT Viewer Backlog

Reading and inspecting OpenDocument text documents.

Reference product: [LibreOffice Writer Guide](https://books.libreoffice.org/en/WG75/WG75-WriterGuide.pdf). It is feature evidence for this viewer, not a code or runtime dependency.

### app.scope.odt.001 — Render authored ODT page styles and section transitions

- Tags: #feature #conformance #rendering #office
- Evidence: the reader uses the first declared page width and margins for a continuous reading
  surface. Master-page columns, column and soft page breaks, per-paragraph master pages and text
  sections with balanced columns are laid out. Page heights, landscape section changes and
  repeated headers/footers remain unsupported.
  Scope shows the completed illustrated cover and the opening reader note in one flow.
  Writer places them on separate pages. [French ministry LibreOffice guide](https://github.com/codegouvfr/documentation-libreoffice/blob/95a4c84db7db6cd27822edbfbe54089b5359156a/Documentation/4.0/libo_general_presentation_generale_v4.odt).
- Next: use a Writer document with cover, body, landscape section and distinct first/left/right
  headers to resolve authored master pages and transitions in order.
- Done when: supported page dimensions, breaks, running text and field labels follow their
  declared styles and whole-document reading and printing preserve the proper order.
- Related: app.scope.viewers.002, app.scope.viewers.009

### app.scope.odt.003 — Preserve drawing anchors and the last Writer table details

- Tags: #feature #conformance #rendering #office
- Evidence: Scope preserves repeated cells and rows, basic cell styles, declared table widths,
  column widths and relative column shares (`style:column-width`, `style:rel-column-width`, which
  Writer prefers when both exist), minimum and fixed row heights, repeated table-header rows as a
  `thead` group, column wrappers and horizontal offsets. It keeps merges, vertical alignment, shared and
  separate borders, turned text, nested tables, row and table backgrounds, default cell styles and
  right-to-left tables (`odt/tables/complex.odt`), and it projects paragraph-anchored text
  boxes and pictures as floated or centered blocks. A generated table and frame comparison with
  LibreOffice 24.2 matches those cases.
  In tables, dash-dot and fine-dashed lines become plain dashes, groove and ridge lines a solid one, and
  lines of unequal widths an even double one. The row height that turned text needs is estimated, a
  background picture only raises the simplified notice, and a repeated row whose cell also covers the
  next one loses that merge.
  Paragraph-anchored frames with `style:wrap="run-through"` cover their text at the
  authored `svg:x` and `svg:y`, ahead of the paragraph. A run-through frame anchored to a
  character or the page covers its text at the authored offsets (`odt/frame-offsets.odt`): a
  page frame by the page margin and the estimated height above its paragraph, a character frame
  by the estimated width of the text before it. A wrapped frame with an offset from its
  paragraph floats ahead of the lines from that height down, which the estimate may place a line
  from Writer's. The other anchors and offset references stay blocks, and label
  widths and frame positions are estimated. A wrapped frame anchored to a character floats from its
  `svg:y` down, plus the estimated line of that character when the offset measures from it
  (`odt/marks/marks.odt`).
  Writer drops the columns of a `table:table-column-group` that nests
  `table:table-header-columns`, which Scope still shows. In the Extensions guide, the support
  title centers across its two columns, and the Draw guide uses a six-row merge for its map
  explanation. Scope reads embedded MathML with indices, exponents, fractions, roots and
  matrices when the cached preview is unavailable, and compares to the Math guide's introduction,
  where Writer's cached picture sets the radical fraction, the matrix and sulfate. It draws a
  stretchy fence as one tall glyph rather than a bracket that follows the rows, and the other
  MathML elements of that guide (limits, fences, styles) still leave the object unavailable.
  Other embedded objects and parts of the Draw guide's vector illustration remain unavailable.
  In `conversions_critères` on page 18 of the Base guide, the black text highlight of A6 now
  paints behind the text with a light foreground, and the blank A7-style cells keep their
  authored `#B2B2B2` fill without a bar. That comparison rests on the generated markup, not on a
  render of the table.
  [Extensions guide](https://github.com/codegouvfr/documentation-libreoffice/blob/95a4c84db7db6cd27822edbfbe54089b5359156a/Documentation/6.3/libo_extensions_6.3.odt)
  [Draw guide](https://github.com/codegouvfr/documentation-libreoffice/blob/95a4c84db7db6cd27822edbfbe54089b5359156a/Documentation/7.2/odt/libo_draw_version_7.2.odt)
  [Math guide](https://github.com/codegouvfr/documentation-libreoffice/blob/95a4c84db7db6cd27822edbfbe54089b5359156a/Documentation/7.2/odt/libo_math_ecrire_une_formule_7.2.odt)
  [Base guide](https://github.com/codegouvfr/documentation-libreoffice/blob/95a4c84db7db6cd27822edbfbe54089b5359156a/Documentation/7.2/odt/libo_base_version_72-mode_d_emploi.odt).
- Next: honor the other anchors and offset references of frames.
  Project the remaining MathML elements of the Math guide and size fences
  to their rows. Render page 18 of the Base guide to confirm the A6 and A7 cells. Draw
  the background pictures of tables, rows and cells.
- Done when: cell geometry and drawing bounds follow the
  source, nested content stays in reading order and unsupported objects receive an explicit local
  marker. The Base guide's A6 label stays legible on its black highlight and adjacent blank
  A7-style cells retain the gray fill without painting a highlight where there is no text.
- Related: app.scope.odg.001, app.scope.viewers.009

### app.scope.odt.004 — Preserve master-page columns and authored column breaks

- Tags: #feature #conformance #rendering #office
- Evidence: the reader lays the columns of the first master-page layout out side by side with
  their relative widths and indents, starts the next column at an authored column break and
  the next page at a page break or a saved soft page break, and places a page-anchored frame
  above the first paragraph of its page and column. The French ministry's Calc and Base 7.2
  quick references show their headings and the Base queries title where Writer does. Writer
  saves neither the paragraph where text overflows from one column into the next nor
  its height, so Scope estimates the overflow from the characters, line height, spacing and
  frame heights it has laid out. On page 1 of the Base reference the estimate starts the third
  column about two paragraphs after Writer does, and Scope's own fonts make the rendered columns
  taller than the estimate. A paragraph whose style names a master page starts a page with that
  master's layout, so a Standard page, a two-column page and a Standard page again flow as
  Writer lays them out (`odt/master-pages.odt`, three pages in LibreOffice 24.2); the first
  paragraph's master also gives the page the document opens with, as in `odt/sample.odt`, whose
  first heading switches to the narrower HTML master. A `text:section` with `style:columns` lays
  its paragraphs and tables out as whole blocks balanced over its columns, as Writer does
  (`odt/text-sections.odt`: 3 and 3, 3, 3 and 1, and an authored break). A paragraph that overflows a
  column continues in the next at a wrapped line, keeping two lines on each side (`odt/column-flow.odt`),
  and a table adds the height of its estimated rows. The estimate wraps words with a fixed glyph
  factor, so it can end a column a line from Writer's, a paragraph inside a balanced section is not
  split between its columns, a table taller than its column stays whole, and a section inside a
  column of a multi-column master page keeps one column. A master page's `style:next-style-name`
  gives the page after a saved soft page break its layout (`odt/next-masters.odt`); a break that
  Writer did not save, such as the one in an overflowing single-column page, does not switch.
  [Calc 7.2 quick reference](https://github.com/codegouvfr/documentation-libreoffice/blob/95a4c84db7db6cd27822edbfbe54089b5359156a/Memento/7.2/libo_calc_memento_7.2.odt)
  [Base 7.2 quick reference](https://github.com/codegouvfr/documentation-libreoffice/blob/95a4c84db7db6cd27822edbfbe54089b5359156a/Memento/7.2/libo_base_memento_7.2.odt).
- Next: split the paragraphs of a balanced section and the rows of an overflowing table at line and
  row boundaries, nest a section in a column, switch master pages on an overflow that Writer did
  not save a break for, and measure table rows and text with the viewer's fonts instead of the
  estimate.
- Done when: documents that change columns by master page or section keep each part in its
  authored columns, and the overflow column starts at the paragraph Writer chose on the Base
  reference's first page.
- Related: app.scope.odt.001, app.scope.odt.003, app.scope.viewers.009

### app.scope.odt.006 — Present the first page of an ODT that begins with a very long block

- Tags: #optim #startup #office
- Evidence: a long text shows its first pages from the start of `content.xml` while the rest is read.
  Only finished blocks are shown, so a text whose first table or section does not end in the first
  4 MB of that part still waits for the whole projection. So does one whose first paragraph holds a
  named comment whose range does not end there.
- Next: take the rows a table has finished as the opening, with the table closed after them, and check
  that the column widths match those of the whole table.
- Done when: a text made of one very long table shows its first rows before the rest is read.
- Related: app.scope.odt.001, app.scope.docx.011, app.scope.viewers.009
