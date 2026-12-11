# Swag Scope DOCX Viewer Backlog

Reading and inspecting Word documents in DOCX format.

DOCX-specific corpus and resource checks also live in `app.scope.viewers.009`. Whole-file search,
streamed selection and per-file state have shared viewer entries `app.scope.viewers.016`,
`app.scope.viewers.001` and `app.scope.viewers.003`.

### app.scope.docx.001 — Complete DOCX section transitions and nested-table pagination

- Evidence: functional fixtures already preserve changing section page boxes and explicit first,
  even and default header/footer selections. Simple row-boundary splits work after a break
  within the row. A break at its start can leave it on the preceding page, and nested tables and
  repeated breaks in a row lack a layout policy. Inherited header/footer links, odd/even section
  starts and multi-column sections are still simplified.
- Next: add fixtures for row-start and nested-table breaks, linked previous-section page elements,
  and odd/even and column breaks. Model their authored order before running page layout.
- Done when: the affected pages preserve section geometry, row boundaries, repeated table
  headings and the inherited header/footer variant, with a specific notice for unsupported layout.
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

### app.scope.docx.007 — Align margin-relative DOCX footer tabs

- Evidence: Scope places the page-one copyright and page number together at the left of the
  footer. Writer centers the copyright and aligns the page number to the right. The default
  footer contains separate center and right `w:ptab` stops relative to the margin.
  [Microsoft Power BI Performance Analyzer specification](https://github.com/microsoft/powerbi-desktop-samples/blob/5b70f4219e748558394ecec59ba08c8fdd05e964/Performance%20Analyzer/Power%20BI%20Performance%20Analyzer%20Export%20File%20Format.docx).
- Next: carry `w:ptab` alignment and reference box into the repeated page-element layout,
  reusing the existing dynamic page-number result.
- Done when: both footer positions match the declared margin box on the first and later pages,
  including different widths and per-section variants.
- Related: app.scope.docx.001
