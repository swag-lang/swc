# Swag Scope HTML Viewer Backlog

Application integration for rendered and source HTML. Parser, layout, and renderer work
lives in [std.gui.html.md](std.gui.html.md).

Reference product: [Firefox Reader View](https://support.mozilla.org/en-US/kb/firefox-reader-view-clutter-free-web-pages). It is feature evidence for this viewer, not a code or runtime dependency.

### app.scope.html.001 — HTML encoding decisions have no override or conflict warnings

- Evidence: the information sheet names the encoding in force and what decided it (byte-order
  mark, declared label, or the bytes) from `HtmlView.encoding` and `encodingSource`. There is no
  manual override, no warning for a late or conflicting declaration, and no byte mapping for
  decoding failures.
- Next: add an override using the text viewer's supported encoding choices with explicit restart
  behavior, then report a declaration that arrives after the probe or contradicts a mark.
- Done when: late or conflicting declarations warn, invalid bytes remain traceable, and an
  override re-renders safely.
- Related: app.scope.text.004

### app.scope.html.002 — HTML has no DOM outline or element-to-page inspection

- Evidence: `HtmlView` is hosted as one rendered surface. A reader cannot browse element hierarchy,
  inspect tag/id/class/attributes, or select an element and see its box and source range.
  [Chrome DevTools DOM inspection](https://developer.chrome.com/docs/devtools/dom/) pairs a
  searchable node tree with viewport overlays and computed styles.
- Next: expose a read-only DOM adapter with stable node identity and bidirectional selection between
  a virtual tree, source, and rendered box.
- Done when: nodes can be filtered, collapsed, copied, and revealed; generated boxes identify
  their source node, basic computed styles and the box model are inspectable, malformed recovery
  is explicit, and huge repetitive DOMs remain virtualized.

### app.scope.html.003 — HTML source and rendered views have no shared position or split layout

- Evidence: choosing Code or Basic text discards the rendered position, active link, search match,
  and DOM node. There is no formatted source, line address, or live element mapping.
  [File Viewer Plus 7](https://fileviewerplus.com/open/html) documents page and source views,
  with a syntax tree and folding in the source view.
- Next: preserve the selected element and nearest source line across view changes using
  app.scope.html.002, then use the same mapping for a synchronized split.
- Done when: the selected element and scroll position map both ways, source retains exact bytes
  or declares normalization, search can target source or visible text, and scripts never execute.
- Related: app.scope.html.002

### app.scope.html.004 — HTML resource loading and blocking are invisible

- Evidence: local pages may reference stylesheets, images, fonts, frames, media, data URLs, and
  remote URLs, but the viewer has no resource list, status, size, origin, cache, or reason a resource
  was not rendered.
- Next: route all resource resolution through an observable offline-first request ledger with
  explicit budgets and policy decisions.
- Done when: every requested resource shows resolved path/origin, type, bytes, result, and
  blocker; remote fetch is opt-in; traversal outside allowed roots is prevented; and entries link
  to the requesting node.
- Related: std.gui.html.019

### app.scope.html.005 — HTML navigation has no history, address model, or fragment overview

- Evidence: `HtmlView` already follows same-document fragments and supported relative local HTML
  links, including a fragment in the destination. Other targets reach `sigLinkActivated`, which
  Swag Scope forwards to `Env.openUrl`. The application has no document address model,
  back/forward stack, visited state or broken-target overview around those engine operations.
- Next: expose local navigation transitions to the host and retain document, fragment, selection
  and scroll state in a navigation stack; distinguish external and blocked targets in its UI.
- Done when: back/forward restores scroll and selection, fragments and relative links resolve
  against the correct base, broken targets explain themselves, and external activation requires a
  deliberate command; search follows the displayed local document and its byte mapping.
- Evidence: the search callback reads occurrence bytes from the original host filename even
  after `HtmlView` follows a relative document. The information sheet already updates to the
  displayed document.

### app.scope.html.006 — Expose HTML parser and layout diagnostics

- Evidence: `HtmlView.documentFacts` and `DocumentOutline.bindHtml` expose document facts and
  headings separately. The viewer has no standards/quirks indicator or parser or layout warning list.
- Next: surface parser and layout diagnostics alongside metadata, headings and landmarks. Evaluate
  how the existing Reader View can give unstyled pages a comfortable line measure.
- Done when: the reader can inspect metadata, headings, landmarks, standards mode and warnings
  together while keeping the same logical reading location.

### app.scope.html.007 — Preview authored HTML at a chosen viewport size

- Evidence: `HtmlView` follows the width of Scope's content pane. Scope exposes zoom and a reading
  outline, but lacks explicit preview dimensions or breakpoint inspection. `Panel.setZoom` changes
  default font sizes and the reading measure, leaving author-specified absolute CSS lengths at
  their original size. [Chrome Device Mode](https://developer.chrome.com/docs/devtools/device-mode/)
  can set viewport dimensions and show media-query breakpoints.
- Next: add a fit-to-pane default and a custom-width preview whose CSS viewport is independent of
  the host outline, zoom and inspector panes.
- Done when: changing the preview dimensions consistently toggles supported media queries,
  zoom scales authored lengths, and the viewer reports the active viewport and preserves a
  logical reading anchor with resources still offline.
- Related: app.scope.html.002, app.scope.html.006
