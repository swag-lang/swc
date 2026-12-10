# Swag Scope DOCX Viewer Backlog

Reading and inspecting Word documents in DOCX format.

Feature completion means closing the four DOCX outcomes below and meeting DOCX-specific corpus and
resource checks in `app.scope.viewers.009`. Whole-file search, streamed selection and per-file state
remain in the shared viewer entries `app.scope.viewers.016`, `.001` and `.003`.

### app.scope.docx.001 — Finish DOCX section breaks and nested table pagination

- Evidence: a break at the start of a table row can leave it on the preceding page. Nested tables
  and multiple breaks in one row lack a layout policy. Later section geometry, inherited header
  references, even/odd section starts, and column breaks are still unsupported.
- Next: add fixtures for nested tables and multiple breaks in a single row. Stage later section
  layouts before rendering, then add inherited header references, even/odd starts, and column breaks.
- Done when: authored row boundaries, section page boxes and break types, and inherited header and
  footer variants are reproduced, with local notices for unsupported section properties.
- Related: app.scope.viewers.009

### app.scope.docx.002 — Handle DOCX footnote overflow and remaining formatting

- Evidence: page boxes reserve a bottom track for notes, but automatic overflow to a preceding
  page and unsupported note formatting remain open. Endnotes stay in their document-end section.
- Next: test a long note on a full page, then add cases for unsupported note formatting.
- Done when: overflowing notes move to the authored location, marker links still return to the
  corresponding references, and unsupported formatting has a local notice.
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
