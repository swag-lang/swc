# Swag Scope Code Viewer Backlog

This backlog covers the read-only source code viewer: language detection, highlighting,
source structure, and navigation to local references. Shared source text behavior lives in
[app.scope.text.md](app.scope.text.md).

Reference product: [VS Code editor](https://code.visualstudio.com/docs/editing/codebasics). It is feature evidence for this viewer, not a code or runtime dependency.

### app.scope.code.001 — Symbol outlines cover one group of languages

- Tags: #feature #ui #language
- Evidence: `scanSourceSymbols` lists the declarations of Swag, C, C++, C#, Java, JavaScript,
  TypeScript, Go, Rust, Python, Kotlin, Swift and PHP. The other languages of the generic lexer,
  such as Scala, Dart, Ruby, shell, SQL and CSS, still open without an outline. The reading line names the enclosing
  symbols, but its path is plain text.
- Next: add recognizers to `DeclarationHead` for the remaining brace languages, then a provider
  based on markers and indentation for the rest.
- Done when: every highlighted language with named declarations has an outline, and each symbol of
  the reading path can be chosen to go to it.

### app.scope.code.002 — Source code cannot fold regions

- Tags: #feature #ui
- Evidence: the streamed rich edit has no fold ranges or gutter affordance. Its lines carry a hidden
  depth that the layout height honors, but nothing sets it;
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

- Tags: #feature #memory #ui
- Evidence: the search results pane charts matches across the whole file, but the editor highlights
  only resident matches and its scrollbar carries no whole-file density, match, diagnostic, or symbol marks. [VS Code](https://github.com/microsoft/vscode-docs/blob/main/docs/editing/codebasics.md#find-and-replace)
  keeps search matches visible in both its minimap and overview ruler.
- Next: build a bounded whole-file overview index from line starts, styles, search batches, and
  symbols, then render it as an optional minimap or ruler.
- Done when: dragging navigates the whole file, markers remain proportional on huge inputs,
  visible-window position is clear, and disabling the overview removes its indexing cost.

### app.scope.code.005 — Restored highlighting context stops at line-level lexical state

- Tags: #bug #test #rendering
- Evidence: after a distant seek a background scan restores the state the line lexers carry, from
  the nearest recorded checkpoint, and the window is colored again when it arrives. Until then a
  first visit shows the window as if it opened in plain code. A line longer than the resident
  window is scanned in pieces, and a window starting inside such a line follows only the part
  before it, so a line comment cut there loses its color. Interpolation expressions, conditional
  preprocessor branches, tagged raw strings and embedded languages are beyond the lexers
  themselves.
- Next: extend the lexical conformance corpus where a dialect needs more context, including tagged
  raw strings and embedded languages, and let a lexer resume inside a line.
- Done when: distant seeks give the same style spans as a sequential read in those cases, and the
  documented lexical limits match the conformance tests.

### app.scope.code.006 — Source code has no indentation guides or sticky scope

- Tags: #feature #ui
- Evidence: the editor frames the delimiter at the caret and its partner, and the reading line
  names the enclosing symbols, but nothing shows indentation levels and the header of a scope
  leaves the view with its first line.
- Next: add indentation guides, then keep the header lines of the enclosing symbols in view.
- Done when: the scope path stays visible and navigable, guides honor tabs and mixed widths, each
  cue can be disabled independently, and streamed seeks reconstruct sufficient context without a
  synchronous whole-file rescan.
- Related: app.scope.code.001, app.scope.code.002, app.scope.code.005

### app.scope.code.007 — Paths, URLs, includes, and source references are inert text

- Tags: #feature #security #ui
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

- Tags: #feature #ui
- Evidence: the Code gutter only numbers resident source lines, while the comparison surface needs
  two opened file documents. [bat](https://github.com/sharkdp/bat#git-integration) marks changes
  from the Git index in the source gutter.
- Next: let the user explicitly choose the index or a local Git revision as a baseline for a
  tracked file, then reuse bounded text alignment to map changes back onto source lines.
- Done when: additions, modified lines and removed-line anchors can be navigated from the gutter,
  comparison exposes the selected baseline and its identity, and untracked, unavailable or changed
  baselines give a clear result without invoking project scripts or initiating network requests.
- Related: app.scope.code.003, app.scope.diff.002
