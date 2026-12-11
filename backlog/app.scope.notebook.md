# Swag Scope Notebook Viewer Backlog

The read-only reader for Jupyter notebooks and their stored outputs.

### app.scope.notebook.001 — Search and navigate notebook cells and outputs independently

- Evidence: the reader creates one Markdown document from the parsed notebook. Its outline
  addresses rendered headings, and each cell source and output is truncated at 64 KiB for
  rendering. The parser caps complete input at 16 MiB. There is no cell/output search or
  independently collapsible source and output area.
- Next: give each cell and output a stable address, preferring valid authored cell IDs, and
  connect a bounded source/output search to those addresses.
- Done when: readers can reveal a hit by cell and output, collapse or expand those regions,
  restore the selected cell and see when unrendered or unindexed bytes remain. Raw and future
  cell kinds retain an inert source view.
- Related: app.scope.json.001, app.scope.viewers.003, app.scope.viewers.016

### app.scope.notebook.002 — Inspect notebook metadata and stored MIME alternatives

- Evidence: `Document` keeps the major format version and selected kernel/language fields.
  `MimeData` retains only `text/plain`; the generated reader emits a generic rich-output omission
  even for a `display_data` or `execute_result` containing only plain text. The
  [Jupyter notebook format](https://nbformat.readthedocs.io/en/latest/format_description.html)
  defines minor versions, cell IDs, custom metadata, per-output MIME bundles and attachments.
- Next: retain bounded notebook/cell/output metadata and the names of each stored MIME member.
  Add a read-only inspector and exact omission labels before supporting new renderers.
- Done when: each stored output names its available representations and selected fallback,
  supported metadata and cell IDs have a source address, and widget state and unrecognized fields
  can be inspected as inert data within documented budgets.
- Related: app.scope.notebook.001

### app.scope.notebook.003 — Render bounded notebook images, Markdown attachments and tables offline

- Evidence: `markdownSafe` neutralizes authored links and images. Stored outputs render as plain
  text and error traces only. [Jupyter nbconvert](https://nbconvert.readthedocs.io/en/latest/usage.html#html)
  offers a static HTML view with embedded images; the notebook format gives Markdown attachments
  cell-local names independent of disk paths.
- Next: decode cell-local PNG/JPEG attachments and matching saved MIME alternatives through
  the shared image path, then add a passive table representation for a supported stored bundle.
- Done when: safe attached images and tables remain readable offline and preserve cell/output
  order, missing or rejected alternatives receive an explicit notice, and raw HTML, active SVG,
  widgets and code stay inert.
- Related: app.scope.notebook.002, app.scope.markdown.003, app.scope.viewers.011
