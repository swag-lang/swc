# Swag Scope EPUB Viewer Backlog

EPUB book navigation, layout, and reading position.

Reference product: [calibre viewer](https://manual.calibre-ebook.com/viewer.html) and [Thorium Reader](https://thorium.edrlab.org/). It is feature evidence for this viewer, not a code or runtime dependency.

## EPUB reader comparison

This focused comparison covers book reading and navigation. It excludes library management,
catalogues, sync services, conversion and editing features. Competitor editing, annotations and
TTS are comparison context only; none is a Swag Scope gap or target. Swag Scope's product gate
still requires bounded local reading in one executable with its own Swag implementation.

| Capability | Swag Scope | calibre E-book viewer | Thorium Reader 3.5.0 |
| --- | --- | --- | --- |
| Layout | Flow or Paged layout with three column widths and zoom; fixed-layout pages use their authored viewport and a mixed spine returns to Flow for reflowable chapters | User-selectable paged and flow modes | Supports fixed-layout EPUB and mixed fixed/reflowable publications |
| Navigation and locations | EPUB 2/3 contents, spine chapters, local links, whole-book and chapter search, and session Back/Forward. Same-file app state resumes at a chapter and source offset; pixel scroll is the fallback where no text offset exists | TOC, Back/Forward, remembered last position, EPUB-embedded bookmarks and percentage/reference location addresses | Persistent bookmarks and annotations; EPUB CFI import/export is listed in the 3.2.1 release notes |
| Publication marks | Swag Scope does not edit or annotate publication content; this is an intentional product boundary | Text highlights with notes and colors, a per-book highlights panel and library-wide browsing (competitor feature, out of scope for Swag Scope) | Bookmarks and annotations with JSON/HTML export, EPUB CFI support and named highlight colors (competitor feature, out of scope for Swag Scope) |
| Audio | Plays authored EPUB Media Overlay SMIL audio clips and follows their text fragments | TTS read-aloud using Piper or operating-system speech, with spoken word/sentence highlighting (comparison only; out of scope for Swag Scope) | Media Overlay playback and TTS fallback; configurable sentence/word highlights and playback-speed controls (TTS is out of scope for Swag Scope) |
| Accessibility | Does not present EPUB accessibility metadata as a reading feature | Displays declared EPUB accessibility information | Displays EPUB accessibility metadata and reports screen-reader support for the reading view |

## Reading work

Prioritize on-demand chapter and resource loading on large books (app.scope.epub.004).
The remaining reading work includes fixed-layout spreads (app.scope.epub.002), highlighting
authored Media Overlay cues (app.scope.epub.003), and CJK typography (app.scope.epub.005).

The comparison sources are the [calibre E-book viewer manual](https://github.com/kovidgoyal/calibre/blob/master/manual/viewer.rst),
[Thorium Reader 3.5.0 release notes](https://github.com/edrlab/thorium-reader/blob/v3.5.0/changelogs/CHANGELOG-v3.5.0.md),
and [Thorium Reader 3.2.1 release notes](https://github.com/edrlab/thorium-reader/blob/v3.2.1/changelogs/CHANGELOG-v3.2.1.md).
The Thorium notes record configurable Media Overlay/TTS highlighting, speech speed controls,
fixed-layout improvements, EPUB accessibility metadata and screen-reader fixes in 3.5.0; the
3.2.1 notes describe Media Overlay playback with TTS fallback and bookmark/annotation export.
Thorium's [current development package metadata](https://github.com/edrlab/thorium-reader/blob/develop/src/package.json)
identifies 3.6.0-beta.1; this comparison uses the versioned 3.5.0 release notes for verifiable
released-feature claims.
Calibre's manual documents paged/flow layout, persistent EPUB bookmarks and locations, search,
highlights and TTS read-aloud. Marks and speech are documented only to make the comparison clear;
they are not recommendations for Swag Scope. Reference products are feature evidence, not code or
runtime dependencies.

### app.scope.epub.001 — Track EPUB print-page labels at the reading position

- Tags: #feature #conformance #ui #html
- Evidence: print-page list entries already select spine fragments through the outline. The
  viewer does not track inline `epub:type="pagebreak"` or `role="doc-pagebreak"` markers or
  indicate the print page currently in view. [Thorium Reader](https://github.com/edrlab/thorium-reader#readme)
  offers page-list navigation, and the [calibre viewer](https://manual.calibre-ebook.com/viewer.html#syncing-with-a-paper-edition-of-the-current-book)
  presents print-edition page numbers when supplied.
- Next: reconcile EPUB 2/3 page-list destinations and inline markers by spine item and fragment.
- Done when: the outline, direct page-label jump and active marker agree through scrolling,
  paginated reading and a chapter transition; missing or duplicate labels stay distinguishable.

### app.scope.epub.002 — Display EPUB fixed-layout spreads

- Tags: #feature #conformance #ui #rendering #html
- Evidence: `planSpreads` handles fixed-page hints and direction, but the panel still presents one
  spine item. The fixed-page view already uses a declared viewport. Flow and bounded horizontal
  pagination are available for suitable reflowable chapters.
- Next: display the planner's left/right pair without coupling logical spine positions to display
  slots. Add the first-page offset preference and per-spine rendition refinements.
- Done when: LTR and RTL spreads, single covers and mixed renditions retain their authored side,
  and links, search, resume and visit history still target the correct logical chapter and fragment.
- Related: app.scope.viewers.003

### app.scope.epub.003 — Highlight authored media-overlay cues during playback

- Tags: #feature #conformance #ui #a11y #audio #html
- Evidence: the player follows a cue's fragment and its SMIL clip times. No active text range
  or chapter-scoped cue follows the playback state visually. EPUB specifies active classes for
  [Media Overlays](https://www.w3.org/TR/epub-33/#sec-overlay-docs).
- Next: resolve authored targets to rendered ranges, update the active range across play, pause,
  seek and chapter changes, and use an accessible fallback when the publisher supplies no styling.
- Done when: the highlight and position follow the supplied audio, missing audio and fragment
  targets explain themselves locally, and audio remains confined to the publication.

### app.scope.epub.004 — Load spine items and their resources on demand

- Tags: #optim #memory #startup #html
- Evidence: narration audio is prepared on the playback worker. Other resources and chapters
  still extract before the first chapter appears, and the worker checks every chapter for
  optional viewports, notes and Media Overlays. The HTML reader and whole-book search read
  the extracted entries from an in-memory `File.MemoryFolder`.
- Next: separate package indexing from materializing a chapter. Resolve local CSS and nested
  imports, images, fonts and notes within the same publication, applying a bounded
  cache and cancellation to materialization. Load the saved or requested chapter first.
- Done when: first content requires only package metadata and the selected chapter's resources.
  Deferred navigation, fixed spreads, note return, playback and whole-book search still work.
  Closing releases pending work and temporary resources, and failed resources are identified
  without blocking access to other chapters.
- Related: app.scope.archive.001, app.scope.viewers.004, app.scope.viewers.009

### app.scope.epub.005 — Preserve CJK typography and complete paged layout

- Tags: #feature #test #conformance #rendering #i18n #font #html
- Evidence: line spacing control, vertical writing and ruby layout are unavailable. Paged layout
  falls back to Flow for tables, floats, positioned content, nested scrolling regions and oversized
  replacements. Fonts published as WOFF2 fall back on the reader's own faces.
- Next: add separate licensed CJK fixtures for vertical axes, ruby and page progression.
- Done when: CJK passages render, select and search correctly, and unsupported paged content retains
  an explicit Flow fallback.
- Related: app.scope.epub.002, app.scope.epub.004, std.gui.html.027.

### app.scope.epub.006 — Keep named reading locations with the book's app state

- Tags: #feature #ui #html
- Evidence: resume stores a same-file spine, source offset and reading line. `Panel` holds one temporary return
  bookmark. [The calibre viewer manual](https://manual.calibre-ebook.com/viewer.html#bookmarks)
  documents multiple bookmarks and explicit reference locations.
- Next: store bounded named locations beside the existing EPUB resume state and define a copyable
  address based on a spine item plus fragment or content position.
- Done when: app-owned locations survive reopening and layout changes, resolve against the same
  publication, give a clear failure for stale positions and leave publication bytes intact.
- Related: app.scope.viewers.003

### app.scope.epub.007 — Surface declared publication accessibility

- Tags: #feature #ui #a11y #html
- Evidence: `BookMetadata` currently retains title, creators, language, publisher and date.
  [The calibre viewer](https://manual.calibre-ebook.com/viewer.html#accessibility-information)
  shows publisher-provided reading modes, features and accessibility hazards.
- Next: parse the package's declared accessibility summary, features, access modes and hazards
  with provenance and show them in the information sheet.
- Done when: a reader can distinguish declared features, missing declarations and explicit hazard
  statements, with fixtures for books supplying each of those cases.
- Related: app.scope.viewers.006, app.scope.viewers.007

### app.scope.epub.008 — Extend authored SVG publication covers beyond Calibre raster wrappers

- Tags: #feature #conformance #rendering #image #html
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

- Tags: #feature #ui #html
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

### app.scope.epub.010 — Reopen an EPUB flow at the line it was left on

- Tags: #bug #investigate #ui #html
- Evidence: in `tests/cases/functional/viewerresume.swg`, the flow position of
  `epub/navigation.epub` read after scrolling to 45% of the range in a 604 px tall view reports a
  fraction of 0 within its line, and 0.022 after the reopen: the source and text offsets match. A
  640 px tall view gives the same fraction both times. The test keeps the taller page.
- Next: find whether that scroll position falls between two lines, and which of the capture or
  the restore rounds it.
- Done when: the same scroll position is restored whatever the height of the view.

### app.scope.epub.011 — Orient EPUB covers as comic covers are

- Tags: #bug #dedup #rendering #image #html
- Next: share the cover reduction with the comic viewer, EXIF orientation included.
- Done when: a rotated JPEG cover is upright, with a test.
- Evidence: only the comic path applies the orientation.
