# Swag Scope EPUB Viewer Backlog

EPUB book navigation, layout, and reading position.

### app.scope.epub.001 — Track EPUB print-page labels at the reading position

- Evidence: print-page list entries already select spine fragments through the outline. The
  viewer does not track inline `epub:type="pagebreak"` or `role="doc-pagebreak"` markers or
  indicate the print page currently in view. [Thorium Reader](https://github.com/edrlab/thorium-reader#readme)
  offers page-list navigation, and the [calibre viewer](https://manual.calibre-ebook.com/viewer.html#syncing-with-a-paper-edition-of-the-current-book)
  presents print-edition page numbers when supplied.
- Next: reconcile EPUB 2/3 page-list destinations and inline markers by spine item and fragment.
- Done when: the outline, direct page-label jump and active marker agree through scrolling,
  paginated reading and a chapter transition; missing or duplicate labels stay distinguishable.

### app.scope.epub.002 — Display EPUB fixed-layout spreads

- Evidence: `planSpreads` handles fixed-page hints and direction, but the panel still presents one
  spine item. The fixed-page view already uses a declared viewport. Flow and bounded horizontal
  pagination are available for suitable reflowable chapters.
- Next: display the planner's left/right pair without coupling logical spine positions to display
  slots. Add the first-page offset preference and per-spine rendition refinements.
- Done when: LTR and RTL spreads, single covers and mixed renditions retain their authored side,
  and links, search, resume and visit history still target the correct logical chapter and fragment.
- Related: app.scope.viewers.003

### app.scope.epub.003 — Highlight authored media-overlay cues during playback

- Evidence: the player follows a cue's fragment and its SMIL clip times. No active text range
  or chapter-scoped cue follows the playback state visually. EPUB specifies active classes for
  [Media Overlays](https://www.w3.org/TR/epub-33/#sec-overlay-docs).
- Next: resolve authored targets to rendered ranges, update the active range across play, pause,
  seek and chapter changes, and use an accessible fallback when the publisher supplies no styling.
- Done when: the highlight and position follow the supplied audio, missing audio and fragment
  targets explain themselves locally, and audio remains confined to the publication.

### app.scope.epub.004 — Load spine items and their resources on demand

- Evidence: `Book.load` scans qualifying chapters for optional viewports and notes, loads the
  Media Overlay catalogue, and extracts the package into a bounded temporary folder before
  opening the first chapter. Explorer cover extraction already reads a single entry.
- Next: separate package indexing from materializing a chapter; build a source resolver that
  confines chapter CSS, images, fonts, notes and audio to that publication.
- Done when: the initial chapter opens without scanning or extracting unrelated members, deferred
  chapter navigation and whole-book search still work with cancellation, and closing reclaims
  pending work and temporary resources.
- Related: app.scope.archive.001, app.scope.viewers.004

### app.scope.epub.005 — Preserve package styles and CJK typography

- Evidence: linked CSS loses its base for `background-image`; the view supports one centered,
  contained background image. EPUB fonts, line spacing control, vertical writing and ruby layout
  remain unavailable. Paged layout falls back to Flow for tables, floats, positioned content,
  nested scrolling regions and oversized replacements. In the published [Little Go Book EPUB](https://github.com/karlseguin/the-little-go-book/releases/download/latest/go.epub),
  Chapter 2's authored `h1 { font-size: 2em }` wraps across two oversized lines at 100% in
  Scope and fits on one line in [Foliate JS](https://github.com/johnfactotum/foliate-js). Both
  readers preserve the adjacent code's indentation and syntax colors. Scope resolves the `em`
  declaration after applying its own default heading multiplier. In [Pro Git](https://github.com/progit/progit2/releases/download/2.1.450/progit.epub),
  Foliate loads the published M+ 1mn face for the code block in “Branches in a Nutshell,”
  where Scope renders a system monospace fallback.
- Next: reduce that heading to a relative-size regression against the inherited font, then use
  a package-relative stylesheet fixture for background and font resources. Add separate licensed
  CJK fixtures for vertical axes, ruby and page progression.
- Done when: authored relative font sizes resolve against the inherited size, stylesheet assets
  stay offline and package confined, supported faces and CJK passages render, select and search
  correctly, and unsupported paged content retains an explicit Flow fallback.
- Related: app.scope.epub.002, app.scope.epub.004, std.gui.html.027.

### app.scope.epub.006 — Keep named reading locations with the book's app state

- Evidence: resume stores a same-file spine, source offset and reading line. `Panel` holds one temporary return
  bookmark. [The calibre viewer manual](https://manual.calibre-ebook.com/viewer.html#bookmarks)
  documents multiple bookmarks and explicit reference locations.
- Next: store bounded named locations beside the existing EPUB resume state and define a copyable
  address based on a spine item plus fragment or content position.
- Done when: app-owned locations survive reopening and layout changes, resolve against the same
  publication, give a clear failure for stale positions and leave publication bytes intact.
- Related: app.scope.viewers.003

### app.scope.epub.007 — Surface declared publication accessibility

- Evidence: `BookMetadata` currently retains title, creators, language, publisher and date.
  [The calibre viewer](https://manual.calibre-ebook.com/viewer.html#accessibility-information)
  shows publisher-provided reading modes, features and accessibility hazards.
- Next: parse the package's declared accessibility summary, features, access modes and hazards
  with provenance and show them in the information sheet.
- Done when: a reader can distinguish declared features, missing declarations and explicit hazard
  statements, with fixtures for books supplying each of those cases.
- Related: app.scope.viewers.006, app.scope.viewers.007

### app.scope.epub.008 — Extend authored SVG publication covers beyond Calibre raster wrappers

- Evidence: Scope shows the two distinct JPEG jackets from the original releases of *A Byte of
  Python*, as Foliate JS does. The marked, first-spine Calibre XHTML keeps its authored SVG,
  including a single div wrapper, and fits the view box in the reading area. Relative raster
  references resolve inside the archive with a 2 MiB encoded limit and 16 megapixel decoded
  limit. Chapter navigation still follows the original spine.
  [Current EPUB](https://github.com/swaroopch/byte-of-python/releases/download/v84f4dd8d6f09836fa58226eaafe922b8a7baabc6/byte-of-python.epub).
  [Earlier EPUB](https://github.com/swaroopch/byte-of-python/releases/download/v6ce69980e7449fcd7f24c2b20bcc1eadde8779e9/byte-of-python.epub).
- Evidence: Scope still displays the package-declared PNG with a substitution notice for
  Pro Git 2.1.450. Foliate JS displays its authored SVG and local `xlink:href`.
  [Pro Git EPUB](https://github.com/progit/progit2/releases/download/2.1.450/progit.epub).
  [Foliate JS](https://github.com/johnfactotum/foliate-js).
- Next: support other publisher cover markers and SVG figures with vector details or
  captions. Preserve the XHTML and its intended viewport, and keep raster references inside
  the publication. Report unreadable or missing artwork in place.
- Done when: Pro Git displays its authored SVG without substitution, a vector cover with a
  caption renders without a declared raster, and missing artwork leaves the chapter readable
  with its original navigation.
- Related: app.scope.epub.004, std.gui.html.009.

### app.scope.epub.009 — Address whole-book reading locations independently of spine order

- Evidence: the reading line and outline now identify authored chapter and subsection names.
  On the same published [A Byte of Python](https://github.com/swaroopch/byte-of-python/releases/download/v84f4dd8d6f09836fa58226eaafe922b8a7baabc6/byte-of-python.epub),
  the reading line identifies “Basics” and “Functions.” The separate numeric jump addresses
  `ch. 9 / 27` and `ch. 12 / 27`; Foliate JS also states `19% · Loc 59` and `37% · Loc 115`.
  Within [Pro Git](https://github.com/progit/progit2/releases/download/2.1.450/progit.epub),
  “Branches in a Nutshell” and “Remote Branches” share `ch. 11 / 21`, but Foliate reports
  `16% · Loc 141` and `20% · Loc 175`.
- Next: expose a separate whole-book position derived from the logical reading anchor. Accept a
  visible location and supported authored titles in the jump while keeping the explicit spine
  ordinal for package-order navigation and books without usable contents.
- Done when: two passages in the same chapter have distinct jumpable locations that keep their
  meaning after font, display mode or column reflow.
- Related: app.scope.epub.001, app.scope.epub.006.
