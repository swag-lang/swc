# Swag Scope Archive Viewer Backlog

This backlog covers read-only archive browsing, member previews, and archive integrity.
Shared provenance and resource budgets for nested previews live in
[app.scope.viewers.md](app.scope.viewers.md).

Reference product: [7-Zip](https://www.7-zip.org/). It is feature evidence for this viewer, not a code or runtime dependency.

### app.scope.archive.001 — Extend archive browsing to large compressed TAR and streaming decoders

- Tags: #feature #conformance #memory #archive
- Evidence: Archive and Explorer share ZIP/ZIP64, Version 7 TAR, ustar/PAX, GZIP, Zstandard, bzip2 and
  xz readers, plus 7z, RAR, CAB, ISO 9660 and cpio listings (see app.scope.archive.005, .012 and .013).
  For the Libarchive 3.8.1 release TAR.GZ, Scope and GNU tar agree on 1,510 Version 7 member
  paths, modes and decoded sizes, and the 11,023-byte README payload. `.tar.zst`, `.tar.bz2` and
  `.tar.xz` support a 64 MiB input and 128 MiB expanded TAR; a bare `.zst`, `.bz2` or `.xz`
  shows its one decoded payload. On the RustDesk 1.4.0 Arch package, Scope and GNU tar agree on 124
  records and the 449-byte `.PKGINFO` payload. Compressed TAR members carry their own decoded
  size and the enclosing compression method.
  [RustDesk 1.4.0 release](https://github.com/rustdesk/rustdesk/releases/tag/1.4.0) ·
  [Libarchive 3.8.1 release TAR.GZ](https://github.com/libarchive/libarchive/releases/download/v3.8.1/libarchive-3.8.1.tar.gz) ·
  [Libarchive formats](https://github.com/libarchive/libarchive#supported-formats)
- Next: use streaming filters so compressed TAR files above the 64 MiB input and 128 MiB output
  limits can be browsed without decoding the whole stream into memory. Track whole-archive
  integrity checking in app.scope.archive.002.
- Done when: the new formats share entry provenance and the resource budget for nested previews
  and extraction. Solid and multi-volume variants report whether listing and member reads are
  available before beginning extraction.
- Related: app.scope.archive.002, app.scope.viewers.020, std.core.062

### app.scope.archive.002 — Decide which encrypted and split ZIP variants to support

- Tags: #feature #design #conformance #security #archive
- Evidence: preview, extraction and Test Archive compare ZIP local names, methods, flags, CRCs
  and sizes with the central directory. Bit 3 entries accept deferred local fields and validate
  signed or unsigned ZIP32 and ZIP64 descriptors at the end of the packed member. Test Archive
  checks stored and Deflate payloads with bounded scratch buffers, cancellation and individual
  results for repeated names. The existing per-entry size limit and 1 GiB packed-plus-unpacked
  archive test limit still apply. ZipCrypto, split archives and unsupported methods are rejected.
- Next: decide whether Swag should support ZipCrypto, AES and split ZIP files. If providing
  a decryption path, define password ownership and when authenticated bytes can be published.
- Done when: each selected variant has conformance inputs and reports invalid or unsupported
  framing before publishing any member bytes.
- Related: app.scope.viewers.020, app.scope.viewers.009

### app.scope.archive.003 — Reuse expanded TAR.GZ content across Archive reads

- Tags: #optim #dedup #memory #archive
- Evidence: Scope verifies each GZIP member through Core, and TAR records may cross GZIP
  boundaries. Explorer retains one expanded and indexed TAR.GZ revision up to 16 MiB under
  the shared preview budget. Larger archives and the embedded Archive panel can inflate the
  whole stream again when opening another entry.
- Next: use Core's incremental output for a bounded TAR spool or indexed replay shared by
  Explorer and the embedded Archive panel. Tie cached data and source coordinates to the revision.
- Done when: revisiting an entry reuses the decoded bytes or reads only the needed part of the stream
  under the shared scratch budget, and source changes invalidate stale offsets and data.
- Related: app.scope.archive.002, app.scope.viewers.020, std.core.062

### app.scope.archive.004 — Expose archive member integrity and capability status

- Tags: #feature #conformance #robustness #ui #archive
- Evidence: Explorer Details reads exact packed and unpacked bytes, compression methods and
  recorded POSIX permissions from member metadata. The archive information sheet exposes those
  values at compact widths. Explorer's Test Archive command adds the ZIP verification outcome
  to the selected member's information. The CRC-32 field describes the value stored in the container.
  [Libexpat 2.7.3 release ZIP](https://codeload.github.com/libexpat/libexpat/zip/refs/tags/R_2_7_3)
- Next: show verification state in the Explorer listing, cover integrity-capable non-ZIP containers,
  and show per-member encryption and readability before verification. Preserve each member's
  identity while filtering or inspecting archives with repeated paths.
- Done when: both listings distinguish recorded values, unavailable metadata and verified
  outcomes. Unsupported and failed entries can be filtered, and repeated member paths remain
  separately identifiable in selection, preview and explicit extraction.
- Related: app.scope.archive.002, app.scope.viewers.020

### app.scope.archive.005 — Cover common package and alternate archive families

- Tags: #feature #conformance #security #archive
- Evidence: Archive reads bzip2, TAR.BZ2, CAB (stored, MSZIP and LZX folders), ISO 9660 with Joliet
  names or Rock Ridge names, modes and symbolic links, and newc and odc cpio. The CAB and cpio
  fixtures were checked against cabextract and bsdtar. `.msi` stays a Binary selector, Quantum
  folders are listed but not decoded, multi-cabinet sets are refused, and RPM payloads (cpio inside
  GZIP, xz or Zstandard) are not entered from the RPM package.
  [Libarchive](https://github.com/libarchive/libarchive#supported-formats) lists CAB, cpio and
  bzip2 filtering, covering formats commonly encountered in system packages and TAR files.
- Next: add binary (old) cpio, ISO El Torito and UDF, and enter an RPM's payload through the cpio
  reader (app.scope.archive.011).
  Evaluate MSI storage separately from CAB so an embedded cabinet is never mistaken for the
  complete installer.
- Done when: each added family lists real paths and supports bounded member preview and integrity
  reporting, and linked, sparse or installation-specific records that cannot be materialized are
  explicitly identified in the listing.
- Related: app.scope.archive.001, app.scope.archive.002

### app.scope.archive.006 — Read legacy GNU TAR long-link records

- Tags: #feature #conformance #security #archive
- Evidence: the TAR reader accepts ustar symbolic and hard links and PAX `linkpath` overrides.
  The Libexpat 2.7.3 TAR.GZ records `README.md` as a symbolic link to `expat/README.md`.
  Legacy GNU TAR `K` records carry a long target before the link header and remain unsupported.
  [Libexpat 2.7.3 TAR.GZ](https://codeload.github.com/libexpat/libexpat/tar.gz/refs/tags/R_2_7_3) · [GNU tar archive format](https://www.gnu.org/software/tar/manual/html_node/Standard.html)
- Next: read a bounded GNU long-link record as metadata of the next link header. Check its
  precedence against PAX overrides and retain the existing record and archive end checks.
- Done when: GNU-format long targets appear in the same inert link preview, ordinary member
  boundaries stay correct, and extraction reports skipped links.
- Related: app.scope.archive.004, app.scope.viewers.020

### app.scope.archive.007 — Preserve extended TAR member modification dates

- Tags: #feature #conformance #archive
- Evidence: the PCRE2 10.46 release TAR.GZ records octal Unix seconds for files and
  directories. GNU tar and Scope can inspect these times through the member listing
  and information sheet. Scope leaves the date unknown when the field uses GNU
  base-256 or a PAX `mtime` override is present.
  [PCRE2 10.46 release TAR.GZ](https://github.com/PCRE2Project/pcre2/releases/download/pcre2-10.46/pcre2-10.46.tar.gz) ·
  [GNU tar archive format](https://www.gnu.org/software/tar/manual/html_node/Standard.html)
- Next: read signed GNU base-256 seconds and PAX decimal `mtime`. Define the
  available precision, handling of out-of-range dates, and precedence of global
  and per-member PAX values.
- Done when: the effective date is available in Details and member information
  for representable timestamps, missing and invalid dates remain unknown, and
  selected member dates and file content agree with an independent reader.
- Related: app.scope.archive.004, app.scope.archive.006

### app.scope.archive.008 — Browse nested Debian package contents in place

- Tags: #feature #conformance #ui #archive
- Evidence: Archive lists the outer members of Debian 2.x packages in read-only Details.
  On the Debian `hello` 2.10-3 amd64 package, GNU ar lists `debian-binary` (4 bytes),
  `control.tar.xz` (1,868 bytes), and `data.tar.xz` (51,020 bytes). The Debian marker
  reads `2.0`, and the member information shows the package version and source byte range.
  Inner TAR navigation still requires decoding from those bounded AR ranges.
  [Debian hello 2.10-3 amd64](https://deb.debian.org/debian/pool/main/h/hello/hello_2.10-3_amd64.deb) ·
  [Debian package format](https://manpages.debian.org/bookworm/dpkg-dev/deb.5.en.html)
- Next: give the existing bounded TAR readers a source view of the selected AR member,
  supporting uncompressed and already available codecs first. Track XZ expansion in
  app.scope.archive.001.
- Done when: the control and data collections can be browsed in place with truthful
  provenance, exact member lengths and an explicit status for unavailable inner codecs.
  Compare the same package against `dpkg-deb --info` and `dpkg-deb --contents`.
- Related: app.scope.archive.001, app.scope.archive.005

### app.scope.archive.009 — Use recorded UTC modification times in ZIP listings

- Tags: #bug #conformance #i18n #archive
- Evidence: the official curl 8.15.0 source ZIP records a DOS modification time of
  `2025-07-15 23:21:06` and an extended UTC modification time of `2025-07-16 06:21:07Z` in
  its central directory. For `.gitattributes` and the root directory, Info-ZIP shows
  `2025-07-16 08:21:07` in Europe/Paris. Scope reads the DOS fields and lists both entries
  under July 15. All 4,159 central-directory records contain the extended time.
  [curl 8.15.0 source ZIP](https://codeload.github.com/curl/curl/zip/refs/tags/curl-8_15_0) ·
  [Info-ZIP zipinfo](https://manpages.debian.org/bookworm/unzip/zipinfo.1.en.html)
- Next: read a valid modification value from the central-directory `0x5455` UTC
  field, apply the local time zone for display, and keep DOS as the fallback when
  that value is unavailable. Preserve stored seconds in member information.
- Done when: the listing date, modification sort and exact member information
  agree with the extended time in the selected zone. An absent or malformed
  extra field leaves the DOS date usable.
- Related: app.scope.archive.004, app.scope.archive.007

### app.scope.archive.010 — Browse Alpine APK v2 control and data sections

- Tags: #feature #conformance #archive
- Evidence: the publisher's chezmoi 2.75.0 Alpine package has two complete GZIP
  members. The control section holds `.PKGINFO` at source range `[0, 320)`.
  The data section occupies `[320, 17535173)` and begins with `usr/`.
  `gzip -t` checks both GZIP members' CRCs and sizes. GNU tar with `--ignore-zeros`
  lists the four TAR records. Scope's generic TAR reader stops at the first TAR end marker.
  The apk-tools v2 format describes the control and data sections and an
  additional signature section in signed packages.
  [chezmoi 2.75.0 Alpine package](https://github.com/twpayne/chezmoi/releases/download/v2.75.0/chezmoi_2.75.0_linux_amd64.apk) ·
  [apk-tools v2 format](https://github.com/alpinelinux/apk-tools/blob/7ebb2372048358b5a5580de5ae0f59f0644ec8e4/doc/apk-v2.5.scd)
- To reproduce, open the original package in Archive, run `gzip -t` on it,
  and pipe `gzip -dc` into `tar --ignore-zeros -tvf -`.
- Next: recognize Alpine v2 packaging from the GZIP/TAR sections and present
  the control and data entries with their
  source provenance. Preserve the Android APK ZIP route. Show any recorded
  signature and package checks as distinct metadata.
- Done when: the original package's control and data sections browse as shown
  by the independent reader, and Archive distinguishes GZIP integrity from
  any package-level check it actually performs.
- Related: app.scope.archive.002, app.scope.archive.003, app.scope.archive.005

### app.scope.archive.011 — Inspect RPM package headers and payload ranges

- Tags: #feature #conformance #security #archive
- Evidence: Scope displays the published nFPM 2.49.1 x86_64 RPM as unrecognized
  binary. RPM 4.20.1 reports package `nfpm`, version `2.49.1`, release `1`,
  architecture `x86_64`, and a GZIP-compressed CPIO payload. The source lead
  occupies `[0, 96)`, the signature header `[96, 356)`, the main header
  `[360, 2712)`, and the stored payload `[2712, 8257800)`.
  [nFPM 2.49.1 RPM](https://github.com/goreleaser/nfpm/releases/download/v2.49.1/nfpm-2.49.1-1.x86_64.rpm) ·
  [RPM v4 package format](https://github.com/rpm-software-management/rpm/blob/rpm-4.20.1-release/docs/manual/format_v4.md)
- To reproduce, open the original RPM in Scope and compare `rpm -qpi` and
  `rpm -qp --queryformat '%{PAYLOADFORMAT} %{PAYLOADCOMPRESSOR}\n'` on that file.
- Next: recognize the RPM lead and validate the two header tables and alignment.
  Show the package identity, compressor, signature header and payload ranges
  through a bounded read-only package view. Keep payload browsing under
  app.scope.archive.005.
- Done when: the package fields agree with RPM and every reported section
  resolves to the original bytes. Invalid table counts, types or offsets
  produce bounded diagnostics and stored signature metadata is labelled.
- Related: app.scope.archive.002, app.scope.archive.005

### app.scope.archive.012 — Extend RAR decoding beyond independent RAR5 members

- Tags: #feature #conformance #security #archive
- Evidence: Archive lists and reads stored RAR4 and RAR5 members. Independent, unencrypted,
  single-volume RAR5 members with method 1–5, algorithm version 0 and a recorded CRC-32 use the
  bounded LZ77/Huffman decoder. Packed and decoded members are capped at 256 MiB and the
  dictionary at 64 MiB. The decoder applies delta, x86 E8/E8E9 and ARM filters. Fixtures
  verified with UNRAR compare repeated text, x86, delta and ARM output byte for byte, and cover
  rejection of a bad member CRC, solid compression and encrypted member data.
  [RAR 5.0 archive format](https://www.rarlab.com/technote.htm)
- Next: cover solid history, split volumes, newer RAR compression variants and encrypted data.
  Add RAR4 compression, including its LZ and PPMd paths.
- Done when: each additional variant extracts to bytes whose recorded integrity check matches
  and whose content agrees with UNRAR, or reports the unavailable capability before publishing
  member bytes.
- Related: app.scope.archive.001, app.scope.archive.004

### app.scope.archive.013 — Cover the remaining 7z, xz, CAB and ISO variants

- Tags: #feature #conformance #archive
- Evidence: 7z reads single-chain folders (copy, LZMA, LZMA2, Deflate, bzip2) behind BCJ x86, PowerPC,
  ARM, ARM Thumb, SPARC, ARM64 and delta filters, with encoded headers and CRC-32 verification; xz
  reads delta and branch filter chains and verifies CRC-32, CRC-64 and SHA-256 checks. Not covered:
  7z PPMd, BCJ2, Zstandard and Brotli coders, AES encryption, multi-volume sets and multi-input
  folders; xz block sizes other than the filter chains above and the other check types; Quantum
  CAB folders; and CAB sets that span several files.
- Next: connect the Zstandard and Brotli decoders of Core, add PPMd and BCJ2 ones with their own vectors, then AES-256 7z headers once a
  password prompt exists, and the Quantum decoder.
- Done when: each variant extracts bytes whose recorded checksum matches, or reports the exact
  missing feature before extraction.
- Related: app.scope.archive.001, app.scope.archive.005, std.core.062

### app.scope.archive.014 — Explore embedded items through the standard viewers

- Tags: #feature #ui #image #office #archive
- Evidence: Explorer addresses retain a native root, its revision, and the indexed container
  members. An archive item can open in its own tab or a linked content pane, and the Explorer
  breadcrumb follows the parent containers. The archive worker publishes decoded members in
  read-only Core memory files for nested archive readers and ordinary stream and mapping consumers.
  The linked reader can step through the source listing and accept drops from it. One Explore
  Contents command, in the caption, the file menus and Lens, lists what a document holds as
  archive members: PE resources with whole icon groups, installer streams, Office pictures, mail
  and PDF attachments, embedded pictures, cover art, model objects and textures, and SCC chunks.
  The [format inventory and navigation contract](../docs/design/scope-containers.md) cover
  the rest of the viewer registry, including package parts, mail, PDF, media and model assets.
- Next: resolve sibling resources of individual archive members and persist the source
  address in session history. Keep actual file export and external application launches as
  explicit operations. Use SCC manifest references and roles to resolve additional typed
  chunks and their siblings. List the SVG outputs of notebooks, the content of text FBX files and
  the metafiles of older Office documents.
  Reuse ISO directory browsing and evaluate read-only VHD and NTFS adapters at the same
  boundary.
- Done when: one walkthrough opens a ZIP member, a DOCX image with its EXIF and GPS metadata
  when present, an SCC item, a PE icon and a file inside a disk image in their standard viewers.
  The breadcrumb and Back follow the same nested route, including across tabs. Reading does
  not require an extraction step. Export and external opening follow each source's capabilities.

### app.scope.archive.015 — A thumbnail refused by a busy archive pool keeps its failure

- Tags: #bug #robustness #memory #concurrency #ui #archive
- Evidence: one GZIP member reserves 768 MiB of the 1 GiB of decode work a window shares, so two previews
  prepared together are enough to refuse the second one. The information sheet now tries again, but
  an Explorer thumbnail records `ThumbnailFailure.Limit` and shows "limit reached" until the folder is
  listed again.
- Next: use `ExplorerPreview.poolBusy` in the Explorer to requeue the entry when a preview releases its work.
- Done when: a folder view over several GZIP members shows every thumbnail, whatever the order of the workers.

### app.scope.archive.016 — Walk MP4 and Matroska with the Audio readers

- Tags: #refactor #dedup #audio #video #archive
- Next: replace the private box and EBML walkers of `contents.media.swg` and use the format
  detectors of Pixel and Audio for extracted names.
- Done when: the archive view has no container parser of its own for these formats.
- Evidence: the Audio readers are public and already shared with Video.
- Related: std.core.090
