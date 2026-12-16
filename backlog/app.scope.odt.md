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
  changes. In the French ministry's Base guide, notes 1 and 2 belong to cells C1 and A6 of
  `conversions_critères`. Writer keeps their numeric markers in the table and places their
  bodies below it on page 18. Scope joins each citation directly to its body within the cell
  (for example, `[Footnote: 1Si un critère…]`). At 96 dpi the A6 row measures 26 px in Writer
  and 104 px in Scope. Writer also supports displaying saved changes with attribution.
  [Base guide](https://github.com/codegouvfr/documentation-libreoffice/blob/95a4c84db7db6cd27822edbfbe54089b5359156a/Documentation/7.2/odt/libo_base_version_72-mode_d_emploi.odt)
  [Writer review guide](https://help.libreoffice.org/latest/en-US/text/shared/guide/redlining.html).
- Next: preserve note IDs, kind, citations and separate bodies, including references in table
  headers or cells. Keep the Base guide's cells to their authored marker and provide two-way
  navigation to the separate body. Preserve comment authors and anchors and add review cases
  with tracked insertions and deletions and separate original and current text projections.
- Done when: footnotes, endnotes and comments have stable markers and reference return; their
  text and authors stay inspectable; the current text and saved changes can be reviewed in place.
- Related: app.scope.docx.003, app.scope.docx.005

### app.scope.odt.003 — Preserve complex Writer tables and drawing anchors

- Evidence: Scope preserves repeated cells and rows, basic cell styles, declared table widths,
  column widths and relative column shares (`style:column-width`, `style:rel-column-width`, which
  Writer prefers when both exist), minimum and fixed row heights, repeated table-header rows as a
  `thead` group, column wrappers and horizontal offsets. It keeps bounded horizontal and vertical
  merges and omits covered cells from the reading flow, and it projects paragraph-anchored text
  boxes and pictures as floated or centered blocks. A generated table and frame comparison with
  LibreOffice 24.2 matches those cases. Scope's reading flow has no page breaks and the generic
  HTML print slicer does not repeat a `thead` on a later page, so repeated headers are only
  correct on the first page. A frame with `style:wrap="run-through"` is shown as a block, not over
  the text, and Writer drops the columns of a `table:table-column-group` that nests
  `table:table-header-columns`, which Scope still shows. In the Extensions guide, the support
  title centers across its two columns, and the Draw guide uses a six-row merge for its map
  explanation. Scope reads simple embedded MathML with indices and exponents when the cached
  preview is unavailable, including sulfate in the Math guide's introduction. Writer also renders
  the fraction with a radical and the matrix in that example. Other embedded objects and parts of
  the Draw guide's vector illustration remain unavailable. In `conversions_critères` on page 18 of
  the Base guide, Writer paints A6's black text highlight with a light foreground. Scope paints it
  with a dark foreground. Writer shows the authored `#B2B2B2` fill in the blank A7-style cells
  below. Scope draws black bars over that fill where the empty paragraphs have a black text
  highlight.
  [Extensions guide](https://github.com/codegouvfr/documentation-libreoffice/blob/95a4c84db7db6cd27822edbfbe54089b5359156a/Documentation/6.3/libo_extensions_6.3.odt)
  [Draw guide](https://github.com/codegouvfr/documentation-libreoffice/blob/95a4c84db7db6cd27822edbfbe54089b5359156a/Documentation/7.2/odt/libo_draw_version_7.2.odt)
  [Math guide](https://github.com/codegouvfr/documentation-libreoffice/blob/95a4c84db7db6cd27822edbfbe54089b5359156a/Documentation/7.2/odt/libo_math_ecrire_une_formule_7.2.odt)
  [Base guide](https://github.com/codegouvfr/documentation-libreoffice/blob/95a4c84db7db6cd27822edbfbe54089b5359156a/Documentation/7.2/odt/libo_base_version_72-mode_d_emploi.odt).
- Next: repeat header rows where the print layout splits a table, and place run-through frames
  over their text with the authored offsets. Compare rendered fractions, radicals and matrices
  with the introductory Math guide examples. Keep paragraph text highlights separate from
  cell fills and use a readable automatic foreground over the authored highlight. Cover
  repeat-and-merge combinations that exceed 64 slots.
- Done when: cell geometry, repeated headings on every printed page and drawing bounds follow the
  source, nested content stays in reading order and unsupported objects receive an explicit local
  marker. The Base guide's A6 label stays legible on its black highlight and adjacent blank
  A7-style cells retain the gray fill without painting a highlight where there is no text.
- Related: app.scope.odg.001, app.scope.viewers.009

### app.scope.odt.004 — Preserve master-page columns and authored column breaks

- Evidence: the French ministry's Calc 7.2 quick reference declares three equal columns in
  its landscape master-page layout. Writer shows “Découvrir l’écran de Calc”, “Trier et
  filtrer les données” and “Afficher la liste de fonctions” across the top of page 1. Scope
  shows the same three headings at nearly the same horizontal position down a single flow.
  [Calc 7.2 quick reference](https://github.com/codegouvfr/documentation-libreoffice/blob/95a4c84db7db6cd27822edbfbe54089b5359156a/Memento/7.2/libo_calc_memento_7.2.odt).
- Next: read column count, gaps and relative widths from the active master-page layout. Apply
  explicit paragraph column breaks, including the anchors that introduce the second and third
  columns in the quick reference.
- Done when: the first landscape page shows all three headings and their corresponding text
  in their authored columns, with reading order preserved from one column to the next.
- Related: app.scope.odt.001, app.scope.odt.003, app.scope.viewers.009

### app.scope.odt.005 — Keep page-anchored text frames on their authored page

- Evidence: Scope places a page-anchored frame above the paragraph that starts its page, counting
  explicit page breaks, Writer's saved soft page breaks and column breaks against the first
  page layout's column count, and keeps a frame whose page it never reaches after the text. The
  French ministry's Base 7.2 quick reference stores the “Objet « Requêtes »” text frame near
  the start of the package body, with `text:anchor-type="page"`, `text:anchor-page-number="2"`
  and an offset in the second of three landscape columns. Writer places it above the queries
  instructions at the top of the second column of page 2. That column starts where the text
  overflows the first one, and the file records neither that overflow nor a column break there,
  so Scope puts the title above the third column's first paragraph, the only column break it
  counts on page 2, after the page 2 text.
  [Base 7.2 quick reference](https://github.com/codegouvfr/documentation-libreoffice/blob/95a4c84db7db6cd27822edbfbe54089b5359156a/Memento/7.2/libo_base_memento_7.2.odt).
- Next: derive the column where text overflows from the laid-out column heights, so that a frame
  anchored to a column the file never breaks into lands above that column's first paragraph. This
  needs the master-page columns and breaks of app.scope.odt.004. Count master-page changes
  between paragraphs as page breaks.
- Done when: the queries title appears once, at its authored position above the page 2
  instructions, and the opening page begins with its own content.
- Related: app.scope.odt.001, app.scope.odt.003, app.scope.odt.004
