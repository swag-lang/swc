# Swag Scope Archive Viewer Backlog

This backlog covers read-only archive browsing, member previews, and archive integrity.
Shared provenance and resource budgets for nested previews live in
[app.scope.viewers.md](app.scope.viewers.md).

### app.scope.archive.001 — Extend archive browsing to xz, zstd, 7z and RAR

- Evidence: xz, zstd, 7z, RAR, CAB and MSI are unsupported. The archive model can represent a
  GZIP member or a TAR.GZ tree and cap both input and expanded GZIP data at 256 MiB.
- Next: add bounded xz and zstd stream decoders, then reuse the existing entry model for 7z and RAR.
  Track whole-archive integrity checking in app.scope.archive.002.
- Done when: the new formats share entry provenance and the resource budget for nested previews
  and extraction. CAB and MSI are explicitly identified as unsupported until a reader is added.
- Related: app.scope.viewers.020, app.scope.archive.002

### app.scope.archive.002 — ZIP reading lacks a complete variant and integrity contract

- Evidence: ZIP verification inflates a whole member into memory and cannot observe cancellation
  during the inflater call. The generated ZipCrypto fixture verifies rejection before plaintext
  output. Split archives and unsupported methods already have separate rejection paths.
- Next: add incremental verification with aggregate resource limits and a cancellable Test Archive
  report. Decide whether to support ZipCrypto and AES in Swag.
- Done when: a full-archive check reports per-entry failures with cancellation and aggregate
  resource bounds, identifies unsupported and encrypted variants precisely, and preserves member
  provenance.
- Related: app.scope.viewers.020, app.scope.viewers.009
