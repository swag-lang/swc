# Swag Scope Table Viewer Backlog

This backlog covers the read-only table viewer for delimited text and planned support for
fixed-width records. Spreadsheet document viewers have separate
[XLSX](app.scope.xlsx.md) and [ODS](app.scope.ods.md) backlogs.

### app.scope.table.001 — The table viewer is bounded to 32 MiB

- Evidence: the table viewer detects comma, semicolon, tab or pipe separators, understands quoted
  fields and embedded line breaks, keeps its header visible, and virtualizes the GUI rows. It reads
  at most 32 MiB (`FileLimit`) because the parsed source rows are still resident; the streamed
  basic-text viewer remains selectable for a larger file instead of the table exhausting memory.
- Next: stream source rows through a bounded window that resumes quoting state across chunk
  boundaries, and update the row count as the file is indexed. Use a CSV above 32 MiB with a
  multiline quoted field to verify opening, counting and navigation without retaining all rows.
- Done when: source rows are themselves streamed through a bounded window and the row count is
  updated as the file is indexed, without weakening quoting across chunk boundaries.

### app.scope.table.002 — Most table import decisions cannot be corrected

- Evidence: table detection picks comma, semicolon, tab or pipe. A lens action switches the first
  record between headings and data in the current view. On the headerless published Abalone data,
  data mode shows all 4,177 records across nine columns, matching VisiData with `--header 0`.
  Custom separators, quote/escape policy, comment rows, locale, encoding and persisted dialect
  settings remain unavailable.
  [Abalone data](https://raw.githubusercontent.com/jbrownlee/Datasets/a8229c90a131a53c58be9027e047e6a74f11a264/abalone.csv) ·
  [VisiData CSV loader](https://github.com/saulpw/visidata/blob/v3.5/visidata/loaders/csv.py)
- Next: expose the detected dialect with a live bounded preview and add the remaining overrides
  without editing the source.
- Done when: custom one-character delimiters, tab, quote/escape modes, comments, newline policy
  and encoding can be changed; detection confidence and parse warnings are visible; and the
  chosen dialect, including header presence, persists.

### app.scope.table.003 — Table columns cannot be filtered, hidden, reordered, or frozen

- Evidence: a click on a column's header sorts the rows on it through a view index over the source
  rows, ascending then descending, quantities by value and words in natural order, empty cells last
  and equal cells in file order. Every column is presented unconditionally and only one sorts at a
  time. Wide or noisy datasets cannot be reduced to the fields and records under investigation.
- Next: add column presentation state and composable value/text filters to that view index, then
  visibility, width, order, frozen leading columns, and a secondary sort.
- Done when: operations stay bounded through app.scope.table.001, source row numbers remain available,
  multi-column stable sort and composable filters can be cleared, and no operation rewrites the file.

### app.scope.table.004 — Add declared types and precise sorting for table columns

- Evidence: the first 128 rows infer text, integer, decimal or year-first date. The information
  sheet reports contradictory cells and the displayed values keep their original spelling. Numeric
  sort keys and sums go through `f64`. Distinct large integers can share a primary key and fall
  back to spelling order, and sums can lose units. Same-day date values use
  text for tie-breaking and there are no explicit time, boolean or null types.
- Next: add a per-column type override, compare exact integers independently of floating point,
  and define supported timestamp, decimal and locale input rules.
- Done when: inferred and declared types report contradictions, large integers sort distinctly,
  declared dates and times sort chronologically across valid spellings, and supported numeric
  formats can be selected without changing source spelling.

### app.scope.table.005 — Add bounded cell-range copying and streamed table export

- Evidence: clipboard commands act on whole rows or the sorted column. Column ranges, rectangles,
  disjoint cells, a copy budget and export of visible rows remain open.
- Next: add a source-backed range selection model and streaming serializers for TSV, CSV,
  JSON Lines and plain text.
- Done when: keyboard and pointer ranges work across virtual rows, copy has a declared size
  bound, export can stream the full range, and long cells preserve exact text and quoting.
- Related: app.scope.table.001, app.scope.table.003

### app.scope.table.006 — Extend frequency reports into table exploration

- Evidence: the Column Frequencies lens reports exact counts and percentages for one column
  over all analyzed source rows, including empty cells, and a value reveals its first source
  row after sorting. The scope names its row count. The scan stops at 100,000 rows or 2 MiB of
  examined text. A column above 2,048 distinct values stops with an explicit limit message;
  a complete ranking displays up to 100 values. On the New York Times state time series, Scope
  finds 56 distinct `state` values in 61,942 rows. Washington has 1,158 occurrences (1.87%),
  matching VisiData. VisiData also shows histogram bars and can open every matching row.
  [Dataset](https://github.com/nytimes/covid-19-data/blob/master/us-states.csv) ·
  [VisiData](https://github.com/saulpw/visidata#readme).
- Evidence: the information sheet still computes its column profiles on the GUI thread. Larger
  distributions, exact error counts by source scope, duplicate rows and lightweight grouping
  remain unavailable.
- Next: move larger profiles into cancellable analysis, support filtered scopes, and add
  distributions and duplicate/group reports with navigation to every matching source row.
- Done when: each report states whether its scope is exact or sampled, high cardinality remains
  bounded, matching source rows are reachable, and long analysis can be cancelled.

### app.scope.table.007 — Table navigation has no stable row identity or direct cell address

- Evidence: `:` and a number in the lens go to that row as the row readout counts it, in the
  order on screen. There is no jump to a source row once sorted, to a column, or to an `R:C`
  cell; sorting and filtering from app.scope.table.003 make those coordinate systems diverge.
- Next: define source and view coordinates before adding a name/address box and navigation history.
- Done when: direct jumps identify their coordinate space, headers are searchable, current cell
  and source row remain visible, and back/forward survives sort and filter changes where possible.

### app.scope.table.008 — Fixed-width and whitespace-aligned records have no table view

- Evidence: tables require comma, semicolon, tab, or pipe delimiters. Fixed-width exports, aligned
  command output, and space-delimited scientific data therefore remain plain text even when a
  stable column layout is visible, and naïve whitespace splitting would corrupt empty or padded
  fields.
- Next: add an explicit fixed-width mode with ruler-picked boundaries and a sampled whitespace
  detector that never becomes the default without high confidence.
- Done when: boundaries can be added, moved, removed, and named over a bounded preview; source
  columns retain exact byte ranges; proportional fonts cannot disguise alignment; ragged and short
  records publish diagnostics; and the virtual table features operate without rewriting input.
- Related: app.scope.table.001, app.scope.table.002

### app.scope.table.009 — Navigate parse diagnostics and inspect the original record

- Evidence: `parseDocument` stores ranges in a normalized cell buffer, removing quoting and
  normalizing embedded CRLF. An unclosed quote can abort the table, and excess or short fields
  have no navigable source diagnostics. Normalized cell copy cannot reconstruct the original row.
- Next: retain record byte ranges in the streamed table index, and emit explicit diagnostics for
  interrupted quoting, inconsistent field counts and unsupported encoding or field limits.
- Done when: opening usable records can continue after a diagnosed record error where framing is
  known, affected rows link to exact raw bytes and source line spans, and users can copy either the
  parsed value or original record without ambiguity.
- Related: app.scope.table.001, app.scope.table.002, app.scope.table.005

### app.scope.table.010 — Compare tables by explicitly selected key columns

- Evidence: `viewercomparison.swg` has no route for two delimited tables. The Table viewer cannot
  align records by business key or locate additions, deletions and cell changes.
  [csvkit](https://github.com/wireservice/csvkit/blob/master/docs/scripts/csvjoin.rst) supports
  matching CSV records by named columns and retaining unmatched rows.
- Next: build a read-only comparison projection over two selected tables and let the user choose
  the key columns and exact or typed equality policy.
- Done when: reordered records align by key, unmatched and duplicate keys remain visible, changed
  fields link to both original cells, and large inputs can cancel or use bounded indexing.
- Related: app.scope.table.001, app.scope.table.003, app.scope.table.007, app.scope.viewers.004

### app.scope.table.011 — The last numeric column can be clipped below its heading

- Evidence: on the published Abalone CSV in a 1,280 × 900 Scope window, the ninth
  heading is visible but the right-aligned values beneath it are outside the initial
  body clip in both first-record modes. Scope's clipboard copy retains all nine fields
  on every row, and VisiData displays the ninth field beside the other eight.
  [Abalone data](https://raw.githubusercontent.com/jbrownlee/Datasets/a8229c90a131a53c58be9027e047e6a74f11a264/abalone.csv)
- Next: reconcile the header and body viewports when the virtual list reserves scrollbar
  space.
- Done when: the last field stays fully visible when the table fits, horizontal scrolling
  exposes it when it overflows, and the heading and cell alignment agree after resize and sort.
- Related: app.scope.table.003
