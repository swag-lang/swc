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
  alignment, plain cell fills and solid borders from direct properties or unconditional table styles.
  The ESIC reports use an inherited `TableGrid` in WG1 and directly colored borders in WG2. Wide
  table fitting, competing shared edges, patterned shading, floating drawings, text boxes, shapes,
  charts and embedded objects still differ from Writer. On page 3 of the WG5 report, the cost table
  stores explicit horizontal band qualifiers on six rows. Scope applies their saved `#C1E4F5`
  table-style fill. Inferred banding and the remaining conditional style effects are still open.
  On page 1 of the WG3 and WG4 reports, Writer shows a translucent anchored rectangle behind the
  title with four organization names. Scope shows two image notices and omits the fill and names in
  both reports. Each rectangle is authored as DrawingML with a VML fallback for the same object.
  The 18F team charter’s final row in the “Our roles” table stores a 41.62 pt minimum height.
  At 96 dpi, that row measures 75 px in Writer and 36 px in Scope, below the 55.49 px minimum
  in the file. The reader currently sizes the row from content alone.
  [WG1 report](https://github.com/pkrishnakishore/pkrishnakishore.github.io/blob/8785c97825eba0b88cee4dd3e8e07a5229fe5975/WG1_Demand_Report%204a_for%20open%20consultation.docx)
  [WG2 report](https://github.com/pkrishnakishore/pkrishnakishore.github.io/blob/8785c97825eba0b88cee4dd3e8e07a5229fe5975/WG2_Data_Report_Stage%204a_for%20open%20consultation.docx)
  [WG5 report](https://github.com/pkrishnakishore/pkrishnakishore.github.io/blob/eb9508432ad3e84b937bf87dd09b6dd090e03cfb/ESIC/WG5_Capacity_Report%204b_for%20open%20consultation.docx)
  [WG3 report](https://github.com/pkrishnakishore/pkrishnakishore.github.io/blob/eb9508432ad3e84b937bf87dd09b6dd090e03cfb/ESIC/WG3_AI_Report%204b%20Report_For%20Open%20Consultation.docx)
  [WG4 report](https://github.com/pkrishnakishore/pkrishnakishore.github.io/blob/eb9508432ad3e84b937bf87dd09b6dd090e03cfb/ESIC/WG4_Methods_Report%204b_for%20open%20consultation.docx)
  [18F team charter](https://github.com/18F/handbook/blob/c220f93896b39e9e4ab0f486a1d5bf346ac06e3e/downloads/TEMPLATE_Team_charter.docx).
- Next: infer conditions for tables that omit row qualifiers and match shared-border precedence,
  conditional typography and vertical bands. Compare fitted wide tables. Apply bounded
  `w:trHeight` minimums, including the team charter’s fractional twip value. Start anchored drawing
  coverage with a behind-text `wp:anchor` rectangle carrying `wps:txbx/w:txbxContent`.
  Honor its position, extent, fill opacity and text insets. Select one `mc:AlternateContent`
  branch so the four names appear once and the title keeps its normal text flow. Identify
  unsupported shapes, charts and embedded objects at their authored locations.
- Done when: supported tables retain row/cell order, spans, widths, alignment and paint. A row
  with an authored minimum is at least that high and can still grow with its content. Supported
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
