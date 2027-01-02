# Swag Scope Table Viewer Backlog

This backlog covers the read-only table viewer for delimited text and planned support for
fixed-width records. Spreadsheet document viewers have separate
[XLSX](app.scope.xlsx.md) and [ODS](app.scope.ods.md) backlogs.

Reference product: [Modern CSV](https://www.moderncsv.com/documentation/basics/). It is feature evidence for this viewer, not a code or runtime dependency.

### app.scope.table.001 — Keep navigation and analysis responsive while large tables index

- Tags: #optim #concurrency #ui
- Evidence: large CSV and TSV files open on complete rows from the first chunk. The worker
  publishes batches of completed record ranges, so the row count grows and newly indexed rows
  can be reached while focus, selection and scroll position stay in place. A worker prepares
  cell previews for the viewport from the indexed revision. A jump supersedes work for the
  previous position. The source limit is an eighth of the physical memory, 512 MiB at least,
  while its refusal still names 512 MiB. The initial numeric summary is collected during
  indexing. Filters, sorts and the sum of the rows they keep run on a cancellable worker
  over the complete index, and the lines on screen stay until it answers. A search reads the
  lines a slice at a time on the interface thread, and shows its first match and partial count.
- Next: bound the decoding cost of unusually large individual records and the storage of sort
  keys. Read the pages of a whole-file search on a worker: the slices keep the interface
  responsive, but take about twice as long as one uninterrupted pass.
- Done when: navigation stays responsive during analysis, and search, sorting, copying and
  counts keep their exact row identity across window boundaries. Closing or replacing a file
  retires pending work promptly.
- Related: app.scope.table.006, app.scope.viewers.004, app.scope.viewers.009

### app.scope.table.002 — Most table import decisions cannot be corrected

- Tags: #bug #feature #ui
- Evidence: table detection picks comma, semicolon, tab or pipe. Outside `.tsv` and `.tab`,
  `detectDelimiter` keeps the candidate with the most unquoted occurrences in the first eight
  records, without comparing field counts between records: a semicolon file full of decimal
  commas is split on the commas. A lens action switches the first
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

### app.scope.table.004 — Add declared types and precise sorting for table columns

- Tags: #bug #feature #i18n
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

### app.scope.table.005 — Add bounded cell-range copying to tables

- Tags: #feature #ui
- Evidence: clipboard commands act on whole rows, or on one column, of the lines and columns
  shown. The visible rows stream to a CSV, TSV or JSON Lines file on a worker. Column ranges,
  rectangles, disjoint cells, a copy budget and a plain text export remain open.
- Next: add a source-backed range selection model, and let the export take that range.
- Done when: keyboard and pointer ranges work across virtual rows, copy has a declared size
  bound, export can stream the selected range, and long cells preserve exact text and quoting.
- Related: app.scope.table.001

### app.scope.table.006 — Extend frequency reports into table exploration

- Tags: #feature #optim #ui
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

### app.scope.table.007 — Table navigation has no cell cursor and no history

- Tags: #feature #ui
- Evidence: `:` in the lens takes a row, `R:C`, or a column by number or heading, and names the
  shown row and the source row apart once they differ. The readout keeps both. The current column
  only follows such a jump: neither the arrow keys nor a click move it, and a jump cannot be undone.
- Next: move the current cell with the keyboard and the pointer, then record jumps in a history.
- Done when: the current cell can be reached without an address, and back/forward survives sort
  and filter changes where possible.

### app.scope.table.008 — Fixed-width and whitespace-aligned records have no table view

- Tags: #feature #ui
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

- Tags: #feature #robustness #ui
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

- Tags: #feature #ui
- Evidence: `viewercomparison.swg` has no route for two delimited tables. The Table viewer cannot
  align records by business key or locate additions, deletions and cell changes.
  [csvkit](https://github.com/wireservice/csvkit/blob/master/docs/scripts/csvjoin.rst) supports
  matching CSV records by named columns and retaining unmatched rows.
- Next: build a read-only comparison projection over two selected tables and let the user choose
  the key columns and exact or typed equality policy.
- Done when: reordered records align by key, unmatched and duplicate keys remain visible, changed
  fields link to both original cells, and large inputs can cancel or use bounded indexing.
- Related: app.scope.table.001, app.scope.table.007, app.scope.viewers.004
