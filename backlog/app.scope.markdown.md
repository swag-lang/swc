# Swag Scope Markdown Viewer Backlog

Application integration for rendered and source Markdown. Engine work lives in
[std.gui.markdown.md](std.gui.markdown.md).

Reference product: [Typora](https://support.typora.io/Markdown-Reference/). It is feature evidence for this viewer, not a code or runtime dependency.

### app.scope.markdown.001 — The full Markdown outline reads the whole source and has no breadcrumb

- Evidence: `DocumentOutline` lists Markdown headings with depth and source offsets, marks the
  heading being read from the reader's first move on while it is open, and keeps the mark through
  its filter. Choosing a heading records the place left in `Viewer.History`; Alt+arrows and the
  lens return through `Markdown.View.revealBlock`. The headings are read only when the outline
  first opens, but that worker still reads the complete source, a rendered link is not a recorded
  jump, and no breadcrumb names the enclosing sections.
- Next: build a bounded heading index instead of reading the whole file, then show the path of
  enclosing headings for the marked one.
- Done when: the outline of a very large document appears without retaining its whole source,
  and the visible section's enclosing headings are readable beside it.
- Related: std.gui.markdown.005, app.scope.viewers.003

### app.scope.markdown.002 — Markdown has no synchronized source and rendered split view

- Evidence: `.md` and `.markdown` now offer Markdown, Basic text, Binary, and Hexadecimal, so the
  source is reachable as its own view. There is still no synchronized split view and no mapping
  from a rendered block to its source range.
  [File Viewer Plus 7](https://fileviewerplus.com/open/md) documents rendered and source previews.
  [VS Code Markdown Preview](https://code.visualstudio.com/docs/languages/markdown#editor-and-preview-synchronization)
  documents bidirectional scroll and line selection synchronization.
- Next: retain parser source ranges and first preserve the nearest heading or block when
  switching between rendered and source views. Use the same mapping for synchronized panes.
- Done when: Rendered, Source, and Split modes preserve the nearest block, scroll can
  synchronize in either direction, search results map across modes, and large files stay streamed.
- Related: std.gui.markdown.005

### app.scope.markdown.003 — Markdown links and resources have no trust or diagnostics surface

- Evidence: links activate and Markdown renders local raster and SVG images and embedded raster
  images, but the viewer does not list local and remote targets, broken anchors, missing images,
  blocked schemes, or resources outside the document directory. Embedded HTML shares the offline
  resource policy; the viewer does not expose each resource's resolution or the reason it was blocked.
- Next: inventory every parsed target and classify resolution, availability, scheme, and trust
  without fetching remote content implicitly.
- Done when: a resource panel links each target to source and rendered content, broken local
  references are explained, remote access requires explicit policy, and blocked content remains
  visible as a diagnostic.

### app.scope.markdown.004 — Copy stable heading locations and export the rendered document

- Evidence: generic view state records scroll and zoom, but the Markdown integration has no
  stable heading locator or rendered HTML export. Current printing rasterizes the visible viewer
  subtree; pagination belongs to app.scope.viewers.002.
- Next: define a stable heading/block locator that survives width and theme changes, then use
  the same block ranges for bounded, self-contained HTML export.
- Done when: heading links can be copied and resolved, rendered HTML retains safe local assets
  and theme/measure, and paginated output uses the shared print path.
- Related: app.scope.viewers.002, app.scope.viewers.003

### app.scope.markdown.005 — Search rendered Markdown and address authored link destinations

- Evidence: the host search finds source-file bytes and tries to reveal them in `Markdown.View`.
  Matches in syntax, link definitions or suppressed markup can diverge from visible words. The
  viewer records outline selections in history but its link callback opens only web and mail addresses,
  so heading anchors, footnotes and local document links do nothing.
  [VS Code Markdown link handling](https://code.visualstudio.com/docs/languages/markdown#path-completions).
- Next: keep local heading and footnote jumps in the reader history, and make source search and
  visible-text search distinct using the block mapping in app.scope.markdown.002.
- Done when: anchors and footnotes return to their source reference, a local document link can
  return to the current reading anchor, and each search mode reveals the matching occurrence or
  explains that it has no rendered geometry.
- Related: app.scope.markdown.001, app.scope.markdown.002, app.scope.markdown.003
