# Swag Scope PDF Viewer Backlog

Application integration for PDF reading and inspection. Parser, layout, and renderer work
lives in [std.gui.pdf.md](std.gui.pdf.md).

Reference product: [Okular](https://docs.kde.org/stable_kf6/en/okular/okular/index.html) and [Acrobat Reader](https://helpx.adobe.com/uk/acrobat/using/reading-pdfs-reflow-accessibility-features.html). It is feature evidence for this viewer, not a code or runtime dependency.

### app.scope.pdf.001 — Omitted PDF content is named in the sheet but not marked on the page

- Evidence: `loadPage(allowPartial: true)` keeps the readable part of a page and records each
  omitted image, inline image, form, font, annotation appearance or stretch of content stream
  with its cause. Scope draws the page, lists the omissions of the page in view in the
  Information sheet as localized text, shows one notice per document, and keeps the other pages
  reachable, including when a page cannot be read at all. Thumbnails use partial pages, while
  page export still fails on the first omission so a saved image never silently lacks content.
  The omission carries no page location, so nothing on the canvas shows where content is missing.
- Next: give `Pdf.PageOmission` the placement bounds of an omitted image or form when its
  transform is known and draw a quiet marker there, with the cause as its tooltip. Decide whether
  export should offer saving the partial page with a visible notice.
- Done when: the missing region of a partially decoded page is identifiable on the canvas, and
  export either reports or labels an omission in the saved image.
- Related: std.gui.pdf.002

### app.scope.pdf.003 — Restore historical selections and explain unresolved PDF links

- Evidence: successful search jumps across pages join the same history as bookmarks, resolved
  local links and typed page jumps. Back and Forward restore the page, point and zoom.
  The snapshots lack text selections, and same-page search reveals do not create history entries.
  The PDF context menu displays URI references and copies printable addresses as text. After
  Standard authentication, it also reads RC4 and AESV2 strings with a known owning object. On
  physical page 4 of Adobe’s ActionScript XMP programming guide, Scope previously displayed
  the link label with no address to copy. Okular and PDF.js recover the literal URI
  `http://adobe.com/devnet/xmp/` from annotation 432. Links whose encrypted string ownership
  is unavailable still lack an explanation, as do unresolved and unsupported annotations.
  [Adobe ActionScript XMP guide](https://raw.githubusercontent.com/adobe/XMP-Toolkit-SDK/7093513bd3caaad29da01db0f275d88a39d6bcc2/docs/ActionScriptAccessToXMP.pdf)
  · [Pro Git PDF](https://github.com/progit/progit2/releases/download/2.1.450/progit.pdf),
  [Adobe PDF Reference 1.6](https://raw.githubusercontent.com/adobe/dc-acrobat-sdk-docs/master/docs/pdfstandards/pdfreference1.6.pdf).
- Next: capture relevant selections in PDF history and describe unresolved and unsupported
  annotations. Preserve string provenance for compressed or repaired link objects. Expose the
  authored base URI alongside relative references.
- Done when: returning through search and link history restores the selection saved at each
  position, and invalid or blocked annotation targets can be inspected without running actions.

### app.scope.pdf.004 — Rotate PDF pages and inspect page geometry on the canvas

- Evidence: Information follows the current page and distinguishes its displayed size from the
  resolved `MediaBox` and authored or inherited `CropBox`. On the first page of Adobe's PDF
  Reference Manual, Scope and Poppler's `pdfinfo -box` report a 549 × 671 pt display,
  `MediaBox [0 0 612 792]`, and `CropBox [39 46 588 717]`. Fractional coordinates remain
  readable and copyable on the RISC-V ABI specification's 595.28 × 841.89 pt first page.
  Information also lists copyable `BleedBox`, `TrimBox`, and `ArtBox` when the page declares
  them. On physical page 1020 of the Adobe PDF Reference 1.5, Scope shows both authored boxes
  and retains `ArtBox [17.198 30.125002 405.802032 495.636017]` when copying. Poppler rounds those
  coordinates for display and also prints the `CropBox` fallback for the absent `BleedBox`.
  The engine already matches Poppler (`-cropbox`) on generated pages with a CropBox offset,
  inherited `/Rotate 180`, and a reversed negative MediaBox with `/Rotate -90` (mean pixel
  difference 1.3 to 5, antialiasing only). Scope still lacks interactive clockwise/counter-clockwise rotation, a coordinate probe,
  on-page box overlays, and a temporary crop-to-content view. PDF.js exposes both directions
  of non-destructive rotation.
  [Adobe PDF Reference 1.2](https://raw.githubusercontent.com/adobe/dc-acrobat-sdk-docs/master/docs/pdfstandards/pdfreference1.2.pdf)
  · [Adobe PDF Reference 1.5](https://raw.githubusercontent.com/adobe/dc-acrobat-sdk-docs/master/docs/pdfstandards/pdfreference1.5_v6.pdf)
  · [RISC-V ABI Specification v1.0](https://github.com/riscv-non-isa/riscv-elf-psabi-doc/releases/download/v1.0/riscv-abi.pdf)
  · [PDF.js](https://github.com/mozilla/pdf.js/blob/master/web/viewer.html)
- Next: implement non-destructive per-document quarter-turn rotation in `PdfView`, including its
  page layout, vector and tile rendering, text selection, search bounds, thumbnails, and print
  behavior; keep the page-geometry overlays as a later step.
- Done when: rotation affects rendering, search bounds, selection, thumbnails, and print
  consistently, and the unrotated view retains its current performance. Inspection can identify the
  effective page boxes, show their bounds and page-space coordinates on the canvas, and reset a
  temporary crop. These operations leave the PDF bytes intact.

### app.scope.pdf.006 — PDF components are listed but cannot be navigated, toggled or checked

- Evidence: Information lists the restrictions of an encrypted file, annotation counts by
  subtype and the text of commented annotations with their page, attachments with media type,
  size and page, form fields with kind and saved value, layers with their default state,
  signature fields as stored, a count of JavaScript actions that are never run, and the images of
  the page in view. **Extract Attachments** writes each embedded file under a sanitized original
  name with its stored bytes and **Extract Page Images** writes the page's DCT and JPX streams
  unconverted; both refuse to replace a file. On the repository's `inventory.pdf` the extracted
  JPEG matches Poppler's `pdfimages -j` byte for byte, and `pypdf` returns the same attachment
  bytes. Rows are text only: none links to the object's page bounds, and a layer cannot be toggled.
  Fonts are not listed or extractable, signatures carry no cryptographic status, and the
  inventory is read on the interface thread when the sheet first opens.
- On physical page 4 of the Little CMS 2.20 tutorial, the ICC v2 and v4 logos are separate
  106 × 106 JPEGs. Poppler's `pdfimages -j` recovers objects 145 and 146 as their original 4,257
  and 4,146 bytes, independently matched to the PDF's `/DCTDecode` streams. The original PDF has
  SHA-256 `c3fc9abce7833450b466ab1ce7335954ec8149366d11ade882d388524920b10f`.
  [Little CMS tutorial](https://raw.githubusercontent.com/mm2/Little-CMS/5fc56f3e989041e2e6d31cc6110839aa888ada5b/doc/LittleCMS2.20%20tutorial.pdf)
- Next: make annotation, field and image rows reveal their page bounds on the canvas, read the
  inventory on a worker for very large documents, let a layer be shown or hidden for the session
  once std.gui.pdf.008 applies visibility, and add a signature status that states which checks
  were and were not made.
- Done when: components link to page bounds or objects, signatures report cryptographic status
  and limits, layers can be toggled temporarily, and a document with tens of thousands of
  annotations opens the sheet without blocking the interface.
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

### app.scope.pdf.009 — Magnify PDF regions and export structured selections

- Evidence: Scope and Okular can copy a rectangle from a PDF as an image, as on the plot on
  page 3 of the MIT matrix-multiplication notes. Scope renders a rectangle within one page
  from the open PDF snapshot at display scale, bounded to 2048 pixels per dimension. A
  magnifier, multi-page regions, and export of the region's text or table cells remain open.
  [MIT course PDF](https://raw.githubusercontent.com/mitmath/18335/b04d12e294ea84895413e7d096eb7c72ea8b912d/notes/matmuls.pdf)
  · [Okular](https://okular.kde.org/)
- Next: add a magnifier using the page transforms and export selected text and table cells
  with exact source bounds. Report layouts whose table structure is ambiguous.
- Done when: a reader can magnify a region, export a well-formed table as delimited text and
  navigate its exact source bounds, and see when the table structure cannot be inferred.
- Related: std.gui.pdf.039

### app.scope.pdf.010 — Expose facing pages and present directly from a tiled workspace

- Evidence: the PDF Presentation command displays and turns one fitted page at a time in
  full screen when a single pane is visible. Leaving restores the prior page, point, zoom,
  and layout. Scope and Okular presented physical pages 3 and 4 of Julia Evans's PyCon 2015
  slides. PDF.js also exposes facing spreads with odd/even first-page placement.
  [PyCon 2015 slides](https://raw.githubusercontent.com/jvns/talks/master/2015-04-pycon/slides.pdf)
  · [PDF.js](https://github.com/mozilla/pdf.js/blob/master/web/viewer.html)
- Next: connect the facing-page layout from std.gui.pdf.038 to the lens and reading state.
  Allow presentation to take temporary focus from a tiled workspace and restore the previous
  pane arrangement on exit.
- Done when: either spread alignment can be chosen and restored for a document, page labels,
  bookmarks, and search still address logical pages, and presentation can return to a tiled
  workspace at the preceding layout and reading position.
- Related: std.gui.pdf.038, app.scope.viewers.003

### app.scope.pdf.012 — Compare conflicting PDF Info and XMP properties

- Evidence: Information presents PDF Info and selected UTF-8 XMP values in separate sections.
  On Adobe's PDF Reference 1.4, both Scope and Poppler report the XMP title, creator,
  description, and metadata date. Copying an XMP reading preserves its source value.
  **Export XMP Packet** writes the original decoded stream as `.xmp` without reformatting it.
  Scope and PDF.js recover all 4,040 and 2,009 bytes of the packets in the two parts of Adobe's
  XMP specification, respectively. Scope shows the packet size and accepts unfiltered or
  single-Flate packets within its 1 MiB inspection limit. The viewer reports packet-reading
  and export failures.
  [Adobe PDF Reference 1.4](https://raw.githubusercontent.com/adobe/dc-acrobat-sdk-docs/master/docs/pdfstandards/pdfreference1.4.pdf)
  · [Adobe XMP Specification Part 1](https://raw.githubusercontent.com/adobe/XMP-Toolkit-SDK/7093513bd3caaad29da01db0f275d88a39d6bcc2/docs/XMPSpecificationPart1.pdf)
  · [Adobe XMP Specification Part 2](https://raw.githubusercontent.com/adobe/XMP-Toolkit-SDK/7093513bd3caaad29da01db0f275d88a39d6bcc2/docs/XMPSpecificationPart2.pdf)
- Next: use the shared typed XMP reading from std.gui.pdf.018 to align corresponding properties,
  decode the packet's character encoding, preserve language alternatives and sequences, and flag
  disagreements. Offer direct inspection of the complete packet.
- Done when: a reader can identify each value's source and any disagreement, inspect the
  original packet, and open a file whose optional metadata is absent or unreadable.
- Related: std.gui.pdf.018
