# Swag Scope Diff Viewer Backlog

This backlog covers read-only viewing for unified diffs and Git patches, and
comparison of explicitly selected local text sources.

### app.scope.diff.001 — Add structural navigation and side-by-side views for patches

- Evidence: the Code viewer highlights unified patch file headers, hunk headers, added and
  removed lines, and common Git metadata. It shows the original patch with patch-file line
  numbers. In the jq 1.7.1 release diff, [Delta](https://github.com/dandavison/delta#features)
  aligns the old and new `actions/checkout` versions at line 78 with separate source gutters and
  intraline emphasis. The dedicated local comparison is a separate route.
  [Patch](https://github.com/jqlang/jq/compare/jq-1.7...jq-1.7.1.diff)
- Next: parse unified and Git patch syntax into immutable file, hunk and line ranges. Build a
  file and hunk outline, then use those ranges for synchronized views and old and new source gutters.
- Done when: file and hunk navigation, inline and side-by-side layouts, intraline differences,
  whitespace visibility, collapsed context, exact source copying, malformed-hunk diagnostics, and
  keyboard/screen-reader change navigation work without offering stage, revert, or patch apply.

### app.scope.diff.002 — Extend text comparison to clipboard snapshots and moved changes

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

- Evidence: `viewercomparison.swg` opens comparison surfaces for document pairs, while Explorer
  navigates a single folder at a time. [Meld](https://github.com/GNOME/meld/blob/master/help/C/folder-mode.page)
  compares directory trees before opening a selected file pair in its detailed viewer.
- Next: create a read-only, cancellable comparison listing for explicitly chosen local roots,
  lazily sampling content for metadata-equal pairs according to a named policy.
- Done when: relative paths distinguish left-only, right-only, changed and verified-equal files;
  unknown/unreadable states are visible; users can filter results and open matched files in the
  appropriate comparison surface; link handling and traversal remain bounded.
- Related: app.scope.diff.002, app.scope.viewers.004
