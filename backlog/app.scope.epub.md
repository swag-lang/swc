# Swag Scope EPUB Viewer Backlog

EPUB book navigation, layout, and reading position.

### app.scope.epub.001 — EPUB chapter reading needs complete navigation

- Evidence: EPUB 2 NCX and EPUB 3 contents now expose authored titles, hierarchy and chapter
  fragments in the shared filterable outline. Internal spine links keep the chapter counter in
  sync. Zoom and column choices preserve the visible text passage; bounded Back/Forward history
  returns to that passage across chapter and fragment visits, through the lens or Alt+arrows.
  The information sheet counts the chapters and gives the title, authors, language, publisher
  and date of the package's Dublin Core metadata. Book-wide search now covers source text in each
  spine chapter, one chapter per incremental callback, and search results navigate to and highlight
  their chapter. A localized `chapter:`/`chapitre:` prefix limits results to the chapter currently
  displayed; `book:`/`livre:` returns to book-wide search. The shared case, whole-word and regular
  expression choices apply to either scope. Search jumps within the current chapter now add the
  passage left behind to Back/Forward history, just as cross-chapter jumps do. Chapters larger
  than 32 MiB or unreadable chapters are skipped with an explanation. The reader plays
  pre-recorded audio cues from EPUB 3 Media Overlays and follows their text fragments, but does
  not paint an active-cue highlight. Thorium 3.5.0 release notes list configurable highlight styles
  for authored Media Overlays; Swag's open gap is that visual cue marking, without synthesized
  speech. A single
  return bookmark and the Back/Forward history last only while the book is open. EPUB 3 landmarks
  now appear separately from the table of contents in the book outline and open bound spine
  destinations. Marked local footnote and endnote references open only manifest-listed non-spine
  XHTML fragments marked as notes; Back/Forward restores the note and its exact referring passage.
  EPUB resume stores the chapter and source text offset in app-owned state and checks the opened
  file identity before restoring it; image-only chapters fall back to their saved pixel scroll.
  A visit record retains whether that spine position was Paged, so Back/Forward can restore the
  prior mode after a fixed-layout chapter or a marked footnote. If the reader closes while a note
  is open, resume targets the referring spine passage; it never applies note offsets to the spine.
  Chapter-scoped search from a note also opens the matching spine chapter before revealing its
  source offset.
  Extraction still prepares every package member before the first chapter is shown.
  Publication content stays read-only: Swag Scope will not write marks or notes into the book,
  and will not generate speech.
  The navigation reader retains the EPUB 3 `toc`, `landmarks`, and `page-list` sections and the
  EPUB 2 NCX `navMap` and `pageList`; bound print-page labels appear after the reading-order
  outline and open their spine fragments; the outline's generic fragment matching can mark them
  while reading. EPUB 2/3 parser tests cover labels, local and external destinations and chapter
  binding; a complete EPUB viewer fixture covers the labels and destination. The EPUB declarations
  do not currently drive a dedicated print-page control. Thorium's
  [reading-location events](https://github.com/edrlab/thorium-reader/blob/009e66a1c7d429e5be009ead25f4261e3f604a9e/src/r2-xxx-js/r2-navigator-js/electron/common/events.ts)
  also report the nearest `epub:type="pagebreak"` or `role="doc-pagebreak"`; Swag currently relies
  on `page-list` entries and does not read those inline page-break markers.
- Next: compare the print-page list, inline page-break markers and active marking against competing
  readers and decide whether the existing outline is sufficient or a dedicated navigation
  affordance is needed.
  Visually track the active text fragment during authored Media Overlay playback. Investigate
  resource-aware lazy extraction separately; only defer package members after relative CSS, image,
  font and footnote dependencies can be resolved safely.
- Done when: TOC, landmarks, print-page navigation where declared, previous/next, internal links,
  footnotes, stable app-owned EPUB resume, Back/Forward history and book-wide and chapter-scoped
  search work across a representative EPUB 2/3 corpus; Media Overlay playback follows and marks
  authored text cues without synthesizing speech; opening and reading never changes the EPUB.
- Related: app.scope.archive.001

### app.scope.epub.002 — EPUB needs paged layout and stable logical reading positions

- Evidence: the chapter reader offers compact, comfortable and wide default reading measures,
  plus zoom. A logical text location preserves the visible passage through those changes, while
  authored CSS keeps priority. A book-level Flow/Paged choice is now available for supported
  reflowable chapters. Paged mode fragments ordinary block and inline text at line-box boundaries;
  tables, floats, positioned content, nested scrolling regions and oversized replacements stay in
  Flow with a localized chapter message. Page navigation and positions use logical text locations,
  and the EPUB stays read-only. Regression cases retain Paged positions through search, TOC and
  landmark navigation, footnotes, and fixed-layout history visits. Line-spacing control is still
  absent. Closing on a marked note saves the referring spine offset and uses it for the resume
  share instead of measuring the note document. The home now measures EPUB
  resume progress through [[Gui.HtmlView.readingProgress]], fixed pages contribute their chapter
  share, and paged resume points retain their page ordinal for display. Reopening restores the
  chapter, Flow/Paged mode and the app-owned source node, text offset and line fraction after
  checking the EPUB file identity; the runtime [[Gui.HtmlReadingPosition]] itself is never
  serialized. Identity changes reject the chapter, mode and location together. The shared
  pixel-scroll fallback for other viewers still uses child paths. EPUB package default and per-spine rendition
  layout, XHTML fixed viewport dimensions (including device dimensions), and package progression
  direction are retained in the read-only book model; the Paged transport uses RTL physical edge
  turns while keeping chapter, page and Next/Previous order logical. Fixed spine items now use
  their declared CSS viewport, fit inside the reading view without changing aspect ratio, and keep page bounds, hit
  testing, selections and search geometry in sync; zero/device dimensions follow the view size.
  Mixed books switch each spine item between that fixed viewport and the normal reflowing viewport.
  Fixed pages now use visual zoom with scrollable overflow, centered zoom and visible-target reveal;
  reflowable chapters keep the existing typography zoom. Their authored CSS width is no longer
  capped at the reflowable text measure; a 1440 × 1920 positioned-page golden and a real pointer
  click on a link beyond 680 px cover this case.
  EPUB-local stylesheets and images are confined to the extracted package root, with a sentinel test
  for a stylesheet attempting to read a neighboring file. The document point at the center remains
  stable to within one CSS pixel when a zoomed fixed viewport is resized; raster replacements
  remain clipped to the fixed CSS page after zoom and pan, and pointer hit testing still activates
  a link at the transformed document point.
  CSS `background-image:url(...)` now draws one local image centered and contained in its box,
  including a page background carried by `body`; the request stays offline and EPUB resource-root
  checks use the same image cache. It does not yet implement repeat, position, size, multiple
  layers, or the linked stylesheet's own base URL, so artwork referenced from an external CSS file
  may resolve relative to the XHTML instead. `HtmlView.appendExternalStyleSheet` parses linked CSS
  without retaining its filename, while the shared image cache resolves every URL from the XHTML
  directory. Preserve the stylesheet base on its background-image value while continuing to pass
  the package root to the safe local-resource resolver; changing the document base would also move
  ordinary `<img>` references. The book model now retains package `rendition:spread` and
  `rendition:orientation`, plus each spine item's `page-spread-left/right/center` hint. Parser
  fixtures cover text and attribute metadata, RTL progression, and conflicting side hints; the
  pure planner pairs hinted fixed pages by progression and declared spread preference. Tests cover
  LTR/RTL ordering, disabled/portrait spreads, reflowable boundaries, centered pages, odd tails and
  the first unhinted fixed page centered alone. The panel does not yet render pairs. Readium has a
  fixed two-page spread model: consecutive fixed resources pair as `left,right` in LTR and
  `right,left` in RTL, and its default first unhinted fixed resource is centered alone. This reader
  still presents one spine item at a time. The [EPUB
  3.2 package
  specification](https://github.com/w3c/epub-specs/blob/aa1e6fbb7ef8dfa5fc97822890f0c31d52ad0258/archive/epub32/spec/epub-packages.html)
  defines this metadata. Readium's
  [EPUBSpread](https://github.com/readium/swift-toolkit/blob/develop/Sources/Navigator/EPUB/EPUBSpread.swift)
  builder pairs consecutive fixed pages by hints and progression, with unpaired/cover pages shown
  alone. The current reader owns one HTML view and one logical spine index; a spread needs a
  separate left/right display pair so search, chapter links, resume, and visit history keep their
  existing logical spine positions. [Thorium 3.5.0 release notes](https://github.com/edrlab/thorium-reader/blob/v3.5.0/changelogs/CHANGELOG-v3.5.0.md)
  also document fixed-layout and mixed-layout improvements. The shared CSS parser ignores
  [`@font-face`](https://www.w3.org/TR/css-fonts-3/#font-face-rule), and HTML style resolution
  only selects system font families, so EPUB-declared embedded fonts currently fall back to a
  system face. The EPUB package spec's manifest declares
  font resources like other publication resources; supporting them needs safe package-root loading,
  the formats and obfuscation rules EPUB allows, and a stable lifetime for loaded faces. Any restored
  position belongs to Swag's app-owned state and must never be written back to the EPUB. The HTML
  property registry and layout also have no `writing-mode`, `text-orientation`, or
  `text-combine-upright` support. `ruby` and `rt` parse as generic inline elements without annotation
  placement, so vertical CJK EPUB typography cannot currently follow the [CSS Writing Modes 3
  model](https://www.w3.org/TR/css-writing-modes-3/).
- Next: integrate the planner into a separate left/right display pair while keeping search,
  navigation, resume and history tied to logical spine positions. Add a first-page offset preference,
  read per-spine rendition refinements, and cover deep links with tests and goldens. Extend
  CSS background images with stylesheet-relative URL resolution, positioning/repeat/size, and layered rendering; keep
  package-root confinement and offline loading, with fixtures for linked stylesheets. Then audit
  `@font-face` support against EPUB
  font resource requirements and add licensed embedded-font fixtures, package-root escape tests, and
  deterministic rendering goldens for supported formats. Audit vertical writing and ruby layout
  against EPUB examples, then model block/inline axes, vertical glyph orientation, ruby annotation
  placement, page progression, hit testing, and search geometry with CJK fixtures and goldens. Keep
  EPUB bytes read-only; do not add editing or speech features.
- Done when: fixed and reflowable chapters present according to their rendition metadata; readers
  can move between Flow and Paged where supported, navigate and resume at the same logical
  passage, and change reader typography without altering the EPUB.
- Related: app.scope.epub.001, app.scope.viewers.003
