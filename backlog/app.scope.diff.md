# Swag Scope Diff Viewer Backlog

This backlog covers the planned read-only viewer for unified diffs and Git patches, and
comparison of explicitly selected local text sources.

### app.scope.diff.001 — Diff and patch files read as plain text

- Evidence: flat text obscures file headers, hunks, changes, no-newline markers, binary notices,
  renames, modes and malformed ranges. The dedicated local comparison is a separate route.
  [Delta](https://github.com/dandavison/delta#features) renders patch inputs with syntax
  highlighting, line numbers and side-by-side layouts. In the actual jq 1.7.1 release diff,
  Scope displays the patch markers as text. Delta aligns the old and new `actions/checkout`
  versions at line 78 with separate source gutters and intraline emphasis.
  [Patch](https://github.com/jqlang/jq/compare/jq-1.7...jq-1.7.1.diff)
- Next: parse unified and Git patch syntax into immutable file/hunk/line ranges, beginning with a
  themed unified view and a file/hunk outline before adding a synchronized side-by-side projection.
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
