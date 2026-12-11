# Swag Scope PDF Viewer Backlog

Application integration for PDF reading and inspection. Parser, layout, and renderer work
lives in [std.gui.pdf.md](std.gui.pdf.md).

### app.scope.pdf.001 — A PDF the module cannot fully decode is shown as a failure, not as a page

- Evidence: `PdfDocument.Panel` forwards any load or render failure to `services.failed`, so one
  unsupported construct reads as a broken file rather than as a page with a gap. Engine coverage
  gaps live in [std.gui.pdf.md](std.gui.pdf.md).
- Next: once std.gui.pdf.002 lets `loadPage` return a partial page with limitation records, draw
  the decoded part and show each limitation as localized text beside the page instead of failing
  the viewer; never execute an embedded action or offer form filling.
- Done when: the viewer draws the part of a page that decoded, states the construct it could
  not represent in localized text beside it rather than as a raw module error, and keeps page
  navigation working across a page it could only partly decode.
- Related: std.gui.pdf.002

### app.scope.pdf.003 — Restore historical selections and expose inert PDF link targets

- Evidence: successful search jumps across pages join the same history as bookmarks, resolved
  local links and typed page jumps. Back and Forward restore the page, point and zoom.
  The snapshots lack text selections, and same-page search reveals do not create history entries.
  The link click path accepts resolved local destinations and gives no explanation for unresolved,
  URI or unsupported annotations. [Pro Git PDF](https://github.com/progit/progit2/releases/download/2.1.450/progit.pdf)
- Next: capture relevant selections in PDF history and add passive inspection of unresolved and
  nonlocal annotation targets.
- Done when: returning through search and link history restores the selection saved at each
  position, and invalid or blocked annotation targets can be inspected without running actions.

### app.scope.pdf.004 — PDF pages cannot be rotated or viewed with box and geometry overlays

- Evidence: the viewer has no clockwise/counter-clockwise rotation. The shared `PdfView` lays out
  pages in a vector tile grid and reports page-space bounds for text selection and search; a
  rotation must keep each of those coordinate paths aligned without slowing the unrotated view.
  Crop/media/bleed box display, page-size readout, coordinate probe, and temporary crop-to-content
  view are also absent. [PDF.js](https://github.com/mozilla/pdf.js/blob/master/web/viewer.html)
  exposes both directions of non-destructive rotation in its viewer.
- Next: implement non-destructive per-document quarter-turn rotation in `PdfView`, including its
  page layout, vector and tile rendering, text selection, search bounds, thumbnails, and print
  behavior; keep the page-geometry overlays as a later step.
- Done when: rotation affects rendering, search bounds, selection, thumbnails, and print
  consistently, the unrotated view retains its current performance, and no command rewrites the
  PDF. A later geometry-overlay extension can expose page boxes and dimensions.

### app.scope.pdf.006 — PDF annotations, attachments, forms, layers, and signatures are hidden

- Evidence: engine tasks cover annotation appearance (std.gui.pdf.003) and optional content (std.gui.pdf.008), but the
  viewer has no read-only inventory for annotations, embedded files, AcroForm fields, layers,
  digital signatures, JavaScript actions, or security permissions. The viewer can export rendered
  page ranges, but cannot list or extract raw embedded images, fonts, or attachments.
- Next: define a safe document-components panel and add sections as the parser exposes each object
  family, beginning with annotations and attachments without executing actions.
- Done when: components link to page bounds or objects, attachment extraction is explicit and
  sanitized, embedded assets retain source provenance without silent conversion, signatures report
  cryptographic status and limits, layers can be toggled temporarily, form values are inspectable,
  and active content never runs.
- Related: std.gui.pdf.003, std.gui.pdf.008, std.gui.pdf.047, std.gui.pdf.048

### app.scope.pdf.007 — Prompt for a PDF password when authorization is required

- Evidence: the reader opens supported Standard revision 2–4 files with an empty password.
  A document requiring an entered password currently produces a terminal opening failure.
- Next: connect typed engine outcomes from std.gui.pdf.001 to a progressive credential request
  that distinguishes a missing password, a rejected password, and unsupported encryption.
- Done when: supported protected documents open after authorization, retry and cancellation leave
  the viewer in a stable state, available permissions are shown, and the password is confined to
  the active read and absent from app state and diagnostics.
- Related: std.gui.pdf.001, std.gui.pdf.050

### app.scope.pdf.009 — Add PDF region selection, magnification, and table export

- Next: add a bounded region selection and magnifier using the existing page transforms.
  Export selected text and table cells with exact source bounds and report ambiguous layouts.
- Done when: a reader can copy a region as an image, export a well-formed table as delimited
  text and navigate its exact source bounds, and see when the table structure cannot be inferred.
- Related: std.gui.pdf.039

### app.scope.pdf.010 — Expose facing pages and page-fit presentation

- Evidence: Scope's lens exposes continuous and single-page reading plus fit-to-page and
  fit-to-width zoom. [PDF.js](https://github.com/mozilla/pdf.js/blob/master/web/viewer.html)
  also exposes facing spreads with odd/even first-page placement and a full-screen presentation
  command.
- Next: connect the facing-page layout from std.gui.pdf.038 to the lens and reading state, then
  add an explicit full-screen, fitted page-turning command.
- Done when: either spread alignment can be chosen and restored for a document, page labels,
  bookmarks and search still address logical pages, and leaving presentation restores the
  preceding layout and reading position.
- Related: std.gui.pdf.038, app.scope.viewers.003

### app.scope.pdf.011 — Keep the reading position when choosing a PDF zoom preset

- Evidence: in continuous reading on the published Pro Git PDF, selecting 150% from the zoom menu
  while reading physical page 20 at 125% moved Scope to physical page 17. The PDF view retains the
  old scroll coordinates for preset zoom. [Pro Git PDF](https://github.com/progit/progit2/releases/download/2.1.450/progit.pdf)
- Next: use the current page and reading point to anchor zoom changes that have no pointer anchor.
- Done when: changing the preset keeps the reader at the same place in continuous and single-page
  layout, and pointer-centered zoom still follows the pointer.
