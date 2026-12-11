# Swag Scope ODT Viewer Backlog

Reading and inspecting OpenDocument text documents.

### app.scope.odt.001 — Render authored ODT page styles and section transitions

- Evidence: the reader uses the first declared page width and margins for a continuous reading
  surface. Page heights, section layout changes and repeated headers/footers remain unsupported.
  [LibreOffice Writer Guide](https://books.libreoffice.org/en/WG75/WG75-WriterGuide.pdf).
- Next: use a Writer document with cover, body, landscape section and distinct first/left/right
  headers to resolve authored master pages and transitions in order.
- Done when: supported page dimensions, breaks, running text and field labels follow their
  declared styles and whole-document reading and printing preserve the proper order.
- Related: app.scope.viewers.002, app.scope.viewers.009

### app.scope.odt.002 — Connect ODT notes, comments and revisions to source ranges

- Evidence: `Odt.Reader` flattens bounded note and comment text into labels and skips tracked
  changes. [LibreOffice's review guide](https://help.libreoffice.org/latest/en-US/text/shared/guide/redlining.html)
  documents displaying saved changes with attribution.
- Next: preserve note kind, comment author and anchors, then add a review fixture with
  insertions/deletions and separately distinguish original and current text projections.
- Done when: footnotes, endnotes and comments have stable markers and reference return; their
  text and authors stay inspectable; the current text and saved changes can be reviewed in place.
- Related: app.scope.docx.003, app.scope.docx.005

### app.scope.odt.003 — Preserve complex Writer tables and drawing anchors

- Evidence: repeated cells/rows, basic cell styles and bounded raster images are represented.
  The reader flags column/row spans as simplified and omits embedded objects.
- Next: compare a Writer fixture with spanning cells, repeated headings, paragraph-anchored
  floating shapes and wrapping text. Preserve authored spans first, then map drawing anchors.
- Done when: cells, repeated headings and drawing bounds follow the source, nested content
  stays in reading order and unsupported objects receive an explicit local marker.
- Related: app.scope.odg.001, app.scope.viewers.009
