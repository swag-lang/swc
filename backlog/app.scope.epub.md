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
  pre-recorded audio cues from EPUB 3 Media Overlays and follows their text fragments. A single
  return bookmark and the Back/Forward history last only while the book is open. EPUB 3 landmarks
  now appear separately from the table of contents in the book outline and open bound spine
  destinations. Marked local footnote and endnote references open only manifest-listed non-spine
  XHTML fragments marked as notes; Back/Forward restores the note and its exact referring passage.
  EPUB resume stores the chapter and source text offset in app-owned state and checks the opened
  file identity before restoring it; image-only chapters fall back to their saved pixel scroll.
  Extraction still prepares every package member before the first chapter is shown.
  Publication content stays read-only: Swag Scope will not write marks or notes into the book,
  and will not generate speech.
- Next: visually track the active text fragment during authored Media Overlay playback.
  Investigate resource-aware lazy extraction separately; only defer package members after relative
  CSS, image, font and footnote dependencies can be resolved safely.
- Done when: TOC, landmarks, previous/next, internal links, footnotes, stable app-owned EPUB
  resume, Back/Forward history and book-wide and chapter-scoped search work across a representative
  EPUB 2/3 corpus; Media Overlay playback follows and marks authored text cues without synthesizing
  speech; opening and reading never changes the EPUB.
- Related: app.scope.archive.001

### app.scope.epub.002 — EPUB needs paged layout and stable logical reading positions

- Evidence: the chapter reader offers compact, comfortable and wide default reading measures,
  plus zoom. A logical text location preserves the visible passage through those changes, while
  authored CSS keeps priority. There is no book-level paged/continuous-flow choice, line-spacing
  control. The shared resume state stores an EPUB chapter and source offset so it can return to the
  same text after reopen or reflow. The finer [[Gui.HtmlReadingPosition]] line fraction remains in
  memory only, and the shared pixel-scroll fallback still uses child paths. EPUB package default
  and per-spine rendition layout, XHTML fixed viewport dimensions (including device dimensions),
  and package progression direction are now retained in the read-only book model; no fixed or
  paged presentation is implemented yet.
  Calibre documents both paged and flow modes plus persistent locations; Thorium 3.5.0 documents
  fixed-layout and mixed fixed/reflowable improvements. Any restored position belongs to Swag's
  app-owned state and must never be written back to the EPUB.
- Next: add true horizontal fragmentation to the shared HTML layout as an EPUB opt-in. Start with
  normal block/inline text and use the existing line boxes as page-break points. The same fragment
  map must drive paint, hit testing, search, links and reading-position restore; preserve the
  current flow renderer pixel-identically by default. Keep tables, floats, positioned content,
  nested scrolling regions and oversized replacements in flow with a clear per-chapter reason
  until their fragmentation rules are covered. Then integrate Flow/Paged controls with TOC,
  landmarks, search, history and identity-checked app-owned resume; render fixed-layout pages to
  their declared viewport and authored aspect ratio. Keep EPUB bytes read-only.
- Done when: readers can choose fit-to-width flow or pages, adjust typography without corrupting
  authored content, and reopen at the same logical passage across window and theme changes.
- Related: app.scope.epub.001, app.scope.viewers.003
