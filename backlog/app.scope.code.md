# Swag Scope Code Viewer Backlog

This backlog covers the read-only source code viewer: language detection, highlighting,
source structure, and navigation to local references. Shared source text behavior lives in
[app.scope.text.md](app.scope.text.md).

Reference product: [VS Code editor](https://code.visualstudio.com/docs/editing/codebasics). It is feature evidence for this viewer, not a code or runtime dependency.

### app.scope.code.001 — Source files have no outline or symbol navigation

- Evidence: `Viewers.Code.Panel` colors tokens but exposes no functions, types, headings, regions, or
  breadcrumbs. [File Viewer Plus 7](https://fileviewerplus.com/support/source_code_files)
  exposes a syntax tree for navigation. Geany's Symbols pane lists `optbug`, `optname`, and
  `parse_options` with line numbers in Git's `parse-options.c`. Scope shows the same C source
  with highlighting and line numbers but no outline. [Source](https://github.com/git/git/blob/master/parse-options.c)
- Next: define a lightweight read-only symbol provider whose results retain whole-file byte
  ranges. Start with Swag and a C function/type provider, with indentation and marker fallbacks.
- Done when: symbols form a filterable hierarchy, track the visible scope, jump before the
  full file is resident, and malformed syntax yields partial symbols instead of losing the outline.

### app.scope.code.002 — Source code cannot fold regions

- Evidence: the streamed rich edit has no fold ranges, gutter affordance, or folded-height model;
  comments, regions, declarations, and indentation blocks always occupy their full height.
  [File Viewer Plus 7](https://fileviewerplus.com/support/source_code_files) exposes folding
  alongside its syntax tree. Geany shows fold controls for the `opt_parsed` enum and `optbug`
  function in Git's `parse-options.c`, where Scope's gutter shows line numbers only.
  [Source](https://github.com/git/git/blob/master/parse-options.c)
- Next: add fold ranges independent of styling, beginning with marker and indentation providers
  that can be reconciled as streamed content enters and leaves memory.
- Done when: fold/unfold current, recursive, all, and level commands preserve navigation and
  search reveal; hidden matches can be opened; and folds restore only against the same file version.
- Related: app.scope.code.001

### app.scope.code.003 — Source code has no minimap, overview ruler, or durable location markers

- Evidence: search highlights exist only in the resident editor and the scrollbar carries no
  whole-file density, match, diagnostic, or symbol marks. [VS Code](https://github.com/microsoft/vscode-docs/blob/main/docs/editing/codebasics.md#find-and-replace)
  keeps search matches visible in both its minimap and overview ruler.
- Next: build a bounded whole-file overview index from line starts, styles, search batches, and
  symbols, then render it as an optional minimap or ruler.
- Done when: dragging navigates the whole file, markers remain proportional on huge inputs,
  visible-window position is clear, and disabling the overview removes its indexing cost.

### app.scope.code.005 — Highlighting cannot reconstruct context after a distant seek

- Evidence: an appended chunk inherits the preceding resident line's lexical state. A distant
  seek starts a fresh window without that state, so a comment or literal whose opening delimiter
  precedes the window can be mistaken for code. Interpolation expressions and conditional
  preprocessor branches also need language context beyond delimiter matching.
- Next: recover bounded checkpoints of lexical state at known byte offsets and test seeks into
  comments and multiline literals. Extend the lexical conformance corpus where a dialect needs
  more context, including tagged raw strings and embedded languages.
- Done when: distant seeks restore the same style spans as a sequential read without synchronous
  full-file passes, and the documented lexical limits match the conformance tests.

### app.scope.code.006 — Highlight delimiters and expose indentation and scope

- Evidence: the resident-text bracket jump ignores delimiters drawn as strings or comments. It
  has no inline cue for either matched or unmatched delimiters. Sticky scope and indentation
  guides are absent.
- Next: mark matching and unmatched delimiters, distinguishing an unmatched delimiter from a
  partner outside the loaded window. Add indentation guides and sticky scope.
- Done when: the scope path stays visible and navigable, guides honor tabs and mixed widths,
  marks distinguish delimiter states, each cue can be disabled independently, and streamed seeks
  reconstruct sufficient context without a synchronous whole-file rescan.
- Related: app.scope.code.001, app.scope.code.002, app.scope.code.005

### app.scope.code.007 — Paths, URLs, includes, and source references are inert text

- Evidence: the code viewer cannot identify a local include/import, file-and-line diagnostic,
  relative path, URL, issue number, or symbol reference as an inspectable target. Copying and
  manually reopening a target loses provenance, while activating arbitrary text without a policy
  would weaken Swag Scope's offline and untrusted-input guarantees.
- Next: define non-executing link providers that first expose target spelling, resolution, source
  range, and trust state, then allow explicit navigation only through host-owned file opening.
- Done when: supported references are underlined only when resolution is known, hover or a
  panel shows the exact target before activation, relative paths cannot escape the approved local
  context silently, remote URLs are never fetched, missing and ambiguous targets are explained,
  and back navigation returns to the originating byte range.
- Related: app.scope.markdown.003, app.scope.viewers.011

### app.scope.code.008 — Mark lines changed from an explicitly chosen Git baseline

- Evidence: the Code gutter only numbers resident source lines, while the comparison surface needs
  two opened file documents. [bat](https://github.com/sharkdp/bat#git-integration) marks changes
  from the Git index in the source gutter.
- Next: let the user explicitly choose the index or a local Git revision as a baseline for a
  tracked file, then reuse bounded text alignment to map changes back onto source lines.
- Done when: additions, modified lines and removed-line anchors can be navigated from the gutter,
  comparison exposes the selected baseline and its identity, and untracked, unavailable or changed
  baselines give a clear result without invoking project scripts or initiating network requests.
- Related: app.scope.code.003, app.scope.diff.002
