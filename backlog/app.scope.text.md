# Swag Scope Text Viewer Backlog

This backlog covers the plain text viewer and the source reading behavior it shares with
[Code](app.scope.code.md). The surface supports read-only navigation, inspection, and
bounded large-file work. Shared viewer search lives in
[app.scope.viewers.md](app.scope.viewers.md). Rendered document integration lives in the
[Markdown viewer](app.scope.markdown.md) and [HTML viewer](app.scope.html.md) backlogs.
Engine work lives in [std.gui.markdown.md](std.gui.markdown.md), [std.gui.html.md](std.gui.html.md),
and [std.gui.md](std.gui.md).

Reference product (shared with Code): [VS Code editor](https://code.visualstudio.com/docs/editing/codebasics). It is feature evidence for this viewer, not a code or runtime dependency.

### app.scope.text.003 — Distinguish newline kinds, control characters and BOMs in text

- Tags: #feature #ui
- Evidence: Show Whitespace in Text and Code marks spaces, tabs and logical line endings.
  The glyph appears at the end of the last visual row of a source line, including terminated
  blank lines. The same glyph serves LF and CRLF, as seen on the VS Code notices and the
  7-Zip 24.09 Linux readme. The information sheet reports aggregate newline counts.
  `bat --show-all` distinguishes the original newline units in place.
  [VS Code 1.99.0 notices](https://github.com/microsoft/vscode/blob/4437686ffebaf200fa4a6e6e67f735f3edf24ada/ThirdPartyNotices.txt) ·
  [7-Zip 24.09 release](https://github.com/ip7z/7zip/releases/tag/24.09) ·
  [bat](https://github.com/sharkdp/bat#show-non-printable-characters)
- Next: derive each newline kind from its source units and add marks for control characters and
  BOMs while preserving source coordinates.
- Done when: mixed newline kinds and invalid or control bytes are distinguishable in place, and
  display marks leave selection and copying unchanged.

### app.scope.text.004 — Character encoding choice is too narrow and cannot explain decoding damage

- Tags: #feature #ui #i18n
- Evidence: the selector offers UTF-8, UTF-16/32 LE/BE, and Windows-1252. It cannot choose an OEM
  code page, ISO-8859 family, Shift-JIS, GB18030, or EBCDIC; replacement characters do not reveal
  their source byte range or why probing chose an encoding.
- Next: separate encoding registry, probe confidence, and decoder diagnostics, then add the most
  common legacy encodings supported by a bounded conversion path.
- Done when: encoding can be searched and overridden, BOM and statistical evidence are shown,
  invalid sequences identify their bytes, line/offset mapping survives every decoder, and the
  choice persists through app.scope.viewers.003.

### app.scope.text.005 — Streamed text cannot select, copy, or export a range outside its resident window

- Tags: #feature #ui
- Evidence: select-all in a streamed document now names the loaded text and its source byte range.
  A reader still needs a way to name two whole-file positions and extract the text between them.
  [File Viewer Plus 7](https://fileviewerplus.com/support/file_inspection) documents searchable
  raw text inspection on large files. Compare navigation and selection on the same inputs.
- Next: use the text lens's encoding-aware addresses to select a range across resident windows,
  then stream it to the clipboard or a new file with a size estimate.
- Done when: a non-resident range can be selected by endpoints, copied within a documented
  clipboard bound, exported without that bound, and decoded consistently across chunk boundaries.

### app.scope.text.027 — Invalidate text bookmarks after replacements with identical metadata

- Tags: #bug #robustness
- Evidence: persisted bookmarks use byte offsets. Staleness uses path, size, creation time and
  last-write time, so replacements preserving those values can reuse an obsolete location.
- Next: use the stable identity or replacement evidence from app.scope.viewers.005 when
  revalidating bookmarks, respecting `ViewerPrivacy.mayPersist`.
- Done when: a replacement with matching path and timestamps leaves the old bookmark listed as
  stale and permits rename or clear without navigating to it.
- Related: app.scope.viewers.003, app.scope.viewers.005

### app.scope.text.028 — Pathological long lines have no bounded rendering contract

- Tags: #optim #design #memory #rendering
- Evidence: the text reader bounds its resident byte window but still hands each decoded chunk to
  one rich-edit document. Minified JSON, generated source, stack traces, and machine logs can put
  hundreds of megabytes in one logical line, defeating ordinary wrap, shaping, gutter, selection,
  and line-index assumptions even when total resident bytes are capped.
- Next: measure shaping and navigation against escalating single-line fixtures, then introduce a
  visual-segment model whose source identity remains one line.
- Done when: first content, horizontal navigation, wrap toggling, search reveal, selection, and
  copy remain responsive for a line larger than the resident window; elision is explicit and
  reversible; and no line-number or byte-offset result is invented at a visual boundary.

### app.scope.text.029 — Unicode controls and confusable text cannot be inspected safely

- Tags: #feature #security #ui #i18n
- Evidence: app.scope.text.003 proposes generic control-character visibility, but source and logs
  can also contain bidi overrides, isolates, zero-width characters, non-breaking spaces, mixed
  normalization forms, homoglyphs, and invalid scalar sequences whose visual order differs from
  their byte order. A read-only security viewer must make those facts inspectable without changing
  the spelling it reports.
- Next: add an opt-in Unicode inspection layer and a caret inspector backed by exact source bytes
  and scalar boundaries.
- Done when: the caret reports code point, UTF spelling, Unicode name/category, byte range, and
  normalization state; directional and zero-width controls receive visible, selectable markers;
  suspicious mixed scripts can be highlighted without claiming malicious intent; and copy can
  choose exact source or an explicitly escaped representation.

### app.scope.text.030 — Add cancellable sampled text profiling

- Tags: #feature #optim #ui
- Evidence: the background count reports source bytes and the longest line's source location.
  It already checks cancellation between chunks but publishes no sample or progress while the
  full-file pass is running.
- Next: expose bounded sampled profiling with cancellable progress. Reconcile newline and decode
  totals with app.scope.text.003 and app.scope.text.004.
- Done when: metrics give their unit and exact or sampled scope, newly reported extremes link to
  source, totals reconcile, and profiling can be cancelled without delaying first content.
- Related: app.scope.text.003, app.scope.text.004, app.scope.viewers.004

### app.scope.text.042 — Add wrap columns, rulers and spacing controls to text and code

- Tags: #feature #ui
- Evidence: tab stops persist at widths 2, 4 and 8 but ignore file and `.editorconfig` settings.
  Wrap cannot target a chosen column. There is no ruler or line-spacing control.
- Next: define wrap-column, guide, spacing and ruler settings shared with Code. Decide how file
  and editor settings interact with the reader's saved tab width.
- Done when: fixed-column wrapping, ruler and spacing persist, tab alignment is diagnosable,
  horizontal scrolling stays stable with wrap off, and copied text and byte/line/column
  addressing are independent of presentation.
- Related: app.scope.text.003, app.scope.text.028

### app.scope.text.044 — One source view cannot pin two distant regions

- Tags: #feature #ui
- Evidence: understanding a declaration and its use, two related log events, or the beginning and
  end of a generated file requires repeatedly abandoning one location. A second synchronized view
  of the same immutable byte source would add comparison context without introducing document tabs
  or a second file lifecycle.
- Next: let Text and Code split their content area horizontally or vertically into two bounded
  resident windows sharing one file identity, search index, settings, and bookmark model.
- Done when: either pane can navigate independently, the active pane is unambiguous, search and
  bookmarks reveal in the intended pane, split orientation and ratio are keyboard accessible,
  resident memory stays within a declared combined budget, and closing the split returns to the
  surviving logical position without reopening the file.
- Related: app.scope.text.027, app.scope.viewers.003

### app.scope.text.046 — Resolve distant line addresses exactly and asynchronously

- Tags: #feature #optim #ui
- Evidence: `Viewer.LineCounter` remembers one exact anchor and limits each answer to a 64 MiB
  scan. Basic text can offer a labelled sampled estimate; a cold jump to a distant line or a
  second jump backward can still lack an exact result even when the file is unchanged.
- Next: keep a bounded set of encoding-aware exact checkpoints and use a cancellable background
  scan when a typed line cannot be resolved from them within the interactive budget.
- Done when: entering a line and optional column in a multi-gigabyte file can resolve exactly
  after visible progress, repeated forward and backward jumps reuse verified checkpoints, and
  replacement, encoding changes and huge logical lines invalidate or bound the right work.
- Related: app.scope.text.004, app.scope.text.028
