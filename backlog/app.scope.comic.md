# Swag Scope Comic Book Viewer Backlog

Read-only comic book navigation over image archive members. Archive format support belongs in
[app.scope.archive.md](app.scope.archive.md).

Reference product: [OpenComic](https://github.com/ollm/OpenComic). It is feature evidence for this viewer, not a code or runtime dependency.

### app.scope.comic.001 — CBZ has page turns but no complete comic reading modes

- Tags: #feature #ui #image #archive
- Evidence: `Viewers.Comic` lists image members in natural filename order and opens one page through
  `EmbeddedViewer`. Previous and next controls are available, and a lens option maps left/right
  keys to manga reading order. A clickable page counter accepts a one-based page number. A
  `ComicInfo.xml` at the root of the book, read through the DTD-free package scanner, gives the
  information sheet its title, writer, series, number, volume, penciller, publisher and year, and a
  `Manga` value of `YesAndRightToLeft` starts the book in right-to-left order. There is still no
  thumbnail index or multi-page reading layout. [OpenComic](https://github.com/ollm/OpenComic#features)
  offers double-page spreads and continuous webtoon scroll.
- Evidence: the comic plugin selects `.cbz` only. `Comic.Book` reads its members through the Scope
  `Archive.Zip`, which also reads RAR and other containers, but no `.cbr` book opens as pages.
- Evidence: on page 4 of the same downloaded 73-page Pepper&Carrot book, Scope and
  MComix 3.1.0 both reach the intended artwork. MComix also shows surrounding page thumbnails
  with page 4 selected. Scope shows the current page and page-turn controls without that index.
  [Downloaded Pepper&Carrot book](https://github.com/vincentarelbundock/pulpit/blob/f9f895850a3344345ad7efa96ee0f4131b2021e5/examples/peppercarrot.cbz)
- Next: add a bounded page index with thumbnails and stable positions, then single/spread/continuous
  layouts, right-to-left spreads, cover alignment and per-page fit/zoom. Open CBR through the same
  index, starting with the stored and independent RAR5 members Archive already reads; the other
  variants are app.scope.archive.012.
- Done when: thumbnail navigation restores stable page positions; single, spread and continuous
  layouts handle manga direction and tall pages; damaged or unsupported pages stay navigable and are
  named in place; page changes decode only the needed images. The same checks apply to CBR for the
  members Archive can decode.
- Related: app.scope.image.005, app.scope.viewers.003, app.scope.archive.001, app.scope.archive.012

### app.scope.comic.002 — Resume comic reading and keep page bookmarks

- Tags: #feature #ui #archive
- Evidence: the shared reading history restores the page and reading direction of an unchanged
  book left in progress. A replacement at the same path starts at the beginning with its own
  default direction. [OpenComic](https://github.com/ollm/OpenComic#features) also offers named bookmarks.
- Next: bind named bookmarks to archive members in the shared viewer-state contract.
- Done when: reopening an unchanged book restores its page and chosen direction, changed books
  only restore a page when its identity still matches, and bookmarks can be listed, opened, removed
  or forgotten with the book's progress.
- Related: app.scope.comic.001, app.scope.viewers.003

### app.scope.comic.003 — Navigate a panel-sized region without losing the page position

- Tags: #feature #ui #image
- Evidence: comic pages embed the Image viewer, so readers can pan and zoom an entire page.
  The comic command group has page turns and page jump only. [OpenComic](https://github.com/ollm/OpenComic#features)
  offers Guided View and a floating magnifier.
- Next: add a temporary region focus with a whole-page cue and deterministic stepping through
  visible regions in the chosen reading direction.
- Done when: keyboard and pointer can focus or advance through a wide and a tall page at a
  readable scale, the overview shows the current region, and returning to page view restores the
  previous fit and position.
- Related: app.scope.comic.001, app.scope.image.005

### app.scope.comic.004 — macOS resource forks in a CBZ are listed as comic pages

- Tags: #bug #robustness #image #archive
- Evidence: `Comic.Book.loadPages` keeps every non-directory member whose extension names an image,
  so `__MACOSX/._page.jpg` and other AppleDouble `._` members, which hold file attributes and no
  picture, count as pages and can be chosen as the cover.
- Next: leave `__MACOSX/` members and `._` file names out of the page list, with a fixture built in
  the test.
- Done when: the page count, the cover and page turns of such a book cover its real pictures only.
