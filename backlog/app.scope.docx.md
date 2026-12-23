# Swag Scope DOCX Viewer Backlog

Reading and inspecting Word documents in DOCX format.

Reference product: [Word Read Mode](https://support.microsoft.com/en-gb/word/read-documents-in-word). It is feature evidence for this viewer, not a code or runtime dependency.

DOCX-specific corpus and resource checks also live in `app.scope.viewers.009`. Shared per-file state
lives in `app.scope.viewers.003`.

### app.scope.docx.001 — Complete DOCX section transitions and nested-table pagination

- Evidence: Scope preserves changing section page boxes and linked first, even and default
  headers and footers. The ESIC Working Group 1 landscape appendix retains its unnumbered funding
  footer, matching Writer. Scope reopens a top-level table with its introductory header rows
  and assigns the notes to the page that holds their reference row. A break inside a nested
  table, or several breaks inside one row, still moves the page boundary to the end of the
  containing row. Writer ignored the cached marker and explicit paragraph or run page breaks
  in an otherwise short generated table. An odd/even section start inserts an undecorated
  sheet of the incoming size only when the physical pages need it, including an opening even-page
  section. `NUMPAGES` includes the sheet, `PAGE` can still restart, and the first body page
  keeps its authored first-page header and footer. Writer 26.8 agrees on the inserted page and
  number fields in generated probes. Between Letter and 10 × 12-inch sections in either
  direction, Writer gives the inserted sheet the incoming paper size. It selects the running
  header and footer on some first pages after an insert. Parity follows Scope's projected pages,
  including authored run breaks and paragraph page-before settings. Continuous sections can
  occupy separate boxes, and pages emitted before a later section's trailing properties can use
  the preceding geometry.
  Multi-column sections remain simplified.
  [Published report](https://github.com/pkrishnakishore/pkrishnakishore.github.io/blob/8785c97825eba0b88cee4dd3e8e07a5229fe5975/WG1_Demand_Report%204a_for%20open%20consultation.docx).
- Next: read the geometry of later sections before emitting their hard-break pages. Compare actual
  nested-table page splits in Word-authored files before modeling intra-row pagination.
  Add fixtures for column breaks.
- Done when: the affected pages preserve section geometry and the supported nested breaks,
  with a specific notice for unsupported layout.
- Related: app.scope.viewers.009

### app.scope.docx.002 — Match DOCX footnote placement across section changes

- Evidence: measured note fragments carry across authored run and paragraph page breaks in
  the same layout. Following body and a continued note share a page when both fit. Later
  notes remain behind the continuation, and the original note and return anchors survive.
  At a section boundary, or when the available page geometry changes, Scope still finishes
  the continuation separately before advancing the body. In the 220-word probe, Scope now
  places the body after the authored break on page 2 with note words 43–86 and finishes the two
  notes on page 5. Writer 26.8 places that body on page 3 and finishes the notes on page 6.
- Next: compare a document with a continued note at a change of page width or section
  margins in Word and Writer. Measure the continuation again at the new width before
  placing it alongside the next section's body.
- Done when: a continued note uses the appropriate section geometry, and its body, anchors
  and continuation rule follow the measured reference.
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
  percentage), `w:tblInd` and, for an auto width, the saved `w:tblGrid`. Writer lays a table out on
  its saved grid whatever the cells prefer (generated probes: percentage `w:tcW` over equal grid
  columns, a fixed layout whose cells disagree with the grid, autofit auto cells, dxa cells that
  differ from the grid), scaling the grid to a `w:tblW` that differs from its sum. Scope sizes each
  cell from the grid columns it spans, scaled the same way, and falls back to the cell's `w:tcW`
  only where the grid does not cover it, so the last column ends on the table's right border as in
  Writer. Cell padding follows `w:tcMar`, else `w:tblCellMar` from the table or its style, else
  Writer's 108 twips left and right and nothing above and below. A cell
  border on the table's outer edge replaces the table border there, a `double` border beats a
  `single` one of any width, `dashed` and `dotted` borders lose to a `single` one, a `nil` cell
  edge gives way to the border its neighbour declares or inherits from the table, and the left
  edge of a vertically merged cell shows no border that neither cell declares. Scope draws
  `double`, `dashed` and `dotted` borders on the HTML canvas. A percentage `w:tblW` of a table in the
  first section is a share of that section's text width, so its grid is scaled to it, and a table
  without a grid shares its width equally between the columns of each row whatever its percentage
  `w:tcW` says (a table without a width takes the text width), as Writer does. Every cell of a row
  takes the largest top margin that one of its cells declares in `w:tcMar`, so the texts of the row
  start at the same height (`docx/table-margins.docx`). Tables of later sections and nested tables
  still leave a percentage to the canvas. Writer moves some autofit tables left by their left
  cell margin, which Scope does not: in probes the table keeps its left edge on the text margin with
  default margins, a `w:tblCellMar` or `w:tcMar` left margin, a `w:tblW` of 6000 or 9360 twips or a
  fixed layout, but moves 7.2 px left with a `w:tcMar` of 300 twips above and 200 below on the first
  cell only, with a `w:tblW` of 9360 twips whose cells (2000 and 7360 twips) differ from the grid, and
  with `w:tblW` 9360 together with an explicit `w:tblInd` of 0. The rule that picks them is not
  known.
  Striped and crossed `w:shd` patterns are painted as a
  half-coverage blend and disclosed; LibreOffice shows horizontal stripes closer to a 35 percent mix. Floating drawings,
  text boxes, shapes, charts and embedded objects still differ from Writer. A probe with a
  behind-text `wp:anchor` rectangle (25 percent `#4472C4`, two text-box paragraphs, text insets) has
  LibreOffice drawing the translucent rectangle at the paragraph origin, with both names over the
  normal body text flow.
  On page 1 of the WG3 and WG4 reports, Writer shows a translucent anchored rectangle behind the
  title with four organization names, authored as DrawingML in an `mc:Choice` that requires `wps`
  (page-relative left alignment, a paragraph-relative offset of -175895 EMU, 50 percent `#FF0000`,
  a table in `w:txbxContent` indented by `w:tblInd`), with a VML `mc:Fallback`. Scope reads the
  `wps` choice: an anchored `rect` becomes an absolutely positioned box carrying its fill and
  opacity, outline, insets and the paragraphs of its text box (a table of the text box is read
  cell by cell at its indent, and a row of several cells is disclosed), and the VML fallback is
  skipped, so the WG3 names appear once with no omission notice. Positions follow `relativeFrom`
  page, margin and paragraph with an offset or a left, right or center alignment; other anchors
  (`column`, `character`, a bottom or center alignment of the box itself, and justified or
  distributed text inside the box) are
  approximated and disclosed. Other `wps` geometries, inline shapes, groups (`wpg`), charts and
  embedded objects keep an omission notice.
  The 18F team charter’s final row in the “Our roles” table stores a 41.62 pt minimum height as
  the fractional twips `832.3828125`, which Scope read as no height at all and now reads as a
  55.47 px minimum. At 96 dpi that row measures 75 px in Writer.
  [WG1 report](https://github.com/pkrishnakishore/pkrishnakishore.github.io/blob/8785c97825eba0b88cee4dd3e8e07a5229fe5975/WG1_Demand_Report%204a_for%20open%20consultation.docx)
  [WG2 report](https://github.com/pkrishnakishore/pkrishnakishore.github.io/blob/8785c97825eba0b88cee4dd3e8e07a5229fe5975/WG2_Data_Report_Stage%204a_for%20open%20consultation.docx)
  [WG5 report](https://github.com/pkrishnakishore/pkrishnakishore.github.io/blob/eb9508432ad3e84b937bf87dd09b6dd090e03cfb/ESIC/WG5_Capacity_Report%204b_for%20open%20consultation.docx)
  [WG3 report](https://github.com/pkrishnakishore/pkrishnakishore.github.io/blob/eb9508432ad3e84b937bf87dd09b6dd090e03cfb/ESIC/WG3_AI_Report%204b%20Report_For%20Open%20Consultation.docx)
  [WG4 report](https://github.com/pkrishnakishore/pkrishnakishore.github.io/blob/eb9508432ad3e84b937bf87dd09b6dd090e03cfb/ESIC/WG4_Methods_Report%204b_for%20open%20consultation.docx)
  [18F team charter](https://github.com/18F/handbook/blob/c220f93896b39e9e4ab0f486a1d5bf346ac06e3e/downloads/TEMPLATE_Team_charter.docx).
- Next: Find what moves the autofit tables of the probes left (`docx/table-margins.docx` M11, the
  `docx/table-width-gaps.docx` table G13 and an explicit `w:tblInd` with a text-width `w:tblW`) and
  resolve percentages in later sections. Compare the team charter's last row with Writer's 75 px. Read fractional twips in the
  other measures that Word writes (`w:tcW`). Compare the WG4 cover with Writer. Extend anchored
  drawings to inline shapes, other preset geometries, `wpg` groups, `column` and `character`
  anchors, justified and distributed text anchors, and wrapping around the shape (`wp:wrapSquare`). Identify unsupported
  charts and embedded objects at their authored locations.
- Done when: supported tables retain row/cell order, spans, widths, alignment and paint. Shared and
  outer edges follow border precedence. Supported inline and anchored drawings remain at their
  authored text locations, and unsupported structures have a visible local notice. Both report
  covers show a single translucent rectangle behind the title, all four organization names once
  and no omission notice for that rectangle.
- Related: app.scope.viewers.009

### app.scope.docx.005 — Finish tracked DOCX changes beside the reading projection

- Evidence: `Docx.Document` lists the body's `w:ins`, `w:del`, `w:moveFrom`, `w:moveTo`, paragraph-mark,
  row and property (`w:rPrChange`, `w:pPrChange`, `w:tblPrChange` and the like) revisions with author, date
  and covered text, and reads the document twice: the markup projection (the default, because LibreOffice
  24.2 shows markup in its PDF export: author-coloured underline and strike, green moves, bold attribute
  changes, tinted inserted rows, `docx/tracked-changes.docx`) and an accepted one that drops deletions,
  deleted rows and paragraphs and joins a paragraph whose mark is deleted. `scope.docx.setMarkup`,
  `nextChange`, `previousChange` and `goToChange` drive them from the lens, controls and MCP. Differences
  from Writer: no margin change bars, markers and a pilcrow in place of them, property changes are only
  numbered markers, and a toggle returns the page to its top. Revisions in headers, footers, notes and
  comments, a deleted row that anchors a vertical merge, a deleted paragraph mark in a table cell or before
  a section break, and the merge of adjacent revisions of one author are not handled.
- Next: draw change bars, keep the reading position across a toggle, read revisions of headers, footers and
  notes, and group adjacent revisions of one author and time.
- Done when: the revisions of every document part are listed and drawn, and the accepted reading matches
  Writer after Accept All on documents with merges and section breaks.
- Related: app.scope.docx.003

### app.scope.docx.006 — Preserve cached DOCX field results and content-control boundaries

- Evidence: header/footer rendering recognizes page-number field instructions. The body reader
  keeps the saved result of simple and complex fields, hides their instructions and the results of
  nested fields inside an instruction, turns the result of a `REF`, `PAGEREF` or `NOTEREF` field with
  the `\h` switch into a link to its bookmark, names a complex field that has no saved result and
  draws content controls that show a placeholder in gray, as Word does. A generated probe
  differs from LibreOffice 24.2, which recomputes `DATE`, `PAGE`, `NUMPAGES` and `PAGEREF`.
  [LibreOffice Writer fields](https://help.libreoffice.org/latest/en-US/text/swriter/guide/fields.html)
  identify dynamic placeholders such as dates and page counts.
- Next: compare a Word-authored table of contents, cross-reference and a disconnected linked field.
  Expose the content control's title, tag and kind beside its boundaries, keep links that span
  paragraphs (a table of contents is one field across many), disclose field types that need a
  value Scope does not compute, and make an unbalanced field leave later text readable.
- Done when: cached values remain readable, supported internal cross-references target their
  bookmarks, absent or unsupported values are explicit and field instructions remain inert, on
  the Word-authored documents.
- Related: app.scope.docx.001, app.scope.docx.004

### app.scope.docx.008 — Finish right-to-left Word tables and paragraphs

- Evidence: the published Hebrew index of Knesset document templates marks its first table with
  `w:bidiVisual="1"`. Writer puts the first stored column, the template codes, at the right
  edge. The code `01-01` makes the column position visible.
  [Template index and guide](https://github.com/Zikithezikit/knesset-documents-templates/blob/bd7d20a802d2e2064c6cc1340ecf6c545bef39e9/%D7%AA%D7%91%D7%A0%D7%99%D7%95%D7%AA%20%D7%9E%D7%A1%D7%9E%D7%9B%D7%99%20%D7%94%D7%9B%D7%A0%D7%A1%D7%AA%20%E2%80%93%20%D7%94%D7%9B%D7%A0%D7%A1%D7%AA%20%D7%94-26/00%20%D7%90%D7%99%D7%A0%D7%93%D7%A7%D7%A1%20%D7%95%D7%9E%D7%93%D7%A8%D7%99%D7%9A%20%D7%9C%D7%AA%D7%91%D7%A0%D7%99%D7%95%D7%AA.docx).
  Scope reverses the cells of every row of a table that declares `w:bidiVisual` directly, once
  the table is complete, and swaps the left and right borders and padding of each cell. The widths,
  fills, spans and vertical merges stay with their cells and a generated probe matches
  LibreOffice 24.2. A paragraph with `w:bidi` starts at the right edge: its `left` and `right`
  alignments change places and an indent from the start is a margin on the right. The HTML
  engine has no `direction` for tables or lines, so the first-line indent, the tab stops and the
  numbering marker of such a paragraph, a `w:bidiVisual` that only a table style declares, the
  table indent from the right edge and the cell spacing keep their left-to-right geometry, and
  Hebrew and Arabic text is still laid out in logical order (`std.gui.html.007`). The real
  index has not been compared with Writer.
- Next: compare the Knesset index with Writer. Read `w:bidiVisual` from table styles, mirror
  `w:tblInd`, `w:firstLine`, `w:hanging` and tab stops of `w:bidi` paragraphs, and place the
  numbering marker at the start side.
- Done when: the index keeps its code column at the right, its corresponding source column
  at the left, and the saved widths and row contents remain attached to the correct cells.
- Related: app.scope.docx.004, app.scope.viewers.009, std.gui.html.007

### app.scope.docx.009 — Preserve complex-script runs in mixed DOCX paragraphs

- Evidence: rule 3 of the published Russian spelling guide contains three Arabic words in
  `w:rtl` runs with the complex-script font hint. Its minor theme identifies Arial for the
  Arabic script. Writer displays the Arabic words with joined letters and their diacritics,
  using a compatible installed fallback. Scope draws missing glyphs for all three words
  while the surrounding Russian text is readable.
  [Rules for spelling Arabisms No. 2](https://github.com/IlmanEl/Tafsir-editor/blob/65d60beedd66bb448c2892ee2f004f7ea52268da/%D0%9F%D1%80%D0%B0%D0%B2%D0%B8%D0%BB%D0%B0_%D0%BF%D1%80%D0%B0%D0%B2%D0%BE%D0%BF%D0%B8%D1%81%D0%B0%D0%BD%D0%B8%D1%8F_%D0%B0%D1%80%D0%B0%D0%B1%D0%B8%D0%B7%D0%BC%D0%BE%D0%B2_%E2%84%962.docx).
  `Docx.RunFormat` reads the `w:cs` face and `w:csTheme` slot of `w:rFonts`, `w:szCs`, `w:bCs`,
  `w:iCs`, `w:rtl`, `w:cs` and `w:lang w:bidi`, and the package theme reader keeps the `a:cs` slot and
  the `a:font` entry of each script. The characters of a complex script (Hebrew, Arabic, Syriac and
  Thaana ranges and their presentation forms) take the complex-script face, size, weight and slant,
  and the Latin letters around them keep the Latin ones, as in LibreOffice 24.2, which also leaves the
  Latin letters of a `w:rtl` or `w:cs` run alone (`docx/complex-runs.docx`). A theme slot without a face
  takes the face the theme names for the script of the run's bidi language. Even with the right face the
  words would stay unreadable: the text stack neither shapes Arabic (`std.truetype.012`) nor reorders
  runs (`std.gui.html.007`), the run direction and language do not reach the HTML engine, digits
  and punctuation take the formatting of the text around them (a flagged run starts in the
  complex-script one), the header, footer and note readers do not complete a theme slot, and no
  probe has run on a machine whose bundled fonts cover Arabic.
- Next: carry run direction and language into the reading projection, use a script-capable fallback
  when the named face lacks the glyphs, and compare the real guide once Arabic shaping and run
  reordering exist.
- Done when: all three Arabic examples are readable right-to-left within the Russian paragraph,
  with diacritics, punctuation and logical text order preserved.
- Related: std.gui.html.007, std.truetype.012

### app.scope.docx.010 — Honor explicit tab stops beyond the first left stop in Word body paragraphs

- Evidence: page 1 of the published TGM-HET supervision protocol uses `w:tabs` and inline
  `w:tab` runs to align five form values at the same 3,119-twip left stop. Writer places all
  five values 208 px from their labels at 96 DPI.
  [Diploma supervision protocol](https://github.com/TGM-HET/diploma_thesis-word-template/blob/d7eb75e92780dff591268faaae0a86dd086d3fa9/templates/05_Betreuungsprotokoll.docx).
  Scope keeps each tab of a paragraph as a tab character and gives the HTML engine the paragraph's ruler
  (`-swc-tab-stops`, `-swc-tab-origin` and `tab-size`, measured from the text margin): the engine
  measures the text before the tab, so a label wider than its stop moves the value to the next stop,
  and it ends, centers or decimal-aligns the text after the tab on a right, center or decimal stop. A
  tab past the last explicit stop goes to the default grid (`w:defaultTabStop` of the settings part,
  else the 709 twips with which LibreOffice 24.2 lays out a document without one), the first tab of a
  hanging indent stops at the indent, `clear` stops remove inherited ones, and the label and the text
  after it share a baseline. Generated probes (`docx/tab-stops.docx`, `docx/tab-alignment.docx`) match
  LibreOffice 24.2 within 2 px at 96 dpi, which includes a 208 px and 400 px column pair, the 1000-twip
  grid counted from the margin past the last stop and the right, center and decimal stops. The engine
  draws the dot, hyphen and underscore leaders of any stop in the glyphs of the tab's font, aligned to the
  stop, and a bar stop as a rule on each line of its paragraph; the table-of-contents flex row is gone, so
  a dotted right stop ends at its position and not at the margin. Headings, list items (offset by the
  padding the reader gives the list), header and footer paragraphs with stops and footnotes take the same
  ruler (`docx/tab-leaders.docx`). LibreOffice 24.2 draws no rule for a bar stop and treats it as a left
  stop; Scope follows the Open XML definition. A paragraph holds at most eight stops, a bar included, the
  margin of a bidirectional paragraph is not mirrored, the header and footnote rulers use the 709-twip
  default grid whatever the settings part says, and the tabs of endnotes, comments and the margin tabs
  (`w:ptab`) of headers still advance by a fixed em space.
- Next: give endnotes, comments and the settings' default stop to every ruler, take the list
  indent from the numbering level in place of the reader's estimate, and compare the protocol with
  Writer.
- Done when: the protocol's five values share the saved left alignment on the real document,
  including the lines that advance through two stops, and tabs past the last stop land on the
  default grid. The document text keeps its logical reading and selection order.
- Related: app.scope.docx.001

### app.scope.docx.011 — Present the first page of a large DOCX before projecting the full body

- Evidence: opening validates and loads the entire `word/document.xml` part, then projects
  the document before the first page becomes available.
- Next: index body ranges and section dependencies with bounded package reads, then resolve the
  first readable page and its referenced assets on the opening worker.
- Done when: later body content and unrelated images do not delay the first page. Section
  geometry, navigation, search and print remain revision-consistent, with bounded cancellation.
- Related: app.scope.docx.001, app.scope.viewers.004, app.scope.viewers.009

### app.scope.docx.012 — Text boxes, tabs and paragraph gaps may lose DOCX structure

- Evidence: four leads from reading the source, none reproduced yet. In `docx/reader.swg`, a `w:tab`
  inside a run appears to close the run, so its later text would lose bold, color and size. A text box
  is written as a `div` inside the paragraph's `p`, which the HTML parser closes, so text after the
  box would lose its paragraph style. `bookmarkStart` and `commentRangeStart` are read only inside a
  paragraph, so an anchor placed between two paragraphs is dropped. In `docx/tablepaint.swg`,
  `scanTableShapes` counts the tables of text boxes and the reader may not, so a later table could take
  the borders and regions of another.
- Next: reproduce each lead with a small generated document compared with LibreOffice, then fix
  those that hold.
- Done when: each lead is either refuted, or fixed and held by a focused test.
- Related: app.scope.docx.003, app.scope.docx.004, app.scope.docx.010

### app.scope.docx.013 — Open macro-enabled documents and Word templates

- Evidence: the Word reader claims `.docx` only, so `.docm`, `.dotx` and `.dotm` files, which share its
  package structure, do not open as a document. The presentation reader already opens `.pptm` with
  its VBA part inert.
- Next: claim the three suffixes, and add a macro-enabled fixture whose `vbaProject.bin` stays unread.
- Done when: each form opens in the Word reader and in Explorer previews as an equivalent `.docx`
  does, and no macro, link or template action runs.
- Related: app.scope.xlsx.032

### app.scope.docx.014 — Match the finer layout of Word equations

- Evidence: every Office Math object keeps its structure, and the structures of a 12-formula LibreOffice
  export match its PDF. No formula has been compared with Word itself. Equation arrays align left
  rather than on each `&` mark, wide accents do not stretch, horizontal braces are drawn as square
  brackets, and tall delimiters and radical signs are enlarged glyphs, all without a notice. Script
  and Fraktur letters and the strikes of a bordered box are not drawn and raise the notice.
- Next: compare a document saved by Word with its own rendering, then align arrays on their marks and
  stretch accents, braces and delimiters.
- Done when: the compared formulas keep Word's alignment and spans, and what is approximated is named.
- Related: app.scope.xlsx.021, app.scope.odt.003
