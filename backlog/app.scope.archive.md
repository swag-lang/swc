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

### app.scope.archive.004 — Expose archive member integrity and capability status

- Evidence: Explorer Details reads exact packed and unpacked bytes, compression methods and
  recorded POSIX permissions from member metadata. The archive information sheet exposes those
  values at compact widths. The embedded Archive tree shows name and size. Its CRC field is the
  value stored in the container; listing a member establishes no verification outcome.
  [Libexpat 2.7.3 release ZIP](https://codeload.github.com/libexpat/libexpat/zip/refs/tags/R_2_7_3)
- Next: extend the embedded tree with sortable metadata and surface per-member encryption,
  readability and integrity state. Preserve each member's identity while filtering or inspecting
  archives with repeated paths.
- Done when: both listings distinguish recorded values, unavailable metadata and verified
  outcomes. Unsupported and failed entries can be filtered, and repeated member paths remain
  separately identifiable in selection, preview and explicit extraction.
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

### app.scope.archive.006 — List TAR links and preview their recorded targets

- Evidence: the TAR and TAR.GZ reader rejects a complete archive as soon as it encounters a
  ustar hard link or symbolic link. Its PAX reader preserves path and size overrides but ignores
  `linkpath`, which can carry the full recorded target.
- Next: accept both link record types, retain their recorded targets and apply PAX `linkpath`
  overrides. Use the existing archive metadata preview for these records and distinguish the
  two kinds in the listing and the information sheet.
- Done when: both kinds can be listed and inspected alongside their original member paths, and
  ordinary files remain readable and extractable. Link targets stay inert and extraction reports
  skipped links.
- Related: app.scope.archive.004, app.scope.viewers.020
