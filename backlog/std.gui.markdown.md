# Markdown Backlog

This backlog covers the Markdown engine in `std/modules/gui/src/controls/markdown` —
the block parser, the inline renderer, and the `Markdown.View` widget on top of them. It is
measured against the readers it competes with — Typora, the VS Code preview, and GitHub's web
rendering — with CommonMark plus GFM as the reference for what a document means, while staying
what the whole document family is: an offline, script-free, network-free viewer.

The engine lives beside its widget inside `gui`. Application-level zoom and printing live in
[app.scope.viewers.md](app.scope.viewers.md). Shell thumbnail integration lives in
[platform.portability.md](platform.portability.md).
[README.md](README.md) has the whole layout.


## Entries

### std.gui.markdown.002 — Preserve nested Markdown block containers

- Tags: #bug #feature #conformance #rendering #markdown
- Evidence: `parseBlocks` builds flat `.List` and `.Quote` blocks and hoists fences from list
  items. Their inline indentation handles nested list lines, while a list in a quote, a nested
  quote and a second block in a list item lose their structure. [CommonMark container blocks](https://spec.commonmark.org/0.31.2/#container-blocks).
- Next: give quotes and list items child blocks and carry parser state through streamed windows.
- Done when: fixtures cover lists in quotes, fences and multiple paragraphs in list items, two
  levels of quotes, lazy continuation and a container crossing a chunk boundary.

### std.gui.markdown.003 — Complete fenced-code highlighting and wrap cues

- Tags: #feature #optim #ui #rendering #markdown
- Evidence: Scope sends the first fence info word to its existing Code lexer for `js`,
  `javascript`, `css`, and `html`. At the same 640 px reading width, the original markdown-it
  README now distinguishes JavaScript keywords and strings. In the original MDN Grid guide,
  HTML tag and attribute syntax share a color, and quoted values and CSS declaration names
  each have another. Bare CSS values such as `grid` and selectors such as `.wrapper` use the
  default color. Pygments colors those tokens and distinguishes tags from attribute names.
  Fences beyond the 64 KiB displayed-text budget stay plain.
  [markdown-it README](https://github.com/markdown-it/markdown-it/blob/63ec56af172ee98653a40c8418d1af4446cb0d3e/README.md#usage).
  [MDN CSS Grid guide](https://github.com/mdn/content/blob/be35405059b9fb289689a9c168e0833fb76faa29/files/en-us/web/css/guides/grid_layout/basic_concepts/index.md#grid-container).
- Next: broaden the supported aliases and lexer coverage, refine CSS and HTML token roles,
  and schedule highlighting of long fences within the stream budget. Give soft wraps a
  visual cue distinct from authored newlines.
- Done when: registered fences color in the active theme, unknown languages stay readable,
  wrapping preserves source selection and copying, and long fences color without delaying
  scrolling or loading.

### std.gui.markdown.004 — Resolve streamed reference definitions document-wide

- Tags: #bug #feature #rendering #markdown
- Evidence: `parseBlocks` pre-scans its current text and `View` calls it separately for each
  streamed or revealed window. File-end link and image definitions are absent from earlier
  windows. Footnote definitions currently produce a single rendered block from one source line.
- Next: share a bounded definition index across file windows and retain full footnote bodies,
  including nested blocks supported by std.gui.markdown.002.
- Done when: forward, backward and out-of-window references resolve identically to an in-memory
  view, first definitions win, and a distant multiline footnote remains readable after reveal.
- Related: std.gui.markdown.005

### std.gui.markdown.005 — Navigate Markdown TOC, fragment and footnote targets

- Tags: #feature #ui #markdown
- Evidence: `parseBlocks` turns `[TOC]` into a chunk-local list of ATX heading labels without
  activation targets. `revealHeading` already reaches unloaded headings by source offset. Footnote
  markers are styled superscripts and `sigLinkActivated` remains the route for explicit links.
- Next: build stable targets from the document-wide heading and footnote offsets, then route TOC
  rows, same-document fragments and footnote backlinks through the existing reveal operations.
- Done when: ATX and Setext headings, duplicate headings, repeated footnote references and targets
  outside the resident window all navigate to the correct location and preserve the return point.
- Related: std.gui.markdown.004, app.scope.markdown.001

### std.gui.markdown.007 — Measure CommonMark and GFM conformance

- Tags: #test #conformance #markdown
- Evidence: the functional suite exercises repository fixtures and specific extensions. The parser
  has no automated comparison with the CommonMark and GFM examples. Indented code blocks and
  delimiter flanking are concrete baseline gaps. [CommonMark examples](https://github.com/commonmark/commonmark-spec/blob/master/spec.txt) ·
  [GFM specification](https://github.github.com/gfm/).
- Next: run the versioned corpora over parsed blocks and inline semantics, then classify failures
  by unsupported syntax or a deliberate viewer rule.
- Done when: the corpus runs as a focused test, expected divergences have reasons, and accidental
  changes in the supported cases fail the run.

### std.gui.markdown.008 — Search rendered Markdown across resident windows

- Tags: #feature #ui #api #markdown
- Evidence: `findText` already advances through every occurrence in resident blocks and wraps
  forward. It has no backward operation or document-wide rendered count. Scope can reveal a
  known source offset, which is a separate operation from finding rendered content.
- Next: expose a document-wide rendered-match cursor and count through the existing occurrence
  and reveal paths. Keep progress and cancellation explicit while indexing a streamed file.
- Done when: forward and backward traversal cross both resident and unloaded blocks, repeated
  matches in the same block remain individually addressable, and the host can report the count.

### std.gui.markdown.010 — No opt-in smart punctuation

- Tags: #feature #rendering #markdown
- Evidence: the inline renderer preserves straight quotes, `--` and `...` as authored text.
- Next: add a default-off style option for contextual quotes, dashes and ellipses, with an
  explicit rule for existing punctuation and escaped input.
- Done when: enabling the option transforms prose while preserving code spans, math,
  escaped punctuation and source-offset mapping used by search and selection.
- Related: std.gui.markdown.011

### std.gui.markdown.011 — Emoji shortcodes remain source text

- Tags: #feature #rendering #i18n #markdown
- Evidence: the inline renderer has no shortcode lookup; `:smile:` is rendered literally.
- Next: define a versioned shortcode table and a default-off style option, preserving unknown
  names and keeping code, math and escaped input outside the transform.
- Done when: known shortcodes render their emoji with correct search/selection offsets,
  unknown names remain readable, and disabled mode preserves the authored text.
- Related: std.gui.markdown.010

### std.gui.markdown.012 — Diagram fences have no safe visual preview

- Tags: #feature #security #rendering #markdown
- Evidence: a diagram fence remains a code block. [Typora](https://support.typora.io/Draw-Diagrams-With-Markdown/)
  renders supported diagram extensions, while also noting they are outside CommonMark and GFM.
  Swag Scope cannot execute a JavaScript diagram engine or require a separately installed renderer.
- Next: define one opt-in, bounded static diagram subset and implement its parser and layout in
  Swag; preserve source text and an explicit diagnostic for unsupported constructs.
- Done when: supported diagram fences render offline with selectable text and source mapping,
  malformed or oversized diagrams fall back to readable code without blocking the document, and
  the release still needs only the Swag Scope executable.
- Related: app.scope.viewers.014

### std.gui.markdown.013 — Inline runs travel as a private tag string

- Tags: #refactor #markdown

`controls/markdown/syntax.swg` lowers inline syntax to a string of private elements (`<b>`, `<s>`,
`<c>`, `<h>`, `<lm>`, `<sup>`, `<img>`..., with `<<` standing for a literal `<`), and
`controls/markdown/inlineview.swg` reads that string back into runs. It is a second inline
vocabulary beside the one `Pixel.RichString` now owns as typed runs, with its own escaping rule
that every producer has to remember (`richText`). The two ends live in the same module, so nothing
needs the intermediate text.

- Intent: Markdown inline content is a typed run list from the parser to the view
- Next: list the run attributes `inlineview.swg` rebuilds from the tags, and replace the string by
  that run list in one block kind first (paragraphs).
- Done when: no inline element string is produced or parsed inside `controls/markdown`, and the
  `<<` escape is gone

### std.gui.markdown.014 — Recognize CommonMark and GFM autolink boundaries

- Tags: #feature #conformance #markdown
- Evidence: `renderInline` recognizes angle-bracketed `http`, `https` and `mailto` targets and
  bare HTTP(S) URLs. CommonMark also recognizes angle-bracketed email addresses, and GFM includes
  eligible bare `www.` and email links. [CommonMark autolinks](https://spec.commonmark.org/0.31.2/#autolinks) ·
  [cmark-gfm autolink scanner](https://github.com/github/cmark-gfm/blob/master/extensions/autolink.c).
- Next: implement these autolink forms and punctuation boundaries in the existing inline
  scanner, retaining the current link-activation policy.
- Done when: email, `www.`, punctuation, balanced parentheses and invalid domain examples render
  with correct targets and source spans. Code spans and escaped text keep their literal form.

### std.gui.markdown.015 — Distinguish front matter from a leading thematic break

- Tags: #bug #conformance #markdown
- Evidence: whenever the first line is `---`, `parseBlocks` consumes everything until another
  `---` or the end of the current text as metadata. An ordinary CommonMark document beginning
  with a thematic break loses its body block structure, and a streamed metadata block can end
  prematurely at a window boundary. [CommonMark thematic breaks](https://spec.commonmark.org/0.31.2/#thematic-breaks) ·
  [Jekyll front matter contract](https://jekyllrb.com/docs/front-matter/).
- Next: require a closed front-matter envelope and define how to validate or opt into its
  contents. Preserve the start of the body when the opener is ambiguous or incomplete.
- Done when: fixtures cover plain leading rules, closed metadata, a malformed or unclosed
  envelope, and metadata extending across a file-read boundary.

### std.gui.markdown.016 — Recover document structure after unclosed display math

- Tags: #bug #robustness #rendering #markdown
- Evidence: the gravity equation in the published *Physical Modeling in MATLAB* chapter now
  ends at its paired `$$` marker. Scope and nbconvert with MathJax preserve the following prose,
  exercise and next heading. For an unclosed delimiter, Scope keeps the remaining source in a
  single literal block, including later document structure.
  [Published notebook](https://github.com/AllenDowney/PhysicalModelingInMatlab/blob/430e45b7d379a46bbb07b9e1185ff4d8ef0f3603/site/jb/chap14.ipynb).
- Next: define a finite recovery boundary for an unmatched opener while retaining the authored
  TeX and ensuring a valid multiline expression can still cross a file-read boundary.
- Done when: an unclosed expression remains readable and following headings and prose retain
  their ordinary layout, source addresses and navigation.

### std.gui.markdown.017 — Decode every HTML5 entity

- Tags: #bug #dedup #conformance #html #markdown
- Next: replace the short table of `controls/markdown/text.swg` with the full decoder.
- Done when: named and numeric references follow CommonMark, `&#0;` included.
- Evidence: about fifteen names are known.
- Related: std.core.084
