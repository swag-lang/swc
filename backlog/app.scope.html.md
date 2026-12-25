# Swag Scope HTML Viewer Backlog

Application integration for rendered and source HTML. Parser, layout, and renderer work
lives in [std.gui.html.md](std.gui.html.md).

Reference product: [Firefox Reader View](https://support.mozilla.org/en-US/kb/firefox-reader-view-clutter-free-web-pages). It is feature evidence for this viewer, not a code or runtime dependency.

### app.scope.html.001 — HTML encoding decisions have no override or conflict warnings

- Tags: #feature #ui #i18n #html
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

- Tags: #feature #ui #html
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

- Tags: #feature #ui #html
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

- Tags: #feature #security #ui #html #net
- Evidence: local pages may reference stylesheets, images, fonts, frames, media, data URLs, and
  remote URLs, but the viewer has no resource list, status, size, origin, cache, or reason a resource
  was not rendered. A web page adds resources that `HtmlView` refuses silently past its budgets.
- Next: route all resource resolution through an observable offline-first request ledger with
  explicit budgets and policy decisions.
- Done when: every requested resource shows resolved path/origin, type, bytes, result, and
  blocker; remote fetch is opt-in; traversal outside allowed roots is prevented; and entries link
  to the requesting node.
- Related: std.gui.html.019

### app.scope.html.005 — HTML links have no visited state or broken-target overview

- Tags: #feature #ui #html
- Evidence: Back and Forward return to the pages and passages left through links and the outline, and
  the search reads the page on screen. A link to a missing local file is explained only once it is
  activated, and nothing tells an external, visited or missing target apart before that.
- Next: mark visited links in the page and list its links with their resolved targets and state.
- Done when: a reader can review local, external and missing targets of a page before following them,
  and a visited link looks different from a new one where the page authors no color.
- Related: app.scope.html.004

### app.scope.html.006 — Expose HTML parser and layout diagnostics

- Tags: #feature #robustness #ui #html
- Evidence: `HtmlView.documentFacts` and `DocumentOutline.bindHtml` expose document facts and
  headings separately. The viewer has no standards/quirks indicator or parser or layout warning list.
- Next: surface parser and layout diagnostics alongside metadata, headings and landmarks. Evaluate
  how the existing Reader View can give unstyled pages a comfortable line measure.
- Done when: the reader can inspect metadata, headings, landmarks, standards mode and warnings
  together while keeping the same logical reading location.

### app.scope.html.007 — Preview authored HTML at a chosen viewport size

- Tags: #feature #ui #rendering #html
- Evidence: `HtmlView` follows the width of Scope's content pane. Scope exposes zoom and a reading
  outline, but lacks explicit preview dimensions or breakpoint inspection. `Panel.setZoom` changes
  default font sizes and the reading measure, leaving author-specified absolute CSS lengths at
  their original size. [Chrome Device Mode](https://developer.chrome.com/docs/devtools/device-mode/)
  can set viewport dimensions and show media-query breakpoints. `HtmlView.setFixedViewport` lays a
  page out at an authored size for EPUB fixed layouts, and the HTML reader does not use it.
- Next: add a fit-to-pane default and a custom-width preview whose CSS viewport is independent of
  the host outline, zoom and inspector panes.
- Done when: changing the preview dimensions consistently toggles supported media queries,
  zoom scales authored lengths, and the viewer reports the active viewport and preserves a
  logical reading anchor with resources still offline.
- Related: app.scope.html.002, app.scope.html.006

### app.scope.html.008 — Open a web address typed in the Explorer breadcrumb

- Tags: #feature #dedup #ui #api #html #net
- Evidence: the breadcrumb is edited by hand and takes paths only. `HtmlView.setRemotePage`,
  `Http.FetchQueue` and the example `web1` already load a page and its resources.
- Next: give the page loader of `web1` a place that Scope and the example share, then accept an
  `http` or `https` address through one named `Core.Commands` operation that the breadcrumb, Lens
  and MCP invoke.
- Done when: a pasted address shows its page in the HTML viewer, the breadcrumb and that command
  reach the same operation, and a test drives it against a local server.
- Related: std.gui.html.044, app.scope.html.004

### app.scope.html.009 — Move between web pages as a reader expects

- Tags: #feature #robustness #ui #html #net
- Evidence: `web1` follows a link and keeps no history. It shows nothing while a page is on its
  way, and its address field keeps the address that was typed.
- Next: add back, forward, reload and stop as named commands, with a history that keeps the reading
  position of each page.
- Done when: links, redirects and history moves show the address of the page on screen and its
  title, a running load can be seen and stopped, and a failure says what failed: name resolution,
  connection, certificate, status or size.
- Related: app.scope.html.008

### app.scope.html.010 — State what a web page is allowed to do

- Tags: #design #security #ui #html #net
- Evidence: a remote page reads no local file and runs no script. Nothing yet says how long its
  cookies live, whether it can name hosts of the local network, or how a page read over `http` is
  told apart. Proposed and not yet decided: cookies stay in memory until Scope closes.
- Next: decide cookie lifetime, local-network requests from a public page, `http` pictures in an
  `https` page and the referrer sent, then write the policy beside the loader.
- Done when: each decision has a test, the reader can see whether a page came over HTTPS, and can
  clear what browsing kept.
- Related: app.scope.html.004, std.net.017

### app.scope.html.011 — Open and save what a link leads to that is not a page

- Tags: #feature #security #ui #html #net
- Evidence: `web1` answers any other media type with a message. Scope has viewers for images, PDF
  files and many other formats, which read files.
- Next: stream such a response to a bounded temporary file and open it in its viewer, with an
  explicit command to save it. Never run it.
- Done when: a linked picture or PDF opens in Scope from a web page, a large download shows its
  progress and can be cancelled, and nothing is written outside the temporary folder unasked.
- Related: std.net.020, app.scope.html.008

### app.scope.html.012 — Keep the HTML tools working on a web page

- Tags: #test #validate #ui #html #net
- Evidence: find, outline, information sheet, source view, printing and encoding facts of the HTML
  viewer were written for a file on disk; none was exercised on a page set by
  `HtmlView.setRemotePage`.
- Next: run each of them on a page from a local server and record what fails.
- Done when: each works on a web page or is visibly unavailable for it, with a test.
- Related: std.gui.html.048, app.scope.html.001
