# Swag Scope Diff Viewer Backlog

This backlog covers the planned read-only viewer for unified diffs and Git patches, and
comparison of two explicitly selected local text sources.

### app.scope.diff.001 — Diff and patch files read as plain text

- Evidence: unified diffs are among the most frequently opened developer files and are the format
  where flat text costs the most. The current Text view cannot distinguish file headers, metadata,
  hunks, additions, removals, context, no-newline markers, binary notices, renames, modes, or
  malformed ranges. There is no inline/side-by-side layout, collapsed unchanged region,
  previous/next-change navigation or accessible change representation.
- Next: parse unified and Git patch syntax into immutable file/hunk/line ranges, beginning with a
  themed unified view and a file/hunk outline before adding a synchronized side-by-side projection.
- Done when: file and hunk navigation, inline and side-by-side layouts, intraline differences,
  whitespace visibility, collapsed context, exact source copying, malformed-hunk diagnostics, and
  keyboard/screen-reader change navigation work without offering stage, revert, or patch apply.

### app.scope.diff.002 — Extend text comparison to clipboard snapshots and moved changes

- Evidence: local comparison offers whitespace and line-ending policies and bounded alignment.
  It accepts file paths only, caps each file at 8 MiB and does not identify moved blocks.
- Next: add a clipboard snapshot with explicit source identity, define move detection, and specify
  cancellation or bounded degradation for large files.
- Done when: both sides can be copied independently, clipboard inputs and moved blocks are
  navigable, and large comparisons preserve source bytes and respect memory and cancellation budgets.
- Related: app.scope.diff.001, app.scope.viewers.004
