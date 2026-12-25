# Swag Scope Diff Viewer Backlog

This backlog covers read-only viewing for unified diffs and Git patches, and
comparison of explicitly selected local text sources.

### app.scope.diff.001 — Add side-by-side views and source gutters for patches

- Tags: #feature #ui #a11y
- Evidence: the Code viewer highlights unified patch file headers, hunk headers, added and
  removed lines, and common Git metadata. The filterable outline indexes files and hunks from
  bounded UTF-8 unified and Git patches and opens their source offsets. The original Black
  release diff exposes 96 files and 216 hunks. Delta shows the same `preview_cantfit.py` rename
  with old and new source gutters and intraline emphasis. Scope retains patch-file line numbers.
  [Black release diff](https://github.com/psf/black/compare/24.10.0...25.1.0.diff) ·
  [Delta](https://github.com/dandavison/delta#features)
- Next: extend the file and hunk index with exact old and new source ranges and decoded Git path
  tokens. Use those ranges for synchronized views and separate source gutters.
- Done when: inline and side-by-side layouts, intraline differences, whitespace visibility,
  collapsed context, exact source copying, malformed-hunk diagnostics, and keyboard and screen
  reader change navigation work in the read-only viewer.

### app.scope.diff.002 — Extend text comparison to clipboard snapshots and moved changes

- Tags: #feature #design #memory #ui
- Evidence: local comparison offers whitespace and line-ending policies and bounded alignment.
  It accepts file paths only, caps each file at 8 MiB and does not identify moved blocks. The
  surface can request cancellation, but the file read and alignment run without cancellation
  checkpoints.
- Next: add a clipboard snapshot with explicit source identity, define move detection, and specify
  cancellation or bounded degradation for large files.
- Done when: both sides can be copied independently, clipboard inputs and moved blocks are
  navigable, and large comparisons preserve source bytes and respect memory and cancellation budgets.
- Related: app.scope.diff.001, app.scope.viewers.004

### app.scope.diff.003 — Compare two folders and open individual differences

- Tags: #feature #ui
- Evidence: `viewercomparison.swg` opens comparison surfaces for document pairs, while Explorer
  navigates a single folder at a time. [Meld](https://github.com/GNOME/meld/blob/master/help/C/folder-mode.page)
  compares directory trees before opening a selected file pair in its detailed viewer.
- Next: create a read-only, cancellable comparison listing for explicitly chosen local roots,
  lazily sampling content for metadata-equal pairs according to a named policy.
- Done when: relative paths distinguish left-only, right-only, changed and verified-equal files;
  unknown/unreadable states are visible; users can filter results and open matched files in the
  appropriate comparison surface; link handling and traversal remain bounded.
- Related: app.scope.diff.002, app.scope.viewers.004
