# Swag Scope ODT Viewer Backlog

Reading and inspecting OpenDocument text documents.

### app.scope.odt.001 — Render authored ODT page styles and section transitions

- Evidence: the reader uses the first declared page width and margins for a continuous reading
  surface. Page heights, section layout changes and repeated headers/footers remain unsupported.
  Scope shows the completed illustrated cover and the opening reader note in one flow.
  Writer places them on separate pages. [French ministry LibreOffice guide](https://github.com/codegouvfr/documentation-libreoffice/blob/95a4c84db7db6cd27822edbfbe54089b5359156a/Documentation/4.0/libo_general_presentation_generale_v4.odt).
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
  The thin rules in the ministry guide’s licence table stay inside Scope's reading column,
  as they do within Writer's page body. Scope applies declared table widths and horizontal
  offsets. In the same guide, the conditions table below the licence is indented by its
  declared 1.386 cm margin. The reader flags column/row spans as simplified and omits
  embedded objects.
  [Source guide](https://github.com/codegouvfr/documentation-libreoffice/blob/95a4c84db7db6cd27822edbfbe54089b5359156a/Documentation/4.0/libo_general_presentation_generale_v4.odt).
- Next: add cases for spanning cells, repeated headings, inherited columns and
  paragraph-anchored shapes with wrapping text.
- Done when: cells, repeated headings and drawing bounds follow the source, nested content
  stays in reading order and unsupported objects receive an explicit local marker.
- Related: app.scope.odg.001, app.scope.viewers.009
