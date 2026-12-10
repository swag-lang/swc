# Swag Scope DOCX Viewer Backlog

Reading and inspecting Word documents in DOCX format.

Feature completion means closing the four DOCX outcomes below and meeting DOCX-specific corpus and
resource checks in `app.scope.viewers.009`. Whole-file search, streamed selection and per-file state
remain in the shared viewer entries `app.scope.viewers.016`, `.001` and `.003`.

### app.scope.docx.001 — DOCX pagination and section variants

- Evidence: explicit page breaks and Word's cached rendered-page markers split body paragraphs
  into page boxes, and a prepass reads the first section's page geometry before its first break.
  Right-aligned dotted tab stops render for two-tab contents rows. Simple default headers and
  footers appear inside each page box; a break in a top-level list item continues its text on the
  next page without repeating the marker, and a cached break before a numbered paragraph keeps its
  marker with the item. Numbering continues across blank paragraphs when the same `numId` resumes.
  A break inside a simple table moves to the row boundary
  and resumes the table on the next page. List continuations also work when a numbered list starts
  at a nested level without explicit ancestor items. A referenced nested list level with no
  authored definition falls back to the nearest defined level from the same numbering scheme; the
  large Internet Governance report no longer raises a document-wide style warning for one such
  reference. Section-aware first/even/default headers and
  footers now use physical page parity, paragraph alignment and direct run formatting are retained,
  and simple bottom paragraph borders preserve their width, color and spacing,
  and the reading column follows the authored page width instead of shrinking every Word page to a
  generic prose width. Page footnote numbers now sit at the start of their first paragraph and their
  paragraphs use compact spacing; reference links appear as small inline arrows with accessible
  labels, preserving more room in the authored footnote area. The 1,922
  paragraph Internet Governance report is now part of the test corpus as an integration fixture.
  header tab stops distribute text across the line, and PAGE fields respect section numeric restarts
  while NUMPAGES counts rendered page boxes. The Internet Governance report's chapter and appendix
  restarts no longer use the viewer's physical page count in the footer.
  Breaks at the start of a table row can leave that row on the preceding page; breaks inside nested
  tables and multiple breaks inside one table row still need a layout policy.
  Later section geometry is not staged; even/odd section starts, inherited header references and
  column breaks remain unsupported.
- Next: add fixtures for page breaks inside nested tables and for multiple sections with changing
  geometry, then stage all section layouts before rendering. Add inherited references, even/odd
  page starts and column breaks at their authored location.
- Done when: page breaks in body paragraphs, tables and lists begin the right page; each section's
  authored page box and break type affect the rendered surface; the right header/footer variant
  appears on the corresponding page; and unsupported section properties have focused tests and
  local notices.
- Related: app.scope.viewers.009

### app.scope.docx.002 — DOCX footnotes lose their authored placement

- Evidence: referenced footnotes render at the end of the page box containing their reference;
  explicit and cached page-break markers split the note queue even when a break occurs inside a
  paragraph or numbered list item, including references in the continuation after the break. Notes
  inside a split table follow their row boundary. Every marker opens its note and the note links back
  to each reference. Visible note numbers follow first-reference order independently from package
  IDs, including reserved separator records. Common footnote paragraph styles, alignment and run
  formatting are preserved. Repeated references to one note across pages produce one note entry
  whose return links include both markers. Section transitions flush notes with their authored
  section.
  Pages with notes reserve the
  bottom track using a growing body region; the HTML layout engine now distributes column flex
  growth through a page's minimum height. Automatic overflow to a preceding page and unsupported
  note formatting remain open; endnotes remain in their document-end section.
- Next: verify long notes move to a preceding page when the page fills; preserve endnote locations.
- Done when: supported notes appear in the authored page's footnote area, each marker opens its note
  and each note returns to its corresponding marker, and unresolved or unsupported notes have a
  visible marker.
- Related: app.scope.viewers.009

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

- Evidence: simple and nested tables, bounded inline raster images, horizontal spans, authored
  widths, vertical cell alignment and vertical merges across column spans are supported. Unmatched or
  malformed vertical merges stay visible with a simplification notice. Borders, floating drawings,
  text boxes, shapes, charts and embedded objects are not represented faithfully.
- Next: add Word-authored cases for table borders and floating drawings; identify text boxes, shapes,
  charts and embedded objects at their location instead of silently omitting them.
- Done when: supported tables retain row/cell order, spans, widths and alignment, supported inline
  and anchored drawings remain at their authored text location, and unsupported structures have a
  visible local notice.
- Related: app.scope.viewers.009
