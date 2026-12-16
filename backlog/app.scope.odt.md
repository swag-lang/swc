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
  column widths from `style:column-width` (repeated definitions included), minimum row heights from
  `style:min-row-height` and horizontal offsets. It keeps bounded horizontal and vertical merges and
  omits covered cells from the reading flow. A generated table compared with LibreOffice 24.2 shows
  2, 6 and 4 cm columns and a 1.5 cm row; when the table width differs from the column sum,
  Writer scales the columns to the table width (three 2 cm columns stretch across a 12 cm table).
  Relative column widths (`style:rel-column-width`), exact row heights that clip, and repeated
  table-header rows are not applied. In the Extensions guide, the support title centers across its two columns,
  and the Draw guide uses a six-row merge for its map explanation. The licence table in the
  general guide keeps its thin rules within the reading column and the conditions table retains
  its 1.386 cm indent. Scope reads simple embedded MathML with indices and exponents when the
  cached preview is unavailable, including sulfate in the Math guide’s introduction. Writer also
  renders the fraction with a radical and the matrix in that example. Other embedded objects and
  parts of the Draw guide’s vector illustration remain unavailable. In `conversions_critères`
  on page 18 of the Base guide, Writer paints A6's black text highlight with a light foreground.
  Scope paints it with a dark foreground. Writer shows the authored `#B2B2B2` fill in the blank
  A7-style cells below. Scope draws black bars over that fill where the empty paragraphs have a
  black text highlight.
  [Extensions guide](https://github.com/codegouvfr/documentation-libreoffice/blob/95a4c84db7db6cd27822edbfbe54089b5359156a/Documentation/6.3/libo_extensions_6.3.odt)
  [Draw guide](https://github.com/codegouvfr/documentation-libreoffice/blob/95a4c84db7db6cd27822edbfbe54089b5359156a/Documentation/7.2/odt/libo_draw_version_7.2.odt)
  [General guide](https://github.com/codegouvfr/documentation-libreoffice/blob/95a4c84db7db6cd27822edbfbe54089b5359156a/Documentation/4.0/libo_general_presentation_generale_v4.odt)
  [Math guide](https://github.com/codegouvfr/documentation-libreoffice/blob/95a4c84db7db6cd27822edbfbe54089b5359156a/Documentation/7.2/odt/libo_math_ecrire_une_formule_7.2.odt)
  [Base guide](https://github.com/codegouvfr/documentation-libreoffice/blob/95a4c84db7db6cd27822edbfbe54089b5359156a/Documentation/7.2/odt/libo_base_version_72-mode_d_emploi.odt).
- Next: cover repeat-and-merge combinations, repeated headings, relative column widths, column
  groups and paragraph-anchored shapes with wrapping text. Compare rendered fractions, radicals and matrices
  with the introductory Math guide examples. Keep paragraph text highlights separate from
  cell fills and use a readable automatic foreground over the authored highlight.
- Done when: cell geometry, repeated headings and drawing bounds follow the source, nested content
  stays in reading order and unsupported objects receive an explicit local marker. The Base guide's
  A6 label stays legible on its black highlight and adjacent blank A7-style cells retain the gray
  fill without painting a highlight where there is no text.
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

- Evidence: the French ministry's Base 7.2 quick reference stores the “Objet « Requêtes »”
  text frame near the start of the package body, with `text:anchor-type="page"` and
  `text:anchor-page-number="2"`. Writer places it immediately above the queries section on
  page 2. Scope shows the title before the opening section and leaves the later query
  instructions without their title.
  [Base 7.2 quick reference](https://github.com/codegouvfr/documentation-libreoffice/blob/95a4c84db7db6cd27822edbfbe54089b5359156a/Memento/7.2/libo_base_memento_7.2.odt).
- Next: retain the page number, offsets, extent and content of simple page-anchored frames
  and resolve their placement during page layout. Keep their content available when the
  target page cannot be resolved.
- Done when: the queries title appears once, at its authored position above the page 2
  instructions, and the opening page begins with its own content.
- Related: app.scope.odt.001, app.scope.odt.003, app.scope.odt.004
