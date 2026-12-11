# Swag Scope Archive Viewer Backlog

This backlog covers read-only archive browsing, member previews, and archive integrity.
Shared provenance and resource budgets for nested previews live in
[app.scope.viewers.md](app.scope.viewers.md).

### app.scope.archive.001 — Extend archive browsing to xz, zstd, 7z and RAR

- Evidence: the Archive and Explorer paths share a ZIP/ZIP64, ustar/PAX and GZIP reader. xz,
  zstd, 7z and RAR still route to binary identification. [Libarchive](https://github.com/libarchive/libarchive#supported-formats)
  handles compressed TAR through separate stream filters and supports 7z and RAR/RAR5.
- Next: wire Core's existing Zstandard decoder and add a bounded xz decoder, then reuse the
  entry model for 7z and RAR. Use a streaming filter when reading large compressed TAR files.
  Track whole-archive integrity checking in app.scope.archive.002.
- Done when: the new formats share entry provenance and the resource budget for nested previews
  and extraction. Solid and multi-volume variants report whether listing and member reads are
  available before beginning extraction.
- Related: app.scope.viewers.020, app.scope.archive.002, std.core.062

### app.scope.archive.002 — ZIP reading lacks a complete variant and integrity contract

- Evidence: ZIP verification inflates a whole member into memory and cannot observe cancellation
  during the inflater call. The generated ZipCrypto fixture verifies rejection before plaintext
  output. Split archives and unsupported methods already have separate rejection paths.
- Next: add incremental verification with aggregate resource limits and a cancellable Test Archive
  report. Decide whether to support ZipCrypto and AES in Swag.
- Done when: a full-archive check reports per-entry failures with cancellation and aggregate
  resource bounds, identifies unsupported and encrypted variants precisely, and preserves member
  provenance. Include a variant matrix for data descriptors, central/local header reconciliation
  and supported methods.
- Related: app.scope.viewers.020, app.scope.viewers.009

### app.scope.archive.003 — Read GZIP members incrementally and preserve their boundaries

- Evidence: `Zip.decodeGzip` treats the last eight bytes as the sole trailer. Member previews of
  TAR.GZ call `decodeGzipFile` again, rebuilding the complete expanded stream for each selection.
  [RFC 1952](https://www.rfc-editor.org/rfc/rfc1952#section-2.2) defines a GZIP file as a series
  of members, each carrying its own trailer.
- Next: replace the private gzip decoding with Core's shared member-aware reader, then back
  repeated TAR reads with a bounded spool or index once Core exposes incremental output.
- Done when: concatenated members and TAR records crossing member boundaries browse and verify,
  integrity errors identify the affected member, and revisiting an entry does not inflate the entire
  archive again under the shared scratch budget.
- Related: app.scope.archive.002, app.scope.viewers.020, std.core.062

### app.scope.archive.004 — Show archive metadata and member capabilities before extraction

- Evidence: the embedded Archive panel shows Name and Size. Explorer's Details view already
  adds modified dates and compression bars. On the Libexpat 2.7.3 release ZIP, Xarchiver shows
  each member's exact original and compressed sizes, savings, method and permissions in the
  listing. `ZipEntry` also carries the sizes, method and flags that Scope can expose.
  [Release ZIP](https://codeload.github.com/libexpat/libexpat/zip/refs/tags/R_2_7_3)
- Next: publish the existing metadata through the member listing used by Archive and Explorer.
- Done when: members expose exact packed/raw sizes, method, permissions where recorded,
  encryption and verification status, with filterable failures and unavailable facts marked
  explicitly. Repeated paths retain
  distinct member identities during selection, preview and explicit extraction.
- Related: app.scope.archive.002, app.scope.viewers.020

### app.scope.archive.005 — Cover common package and alternate archive families

- Evidence: `.bz2`, `.tbz2`, `.cab` and `.msi` are Binary selectors and the Archive reader has no
  cpio reader. [Libarchive](https://github.com/libarchive/libarchive#supported-formats) lists CAB,
  cpio and bzip2 filtering, covering formats commonly encountered in system packages and TAR files.
- Next: add bounded bzip2/TAR.BZ2, then cpio and CAB as independently tested archive readers.
  Evaluate MSI storage separately from CAB so an embedded cabinet is never mistaken for the
  complete installer.
- Done when: each added family lists real paths and supports bounded member preview and integrity
  reporting, and linked, sparse or installation-specific records that cannot be materialized are
  explicitly identified in the listing.
- Related: app.scope.archive.001, app.scope.archive.002

### app.scope.archive.006 — Identify link members and preview their targets as metadata

- Evidence: the Libexpat 2.7.3 release ZIP marks `README.md` as a symbolic link. Xarchiver
  shows the link type in its permission column. Scope gives the member a Markdown icon and opens
  the 15-byte link target `expat/README.md` as if it were the document body. The ZIP reader
  recognizes directories from flags and suffixes, and the TAR reader rejects link records.
  [Release ZIP](https://codeload.github.com/libexpat/libexpat/zip/refs/tags/R_2_7_3)
- Next: retain member kinds and target text from the ZIP and TAR readers and show them in the
  listing and preview alongside the original member path.
- Done when: ordinary files, directories and link kinds are visually distinct. A link preview
  explains its recorded target and open/extract capabilities without resolving host paths or
  quietly substituting an ordinary file for the archived link.
- Related: app.scope.archive.004, app.scope.viewers.020
