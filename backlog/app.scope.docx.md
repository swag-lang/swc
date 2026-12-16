# Swag Scope DOCX Viewer Backlog

Reading and inspecting Word documents in DOCX format.

DOCX-specific corpus and resource checks also live in `app.scope.viewers.009`. Shared per-file state
lives in `app.scope.viewers.003`.

### app.scope.docx.001 — Complete DOCX section transitions and nested-table pagination

- Evidence: Scope preserves changing section page boxes and linked first, even and default
  headers and footers. The ESIC Working Group 1 landscape appendix retains its unnumbered funding
  footer, matching Writer. Simple row-boundary splits work after a break within the row. A
  break at its start can leave it on the preceding page, and nested tables and repeated breaks in
  a row lack a layout policy. Odd/even section starts and multi-column sections are still
  simplified. [Published report](https://github.com/pkrishnakishore/pkrishnakishore.github.io/blob/8785c97825eba0b88cee4dd3e8e07a5229fe5975/WG1_Demand_Report%204a_for%20open%20consultation.docx).
- Next: add fixtures for row-start and nested-table breaks, odd/even section starts, and column
  breaks. Model their authored order before running page layout.
- Done when: the affected pages preserve section geometry, row boundaries and repeated table
  headings, with a specific notice for unsupported layout.
- Related: app.scope.viewers.009

### app.scope.docx.002 — Handle automatic DOCX footnote overflow and continuations

- Evidence: per-page notes follow authored breaks in paragraphs, lists and table rows and link
  back to their references. Whole notes still render in a page's bottom track without automatic
  overflow placement. Complex note formatting is represented by readable prose and a limitation.
- Next: compare a Word or Writer document with a full body page, a long footnote, adjacent notes
  and a continuation separator. Determine which content reflows and which carries to another page.
- Done when: the footnote and its reference remain linked across automatic breaks, continuation
  content remains in reading order, and any omitted objects or formatting have a local notice.
- Related: app.scope.docx.001, app.scope.viewers.009

### app.scope.docx.003 — DOCX comments are detached from their text ranges

- Evidence: classic comment authors and escaped text appear once in first-reference order. Inline
  references open their comment, and a return link targets the start of a comment range. Range
  spans, overlapping/cross-paragraph ranges and threaded replies are not fully represented.
- Next: add fixtures for overlapping and cross-paragraph ranges, comments in table cells, and
  threaded replies; preserve each supported range and explicitly disclose unsupported reply forms.
- Done when: each supported classic comment is anchored to its authored text range, its marker opens
  the comment and the comment returns to that range; missing references and unsupported ranges or
  replies have focused tests and visible notices.
- Related: app.scope.viewers.009

### app.scope.docx.004 — Complex DOCX tables and drawings lose structure

- Evidence: Scope preserves nested tables, horizontal and vertical spans, authored widths, vertical
  alignment, plain and pattern-blended cell fills, authored `w:trHeight` minimums and solid borders
  from direct properties or unconditional table styles. Rows without a `w:cnfStyle` qualifier take
  the header, first-column and horizontal and vertical band regions of their table style from
  `w:tblLook` and `w:tblStyleRowBandSize`, with the region fills and bold, italic and colour
  character formatting. Last-row, last-column and corner regions follow the same switches and
  take Writer's precedence (corners, then the header and footer rows, then the first and last
  columns, then the bands); the last row and column leave the bands. A shared inside edge is
  painted once, with the border that wins in Writer: each cell contributes the edge it declares
  or the table's inside edge, the wider border wins, the cell after the edge wins a tie and an
  edge declared absent gives way. The ESIC reports use an inherited `TableGrid` in WG1 and
  directly colored borders in WG2. On page 3 of the WG5 report, the cost table stores explicit
  horizontal band qualifiers on six rows. Scope applies their saved `#C1E4F5` table-style fill.
  Generated probes compared with LibreOffice 24.2 show that LibreOffice treats `w:trHeight` with
  `w:hRule="auto"` as a minimum while Scope keeps the content height, and that LibreOffice does not
  fit a fixed-layout table whose grid (14400 twips) exceeds the 9360-twip text width, but lets it run
  past the page edge with the authored column widths. Scope sizes a table from `w:tblW` (dxa and
  percentage), `w:tblInd` and, for an auto width, the saved `w:tblGrid`, and a cell's `w:tcW` is the
  width of its column, so the last column ends on the table's right border as in Writer. A cell
  border on the table's outer edge replaces the table border there, a `double` border beats a
  `single` one of any width, `dashed` and `dotted` borders lose to a `single` one, a `nil` cell
  edge gives way to the border its neighbour declares or inherits from the table, and the left
  edge of a vertically merged cell shows no border that neither cell declares. Scope draws a
  `double` border as one solid line and discloses it, and `dashed` and `dotted` borders as solid
  lines in a cell with a missing side, because the HTML canvas does not draw a double line and
  treats a missing side as a different colour. Widths still differ from Writer in four ways: a
  percentage `w:tcW` resolves only in a table whose width is known in pixels (otherwise it is
  disclosed and ignored), a fixed layout takes its widths from the cells rather than the grid,
  an auto-width table of auto cells takes the saved grid where Word fits its content, and the
  cell padding stays at one pixel where Writer uses the 108-twip `w:tblCellMar` default.
  Striped and crossed `w:shd` patterns are painted as a
  half-coverage blend and disclosed; LibreOffice shows horizontal stripes closer to a 35 percent mix. Floating drawings,
  text boxes, shapes, charts and embedded objects still differ from Writer. A probe with a
  behind-text `wp:anchor` rectangle (25 percent `#4472C4`, two text-box paragraphs, text insets) has
  LibreOffice drawing the translucent rectangle at the paragraph origin, with both names over the
  normal body text flow.
  On page 1 of the WG3 and WG4 reports, Writer shows a translucent anchored rectangle behind the
  title with four organization names. Scope shows one image notice, from the VML fallback of the
  same object, and omits the fill and names in both reports. Each rectangle is authored as
  DrawingML in an `mc:Choice` that requires `wps`, with that VML `mc:Fallback`. Scope reads the
  first choice whose required extensions it reads, else the fallback.
  The 18F team charter’s final row in the “Our roles” table stores a 41.62 pt minimum height as
  the fractional twips `832.3828125`, which Scope read as no height at all and now reads as a
  55.47 px minimum. At 96 dpi that row measures 75 px in Writer.
  [WG1 report](https://github.com/pkrishnakishore/pkrishnakishore.github.io/blob/8785c97825eba0b88cee4dd3e8e07a5229fe5975/WG1_Demand_Report%204a_for%20open%20consultation.docx)
  [WG2 report](https://github.com/pkrishnakishore/pkrishnakishore.github.io/blob/8785c97825eba0b88cee4dd3e8e07a5229fe5975/WG2_Data_Report_Stage%204a_for%20open%20consultation.docx)
  [WG5 report](https://github.com/pkrishnakishore/pkrishnakishore.github.io/blob/eb9508432ad3e84b937bf87dd09b6dd090e03cfb/ESIC/WG5_Capacity_Report%204b_for%20open%20consultation.docx)
  [WG3 report](https://github.com/pkrishnakishore/pkrishnakishore.github.io/blob/eb9508432ad3e84b937bf87dd09b6dd090e03cfb/ESIC/WG3_AI_Report%204b%20Report_For%20Open%20Consultation.docx)
  [WG4 report](https://github.com/pkrishnakishore/pkrishnakishore.github.io/blob/eb9508432ad3e84b937bf87dd09b6dd090e03cfb/ESIC/WG4_Methods_Report%204b_for%20open%20consultation.docx)
  [18F team charter](https://github.com/18F/handbook/blob/c220f93896b39e9e4ab0f486a1d5bf346ac06e3e/downloads/TEMPLATE_Team_charter.docx).
- Next: Read `w:tblCellMar` and `w:tcMar` for the cell padding and size cells with them. Resolve
  percentage cell widths against a percentage table. Draw `double`, `dashed` and `dotted` borders
  on the HTML canvas and drop their disclosure. Compare the team charter's last row with Writer's
  75 px. Read fractional twips in the other measures that Word writes (`w:tcW`, `w:gridCol`).
  Start anchored drawing coverage with a
  behind-text `wp:anchor` rectangle carrying `wps:txbx/w:txbxContent`. Honor its position, extent,
  fill opacity and text insets. Read the paragraphs of its `w:txbxContent` once, from the branch
  that carries them, so the four names appear and the title keeps its normal text flow. Identify
  unsupported shapes, charts and embedded objects at their authored locations.
- Done when: supported tables retain row/cell order, spans, widths, alignment and paint. Shared and
  outer edges follow border precedence. Supported inline and anchored drawings remain at their
  authored text locations, and unsupported structures have a visible local notice. Both report
  covers show a single translucent rectangle behind the title, all four organization names once
  and no omission notice for that rectangle.
- Related: app.scope.viewers.009

### app.scope.docx.002 — Handle automatic DOCX footnote overflow and continuations

- Evidence: per-page notes follow authored breaks in paragraphs, lists and table rows and link
  back to their references. Whole notes still render in a page's bottom track without automatic
  overflow placement. Complex note formatting is represented by readable prose and a limitation.
- Next: compare a Word or Writer document with a full body page, a long footnote, adjacent notes
  and a continuation separator. Determine which content reflows and which carries to another page.
- Done when: the footnote and its reference remain linked across automatic breaks, continuation
  content remains in reading order, and any omitted objects or formatting have a local notice.
- Related: app.scope.docx.001, app.scope.viewers.009

### app.scope.docx.003 — DOCX comments are detached from their text ranges

- Evidence: classic comment authors and escaped text appear once in first-reference order. Inline
  references open their comment, and a return link targets the start of a comment range. Range
  spans, overlapping/cross-paragraph ranges and threaded replies are not fully represented.
- Next: add fixtures for overlapping and cross-paragraph ranges, comments in table cells, and
  threaded replies; preserve each supported range and explicitly disclose unsupported reply forms.
- Done when: each supported classic comment is anchored to its authored text range, its marker opens
  the comment and the comment returns to that range; missing references and unsupported ranges or
  replies have focused tests and visible notices.
- Related: app.scope.viewers.009

### app.scope.docx.004 — Complex DOCX tables and drawings lose structure

- Evidence: Scope preserves nested tables, horizontal and vertical spans, authored widths, vertical
  alignment, plain and pattern-blended cell fills, authored `w:trHeight` minimums and solid borders
  from direct properties or unconditional table styles. Rows without a `w:cnfStyle` qualifier take
  the header, first-column and horizontal and vertical band regions of their table style from
  `w:tblLook` and `w:tblStyleRowBandSize`, with the region fills and bold, italic and colour
  character formatting. Last-row, last-column and corner regions follow the same switches and
  take Writer's precedence (corners, then the header and footer rows, then the first and last
  columns, then the bands); the last row and column leave the bands. A shared inside edge is
  painted once, with the border that wins in Writer: each cell contributes the edge it declares
  or the table's inside edge, the wider border wins, the cell after the edge wins a tie and an
  edge declared absent gives way. The ESIC reports use an inherited `TableGrid` in WG1 and
  directly colored borders in WG2. On page 3 of the WG5 report, the cost table stores explicit
  horizontal band qualifiers on six rows. Scope applies their saved `#C1E4F5` table-style fill.
  Generated probes compared with LibreOffice 24.2 show that LibreOffice treats `w:trHeight` with
  `w:hRule="auto"` as a minimum while Scope keeps the content height; that LibreOffice does not fit
  a fixed-layout table whose grid (14400 twips) exceeds the 9360-twip text width, but lets it run
  past the page edge with the authored column widths; and that Scope sizes an auto-width table to
  the full text width and adds each cell's padding and border to its `w:tcW` width, so the last
  column of a 9360-twip grid ends about 13 px past the table's right border where Writer ends on
  it. Borders still differ from Writer in four ways. A cell border on the table's outer edge
  replaces the table border there, where Scope paints both. A `double` border beats a `single`
  one of equal width and even a wider one (double 4 over single 6), and `dashed` and `dotted`
  borders lose to a single border whatever the order; Scope reads only solid single borders and
  discloses the rest. A `nil` cell border is absent, so a neighbour's table border shows through
  where Scope hides it. Writer paints no right border for a cell that precedes a vertically merged
  continuation, where Scope paints it. Striped and crossed `w:shd` patterns are painted as a
  half-coverage blend and disclosed; LibreOffice shows horizontal stripes closer to a 35 percent mix. Floating drawings,
  text boxes, shapes, charts and embedded objects still differ from Writer. A probe with a
  behind-text `wp:anchor` rectangle (25 percent `#4472C4`, two text-box paragraphs, text insets) has
  LibreOffice drawing the translucent rectangle at the paragraph origin, with both names over the
  normal body text flow.
  On page 1 of the WG3 and WG4 reports, Writer shows a translucent anchored rectangle behind the
  title with four organization names. Scope shows one image notice, from the VML fallback of the
  same object, and omits the fill and names in both reports. Each rectangle is authored as
  DrawingML in an `mc:Choice` that requires `wps`, with that VML `mc:Fallback`. Scope reads the
  first choice whose required extensions it reads, else the fallback.
  The 18F team charter’s final row in the “Our roles” table stores a 41.62 pt minimum height.
  At 96 dpi, that row measures 75 px in Writer and 36 px in Scope, below the 55.49 px minimum
  in the file. The reader currently sizes the row from content alone.
  [WG1 report](https://github.com/pkrishnakishore/pkrishnakishore.github.io/blob/8785c97825eba0b88cee4dd3e8e07a5229fe5975/WG1_Demand_Report%204a_for%20open%20consultation.docx)
  [WG2 report](https://github.com/pkrishnakishore/pkrishnakishore.github.io/blob/8785c97825eba0b88cee4dd3e8e07a5229fe5975/WG2_Data_Report_Stage%204a_for%20open%20consultation.docx)
  [WG5 report](https://github.com/pkrishnakishore/pkrishnakishore.github.io/blob/eb9508432ad3e84b937bf87dd09b6dd090e03cfb/ESIC/WG5_Capacity_Report%204b_for%20open%20consultation.docx)
  [WG3 report](https://github.com/pkrishnakishore/pkrishnakishore.github.io/blob/eb9508432ad3e84b937bf87dd09b6dd090e03cfb/ESIC/WG3_AI_Report%204b%20Report_For%20Open%20Consultation.docx)
  [WG4 report](https://github.com/pkrishnakishore/pkrishnakishore.github.io/blob/eb9508432ad3e84b937bf87dd09b6dd090e03cfb/ESIC/WG4_Methods_Report%204b_for%20open%20consultation.docx)
  [18F team charter](https://github.com/18F/handbook/blob/c220f93896b39e9e4ab0f486a1d5bf346ac06e3e/downloads/TEMPLATE_Team_charter.docx).
- Next: Match shared-border precedence (the wider edge wins). Check autofit and
  percentage table widths against the page width. Verify the team charter's 41.62 pt row against
  the new minimum height. Start anchored drawing coverage with a behind-text `wp:anchor` rectangle
  carrying `wps:txbx/w:txbxContent`. Honor its position, extent, fill opacity and text insets. Select one `mc:AlternateContent`
  branch so the four names appear once and the title keeps its normal text flow. Identify
  unsupported shapes, charts and embedded objects at their authored locations.
- Done when: supported tables retain row/cell order, spans, widths, alignment and paint, including
  the last row and column regions of their style. Shared edges follow border precedence. Supported
  inline and anchored drawings remain at their authored text locations, and unsupported structures
  have a visible local notice. Both report covers show a single translucent rectangle behind
  the title, all four organization names once and no omission notice for that rectangle.
- Related: app.scope.viewers.009

### app.scope.docx.005 — Inspect tracked DOCX changes beside the reading projection

- Evidence: `Docx.Reader` models classic comment references and renders `w:t`, but has no explicit
  projection for `w:ins`, `w:del`, `w:moveFrom` or `w:moveTo`. [LibreOffice Writer](https://help.libreoffice.org/latest/en-US/text/shared/guide/redlining.html)
  can display saved changes and their authors for review.
- Next: distinguish insertion, deletion and move containers, preserve their author and source
  ranges, and define the default current-text reading projection.
- Done when: the current text and an opt-in change list show the appropriate saved content,
  entries reveal their ranges across paragraphs and tables, and inspecting a change leaves all
  document parts intact.
- Related: app.scope.docx.003

### app.scope.docx.006 — Preserve cached DOCX field results and content-control boundaries

- Evidence: header/footer rendering recognizes page-number field instructions. The body reader
  has no corresponding field model or content-control inspection. [LibreOffice Writer fields](https://help.libreoffice.org/latest/en-US/text/swriter/guide/fields.html)
  identify dynamic placeholders such as dates and page counts.
- Next: load saved results and boundaries for simple and complex fields and common content
  controls. Use a Word-authored table of contents, cross-reference and a disconnected linked field.
- Done when: cached values remain readable, supported internal cross-references target their
  bookmarks, absent or unsupported values are explicit and field instructions remain inert.
- Related: app.scope.docx.001, app.scope.docx.004

### app.scope.docx.008 — Honor right-to-left visual order in Word tables

- Evidence: the published Hebrew index of Knesset document templates marks its first table with
  `w:bidiVisual="1"`. Writer puts the first stored column, the template codes, at the right
  edge. Scope puts the same column at the left edge. The code `01-01` makes the column position
  visible in both readers.
  [Template index and guide](https://github.com/Zikithezikit/knesset-documents-templates/blob/bd7d20a802d2e2064c6cc1340ecf6c545bef39e9/%D7%AA%D7%91%D7%A0%D7%99%D7%95%D7%AA%20%D7%9E%D7%A1%D7%9E%D7%9B%D7%99%20%D7%94%D7%9B%D7%A0%D7%A1%D7%AA%20%E2%80%93%20%D7%94%D7%9B%D7%A0%D7%A1%D7%AA%20%D7%94-26/00%20%D7%90%D7%99%D7%A0%D7%93%D7%A7%D7%A1%20%D7%95%D7%9E%D7%93%D7%A8%D7%99%D7%9A%20%D7%9C%D7%AA%D7%91%D7%A0%D7%99%D7%95%D7%AA.docx).
- Next: retain the table-level visual direction independently of paragraph direction. Lay out
  the stored grid and its cell spans in that direction while preserving the logical cell order.
- Done when: the index keeps its code column at the right, its corresponding source column
  at the left, and the saved widths and row contents remain attached to the correct cells.
- Related: app.scope.docx.004, app.scope.viewers.009

### app.scope.docx.009 — Preserve complex-script runs in mixed DOCX paragraphs

- Evidence: rule 3 of the published Russian spelling guide contains three Arabic words in
  `w:rtl` runs with the complex-script font hint. Its minor theme identifies Arial for the
  Arabic script. Writer displays the Arabic words with joined letters and their diacritics,
  using a compatible installed fallback. Scope draws missing glyphs for all three words
  while the surrounding Russian text is readable.
  [Rules for spelling Arabisms No. 2](https://github.com/IlmanEl/Tafsir-editor/blob/65d60beedd66bb448c2892ee2f004f7ea52268da/%D0%9F%D1%80%D0%B0%D0%B2%D0%B8%D0%BB%D0%B0_%D0%BF%D1%80%D0%B0%D0%B2%D0%BE%D0%BF%D0%B8%D1%81%D0%B0%D0%BD%D0%B8%D1%8F_%D0%B0%D1%80%D0%B0%D0%B1%D0%B8%D0%B7%D0%BC%D0%BE%D0%B2_%E2%84%962.docx).
- Next: resolve the complex-script face and theme slot from `w:rFonts`, carry run direction
  and language into the reading projection, and use a script-capable fallback when needed.
- Done when: all three Arabic examples are readable right-to-left within the Russian paragraph,
  with diacritics, punctuation and logical text order preserved.
- Related: std.gui.html.007, std.truetype.012

### app.scope.docx.010 — Honor explicit left tab stops in Word body paragraphs

- Evidence: page 1 of the published TGM-HET supervision protocol uses `w:tabs` and inline
  `w:tab` runs to align five form values at the same 3,119-twip left stop. Writer places all
  five values 208 px from their labels at 96 DPI. Scope uses a fixed em space for ordinary
  body tabs, placing the values 47–98 px from their labels depending on label width and tab count.
  [Diploma supervision protocol](https://github.com/TGM-HET/diploma_thesis-word-template/blob/d7eb75e92780dff591268faaae0a86dd086d3fa9/templates/05_Betreuungsprotokoll.docx).
- Next: resolve explicit left stops from paragraph geometry and advance each inline tab to the
  next applicable stop using the current text position. Preserve the handling of right-dot leaders.
- Done when: the values for `Jahrgang`, `Betreuer/in`, `Ort`, `Datum` and `Zeit` share the saved
  left alignment, including the lines that advance through two stops. The document text keeps
  its logical reading and selection order.
- Related: app.scope.docx.001
