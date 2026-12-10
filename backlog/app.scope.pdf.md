# Swag Scope PDF Viewer Backlog

Application integration for PDF reading and inspection. Parser, layout, and renderer work
lives in [std.gui.pdf.md](std.gui.pdf.md).

### app.scope.pdf.003 — Put PDF page links and search reveals in navigation history

- Next: route local annotation links from `Reader.loadPageLinks` through the same navigation
  contract as `PdfDocument.Panel.showBookmark`. Record a search reveal as a jump and name
  unresolved targets in place.
- Done when: Back/Forward restores the page point and zoom after a link or search jump, and
  invalid targets remain visible.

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

### app.scope.pdf.009 — Add PDF region selection, magnification, and table export

- Next: add a bounded region selection and magnifier using the existing page transforms.
  Export selected text and table cells with exact source bounds and report ambiguous layouts.
- Done when: a reader can copy a region as an image, export a well-formed table as delimited
  text and navigate its exact source bounds, and see when the table structure cannot be inferred.
- Related: std.gui.pdf.039

### app.scope.pdf.004 — PDF pages cannot be rotated or viewed with box and geometry overlays

- Evidence: the viewer has no clockwise/counter-clockwise rotation. The shared `PdfView` lays out
  pages in a vector tile grid and reports page-space bounds for text selection and search; a
  rotation must keep each of those coordinate paths aligned without slowing the unrotated view.
  Crop/media/bleed box display, page-size readout, coordinate probe, and temporary crop-to-content
  view are also absent.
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
- Related: std.gui.pdf.003, std.gui.pdf.008

### app.scope.pdf.007 — Password-protected PDFs have no application interaction

- Evidence: std.gui.pdf.001 records that encrypted documents are refused, and the viewer result can only
  return a terminal failure string. There is no secure password prompt, retry policy, permissions
  summary, or credential lifetime decision.
- Next: extend progressive viewer opening with a credential request that never persists or logs the
  password, then connect it to the engine work from std.gui.pdf.001.
- Done when: empty and entered passwords can unlock supported encryption, cancellation returns
  to a stable viewer state, retry is bounded, permissions are shown, and secrets leave memory when
  the document closes.
- Related: std.gui.pdf.001
