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
  The reader can show bounded saved rasters and flat tables and distinguishes omitted
  representations from plain-only bundles. The notice for a mixed or rich bundle still gives no
  list of MIME types.
  [Jupyter notebook format](https://nbformat.readthedocs.io/en/latest/format_description.html)
  defines minor versions, cell IDs, custom metadata, per-output MIME bundles and attachments.
- Next: retain bounded notebook/cell/output metadata and the names of each stored MIME member.
  Add a read-only inspector and exact omission labels before supporting new renderers.
- Done when: each stored output names its available representations and selected fallback,
  supported metadata and cell IDs have a source address, and widget state and unrecognized fields
  can be inspected as inert data within documented budgets.
- Related: app.scope.notebook.001

### app.scope.notebook.003 — Render notebook Markdown attachments and complex stored tables offline

- Evidence: Scope and the static nbconvert export display the same saved sinusoid from the
  published *Python Data Science Handbook* notebook. In its concatenation chapter, both
  readers preserve the single table's index, A–C columns and three data rows. Scope uses a
  plain-text fallback for combined tables, merged cells and other unsupported HTML.
  Markdown attachments still use inert text.
  [Line plots](https://github.com/jakevdp/PythonDataScienceHandbook/blob/d66231454ef753818dc9213c9b5942e067266966/notebooks/04.01-Simple-Line-Plots.ipynb) ·
  [Concatenation notebook](https://github.com/jakevdp/PythonDataScienceHandbook/blob/d66231454ef753818dc9213c9b5942e067266966/notebooks/03.06-Concat-And-Append.ipynb).
- Next: extend the shared raster path to cell-local PNG/JPEG attachments and preserve table
  captions, header groups, spans and multiple labelled tables in a single stored bundle.
- Done when: safe attached images and tables remain readable offline and preserve cell/output
  order, missing or rejected alternatives receive an explicit notice, and raw HTML, active SVG,
  widgets and code stay inert.
- Related: app.scope.notebook.002, app.scope.markdown.003, app.scope.viewers.011

### app.scope.notebook.004 — Preserve passive prose markup and exact code examples

- Evidence: Jupyter's toolbar examples use button/icon pairs for Run, Stop and Restart. The
  static nbconvert export also handles other inline emphasis and controls. Scope substitutes
  labels for the known toolbar pairs and escapes other HTML-like source as text. The same
  escapes place entity spellings inside literal Markdown code.
  [Running Code notebook](https://github.com/jupyter/notebook/blob/1992b5c1f41f00c188bd306ad97a88ad87ee605d/docs/source/examples/Notebook/Running%20Code.ipynb).
- Next: preserve a small set of additional prose marks and authored control labels, and keep
  exact literal Markdown code through a rendering path that disables HTML and resource actions.
- Done when: supported inline markup has a readable inert equivalent, unknown markup remains
  readable in context, and literal code preserves its original characters.
- Related: app.scope.notebook.003
