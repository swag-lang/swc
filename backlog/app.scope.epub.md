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
  nested scrolling regions and oversized replacements.
- Next: add a package-relative linked stylesheet fixture, then extend background and font resource
  handling. Add separate licensed CJK fixtures for vertical axes, ruby and page progression.
- Done when: stylesheet assets remain offline and package confined, supported faces and CJK
  passages render, select and search correctly, and unsupported paged content retains an explicit
  Flow fallback.
- Related: app.scope.epub.002, app.scope.epub.004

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
