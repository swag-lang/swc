# Swag Scope Binary Viewer Backlog

This backlog covers the structured, read-only report under
`apps/modules/swagscope/src/viewers/binary`. Format decoders turn bounded file bytes into a
hierarchical Field / Value / Offset / Meaning report with previews. Archive browsing lives in
[app.scope.archive.md](app.scope.archive.md).

Reference product: [010 Editor templates](https://www.sweetscape.com/010editor/templates.html). It is feature evidence for this viewer, not a code or runtime dependency.

### app.scope.binary.001 — Structured reports cannot be filtered by field semantics

- Tags: #feature #ui
- Evidence: the hierarchical text and regex filter has no explicit column scope, numeric or
  offset ranges, warning or row-kind predicates, or independent result list.
- Next: add typed predicates to `applyFilter` within the bounded report model.
- Done when: result counts and scopes are explicit, previous/next works independently from
  document search, ancestor paths stay visible, and clearing restores expansion and selection.

### app.scope.binary.002 — Report navigation has no address spaces or landmarks

- Tags: #feature #ui
- Evidence: the compact report menu jumps to a file offset through the shared
  `parseFileOffset` grammar and walks visited rows backward or forward. Format rows can display
  addresses, but navigation cannot accept an RVA or VA, enumerate archive members, sections or
  symbols as landmarks, resolve
  ambiguous mappings, or restore a separate expansion and scroll snapshot for each history entry.
- Next: define format-provided address spaces and named landmarks, then extend the file-offset jump
  and row history with those mappings and view-state snapshots.
- Done when: address parsing names its space, ambiguous mappings list choices, standard groups
  are jump targets, and history restores row, expansion, and scroll state.
- Related: app.scope.hexa.002

### app.scope.binary.003 — One report row cannot expose its exact raw bytes and decoded alternatives

- Tags: #feature #ui
- Evidence: a row has offset and length but selection only highlights text. There is no inline byte
  sample, endian/scalar reinterpretation, string decode, bit-field expansion, or safe handoff to a
  focused hexadecimal range.
  [File Viewer Plus 7](https://fileviewerplus.com/support/file_inspection) offers searchable raw
  text and hex views. Scope's decoded fields can provide the exact range and provenance for that
  kind of raw inspection.
- Next: use the byte-range selection contract in app.scope.hexa.002 to make Open in Hex reveal
  a field's exact bytes, then reuse that contract for the inline row inspector.
- Done when: exact bytes, length, endian-aware scalar forms, text candidates, flags/bits, and
  parent/child coverage are inspectable and copyable; large payloads stay lazy; and Open in Hex
  selects the same range.
- Related: app.scope.hexa.001, app.scope.hexa.002

### app.scope.binary.004 — Structured reports have no professional export formats

- Tags: #feature #memory
- Evidence: commands copy one line or the whole indented report as presentation text. There is no
  JSON/CSV tree export, selected-subtree export, schema/version marker, raw offset/length fields, or
  warning inventory suitable for automation.
- Next: define a stable report interchange schema separate from localized labels and stream it for
  the selected subtree or whole report.
- Done when: JSON preserves hierarchy and typed fields, CSV/TSV preserves one row per record,
  text remains localized, exports include format/version/source identity and warnings, and huge
  reports do not require a second in-memory copy.

### app.scope.binary.005 — Compare structured reports using format-specific identities

- Tags: #feature #design #ui
- Evidence: structured comparison aligns rows by ancestor labels and field labels. It cannot
  distinguish a moved section from unrelated content or apply a format-specific offset policy.
- Next: define stable field and section identities for PE, ELF and Mach-O before widening to
  symbols, resources, chunks and archive entries.
- Done when: paired reports distinguish added, removed, changed and moved rows, optionally ignore
  irrelevant offsets, retain a path to the raw bytes, and respect their comparison budget.
- Related: app.scope.hexa.003

### app.scope.binary.006 — Parser damage and suspicious structures are not summarized as findings

- Tags: #feature #security #robustness #ui
- Evidence: readers can emit local meanings and truncated states, but there is no severity model,
  consolidated warning list, overlapping-range check, impossible-count/budget report, checksum
  status, or link from a finding to its row and bytes. AR object decoding checks the member's
  loaded range before adding COFF fields. The Debian `hello` package contains a four-byte
  `debian-binary` member, whose report retains its AR metadata and skips object decoding.
  [Debian hello 2.10-3 amd64](https://deb.debian.org/debian/pool/main/h/hello/hello_2.10-3_amd64.deb)
- Next: introduce format-neutral Info/Warning/Error findings and common range/integrity validators,
  then let each format contribute checks.
- Done when: malformed but readable files keep their partial report, every recovery is listed,
  findings link to rows and byte ranges, resource limits are distinguished from corruption, and
  clean files state which checks ran.

### app.scope.binary.007 — Executable reports stop before dependency and symbol analysis

- Tags: #feature #security #ui
- Evidence: PE, ELF, Mach-O, COFF, and archives expose many imports, exports, sections, libraries,
  and symbols, but cannot demangle names, group dependencies, resolve forwarded/re-exported
  symbols, or map symbols to containing code/data. The report lacks a consolidated hardening
  view that relates format-specific flags to the executable's loader and memory protections.
- Next: add a shared symbol/dependency model with demangling and format-specific security-property
  findings, reusing exact report byte ranges.
- Done when: imports/exports can be filtered and grouped, common C++/Rust/Swift names demangle
  without losing originals, dependencies and forwarding are navigable, and security properties
  cite the fields from which they were derived.

### app.scope.binary.009 — Previews cannot be selected, enlarged, copied, or traced to their source

- Tags: #feature #ui #image
- Evidence: decoded ICO/SCC previews appear in a band, but they have no selection model, full-size
  view, metadata, source-range link, copy/save command, or indication that a preview was transformed.
- Next: make each preview a named report asset with source rows/ranges and a route into Image or the
  most appropriate viewer.
- Done when: all previews can be focused and compared, Open as Viewer preserves provenance,
  copy/save distinguishes raw from decoded output, dimensions/format are visible, and malformed
  previews cannot fail the parent report.

### app.scope.binary.011 — MP4 and Matroska containers are only identified

- Tags: #feature #dedup #conformance #video
- Evidence: the `Binary` viewer matches only the Matroska and `ftyp` signatures
  (`viewers/binary/document.swg`), while `std/video` already parses ISO-BMFF boxes and EBML
  elements for playback. [Bento4](https://github.com/axiomatic-systems/Bento4#included-applications)
  exposes the MP4 box hierarchy and track summaries. The [Matroska schema](https://github.com/Matroska-Org/matroska-specification/blob/master/ebml_matroska.xml)
  names the EBML elements and their allowed parents.
- Next: add bounded ISO-BMFF box and EBML element walkers as `Binary` format readers, reusing
  the `std/video` mp4 and matroska parsing where it exposes structure, then derive track summaries.
- Done when: the ISO-BMFF box tree, the Matroska EBML tree, and the track, codec, duration and
  resolution summaries are reported like any other structure.

### app.scope.binary.012 — SQLite table records and remaining catalog layouts are not inspected

- Tags: #feature #conformance #security
- Evidence: Binary reads the database header and walks the page-1 `sqlite_schema` b-tree.
  It lists UTF-8 objects whose schema records fit in a reachable page, with each object's
  name byte range, owning table and root page. The published Dive Sites Open catalog has
  14 objects and the Anime Mapping DB registry has 26 objects across two leaf pages.
  Large schema records stored partly on overflow pages, non-UTF-8 schema encodings, and
  table contents remain outside the current inspection.
  [Dive Sites Open](https://raw.githubusercontent.com/AndreiC79/dive-sites-open/de2fe957ab022543997a697da97d25b4165a8283/data/divesites.sqlite) ·
  [Anime Mapping DB registry](https://github.com/anime-db-project/anime-mapping-db/releases/download/v2026.12.08.70/mappings-registry.db.zst) ·
  [SQLite file format](https://sqlite.org/fileformat.html) ·
  [DB Browser for SQLite](https://github.com/sqlitebrowser/sqlitebrowser#what-it-is)
- Next: support bounded overflow and UTF-16 schema records, expose schema definitions as
  inert source text, and use the catalog root pages for bounded table record browsing.
- Done when: schema definitions and records can be browsed under explicit page, cell and
  overflow bounds. Counts distinguish complete scans from partial results, links identify
  the source bytes, and browsing states whether it includes the write-ahead log. The current
  inspection reads the main database file and labels WAL mode.

### app.scope.binary.013 — Certificates and keys are not decoded

- Tags: #feature #conformance #security
- Evidence: `.pem`, `.der`, `.crt`, `.cer` and `.p12` show base64 or bytes; the `Binary`
  viewer has no ASN.1 reader. [OpenSSL](https://github.com/openssl/openssl/blob/master/doc/man1/openssl-asn1parse.pod)
  exposes structural inspection of both PEM and DER inputs.
- Next: add a bounded DER TLV walker (unwrapping PEM base64 first) that produces the report
  tree, then an X.509 summary over it.
- Done when: an ASN.1 tree and a decoded X.509 summary — subject, issuer, validity, key, and
  extensions — are shown, with no validation claim of any kind.

### app.scope.binary.014 — A program database is only identified

- Tags: #feature #conformance
- Evidence: `.pdb` matches only the MSF 7.00 signature. The PE report already shows the CodeView
  GUID and age a PDB must match, and this repository writes PDBs (`std/modules/compiler/src/backend/native/pdb.swg`).
  [llvm-pdbutil](https://github.com/llvm/llvm-project/blob/main/llvm/tools/llvm-pdbutil/llvm-pdbutil.cpp)
  exposes the stream directory and named streams.
- Next: add an MSF reader that reports the superblock and stream directory, then decode the PDB
  info stream for its GUID and age.
- Done when: the MSF superblock, the stream directory, the named streams and the GUID/age that
  must match the image's CodeView record are reported by the `Binary` viewer.

### app.scope.binary.016 — Open compound file streams and extend directory allocation coverage

- Tags: #feature #conformance #security
- Evidence: Binary reads v3 and v4 Compound File Binary directories whose FAT references fit in
  the header and loaded prefix. It reports storage hierarchy, stored names, declared stream sizes
  and directory record offsets. The official 7-Zip 25.01 x64 MSI has 38 matching stream records
  in Scope and olefile, including the 496-byte SummaryInformation record at `0x001E7300`.
  For Windows Installer database roots, Scope displays decoded stream and table names. On the
  public 7-Zip 25.01 x86 MSI, `product.cab` and the table names agree with `msiinfo`. Copied reports
  preserve the stored spelling alongside each decoded name.
  The catalog leaves stream payloads untouched. Extended DIFAT and directories outside the bounded
  prefix report a limit. Olefile can also open streams and read property sets. The reader also
  opens regular and mini streams and lists a storage's children; Outlook `.msg` messages use it
  to read their MAPI properties.
  [7-Zip 25.01 release](https://github.com/ip7z/7zip/releases/tag/25.01) ·
  [olefile](https://github.com/decalage2/olefile#features) · [msitools](https://gitlab.gnome.org/GNOME/msitools) ·
  [Microsoft Compound File Binary specification](https://learn.microsoft.com/en-us/openspecs/windows_protocols/ms-cfb/)
- Next: traverse extended DIFAT chains with explicit budgets and add bounded stream previews,
  property sets and read-only MSI table records.
- Done when: the catalog supports wider allocation layouts and a selected stream exposes the
  source sector ranges and an appropriate read-only viewer. Invalid or cyclic allocation remains
  bounded, and MSI inspection distinguishes installer tables from CAB payloads.
- Related: app.scope.archive.005, app.scope.binary.006, app.scope.binary.009

### app.scope.binary.017 — Inspect managed bytecode metadata in Java class and Android DEX files

- Tags: #feature #conformance
- Evidence: `.class` and `.dex` have Binary selectors and signatures, but no structural dispatch.
  [JADX](https://github.com/skylot/jadx#readme) inspects both JVM classes and DEX entries from
  standalone files and archives.
- Next: read class/DEX headers, constant pools and section maps, followed by type/member tables
  and bounded reference resolution.
- Done when: users can locate declared types, members, annotations and referenced records, jump
  to their raw bytes, and inspect unaffected records when a table or reference is malformed.
- Related: app.scope.binary.002, app.scope.binary.006, app.scope.hexa.019

### app.scope.binary.018 — Inspect XZ stream metadata and block ranges

- Tags: #feature #conformance #archive
- Evidence: Binary identifies the published XZ Utils 5.8.1 release TAR.XZ by its signature.
  XZ Utils lists one stream and one block, 1,461,872 packed bytes, 11,571,200 declared
  decoded bytes, and a SHA-256 block check. The block occupies `[12, 1461844)`. Its
  header records LZMA2 with a 16 MiB dictionary, and the stream Index and footer have
  valid metadata CRCs.
  [XZ Utils 5.8.1 release TAR.XZ](https://github.com/tukaani-project/xz/releases/download/v5.8.1/xz-5.8.1.tar.xz) ·
  [XZ file format](https://github.com/tukaani-project/xz/blob/v5.8.1/doc/xz-file-format.txt)
- Next: read bounded Stream Footer, Index and Block Header records. Report exact source
  ranges, declared decoded sizes, check identifiers, and supported filter parameters.
  Account for stream padding and concatenation within explicit report bounds.
- Done when: a complete XZ stream's metadata agrees with `xz --list --verbose`. The
  report names which metadata CRC checks ran and labels stored block checks separately.
  Malformed or incomplete indexes retain the signature and a bounded diagnostic.
- Related: app.scope.binary.006, app.scope.archive.001

### app.scope.binary.019 — Decode BSD AR member names and object byte ranges

- Tags: #bug #conformance #archive
- Evidence: the macOS arm64 NumPy 2.3.2 wheel contains `numpy/_core/lib/libnpymath.a`.
  Scope shows BSD markers such as `#1/36` as member names. GNU ar lists
  `meson-generated_ieee754.c.o` at a payload size of 2,424 bytes. The Scope group
  starts at `0x11FC`, the start of the stored name, while the object starts
  36 bytes later at `0x1220`. GNU ar lists four objects; the fifth AR record is
  the BSD `__.SYMDEF SORTED` symbol directory.
  [NumPy 2.3.2 macOS arm64 wheel](https://files.pythonhosted.org/packages/c4/2b/792b341463fa93fc7e55abbdbe87dac316c5b8cb5e94fb7a59fb6fa0cda5/numpy-2.3.2-cp311-cp311-macosx_11_0_arm64.whl) ·
  [GNU ar](https://sourceware.org/binutils/docs/binutils/ar.html)
- To reproduce, write the wheel's published library member with `unzip -p`, open
  those bytes in Binary, and compare the named object sizes with `ar tv`.
- Next: decode a bounded BSD name prefix, preserve its own byte range, and use the
  following payload range for object metadata. Label BSD symbol directory records
  as archive metadata. This work applies to the Binary report and byte inspection.
- Done when: the four names and object payload lengths agree with GNU ar, the
  reported offsets locate the same bytes, and malformed name lengths cannot shift
  the next member boundary.
- Related: app.scope.binary.003, app.scope.binary.005, app.scope.binary.006

### app.scope.binary.020 — Inspect the Android APK Signing Block and v2 signers

- Tags: #feature #conformance #security #archive
- Evidence: Scope Binary lists 1,584 ZIP entries from Fossify Calculator 1.4.0.
  The APK Signing Block at `[0x69B950, 0x69C950)` and its v2 signer are absent
  from the report. Android `apksigner verify --verbose --print-certs` verifies v2
  with one RSA-2048 signer. The DER certificate fingerprint independently matches
  the tool's SHA-256 digest. The 4,096-byte block precedes the central directory
  and is outside the ZIP entry list.
  [Fossify Calculator 1.4.0 APK](https://github.com/FossifyOrg/Calculator/releases/download/1.4.0/calculator-10-foss-release.apk) ·
  [Android APK Signature Scheme v2](https://source.android.com/docs/security/features/apksigning/v2)
- To reproduce, verify the published APK with `apksigner verify --verbose --print-certs`
  and view the same bytes in Scope Binary. A byte-identical `.lib` alias selects
  Binary directly for the comparison.
- Next: recognize the bounded APK Signing Block before the ZIP central directory,
  report scheme IDs and ranges, and expose v2 signer certificate fingerprints.
  Show stored metadata independently of signature verification.
- Done when: the block, pair and certificate ranges resolve to their original
  bytes, v2 signer fingerprints agree with the reference tool, and unknown pair
  IDs and malformed lengths yield bounded readings.
- Related: app.scope.binary.003, app.scope.binary.006, app.scope.binary.013, app.scope.archive.002

### app.scope.binary.021 — Inspect ISO 9660 volume and El Torito boot metadata

- Tags: #feature #conformance #archive
- Evidence: Archive lists the files of an ISO 9660 image, but `Binary` recognizes neither
  its volume descriptors nor its boot catalog. On the published UEFI Shell 2.2 26H2
  release ISO, `isoinfo` identifies ISO 9660 volume `UEFI SHELL 2.2
  26H2v2 RELEASE`, 10,895 logical blocks of 2,048 bytes, a root directory
  at LBA 29, and an EFI El Torito catalog at LBA 36. The primary volume
  descriptor occupies `[32768, 34816)`; the boot catalog occupies
  `[73728, 75776)`, and its default entry points to load RBA 6,649.
  [UEFI Shell 2.2 26H2 release ISO](https://github.com/pbatard/UEFI-Shell/releases/download/26H2/UEFI-Shell-2.2-26H2-RELEASE.iso) ·
  [ECMA-119 ISO 9660 specification](https://ecma-international.org/publications-and-standards/standards/ecma-119/)
- To reproduce, open the original ISO in Scope Binary and compare
  `isoinfo -d -i UEFI-Shell-2.2-26H2-RELEASE.iso` and `isoinfo -l -i`
  on the same image.
- Next: read the bounded volume descriptor sequence and root extent, then
  decode the El Torito boot record, validation entry and default boot
  entry. Report the source ranges and the unit of each block address.
- Done when: the volume name, block size, root extent and EFI boot catalog
  agree with the reference tool. Invalid descriptors or catalog entries
  yield bounded diagnostics. This entry covers Binary metadata inspection.
- Related: app.scope.binary.002, app.scope.binary.006

### app.scope.binary.022 — Stop GNU AR member names at the string-table delimiter

- Tags: #bug #conformance #archive
- Evidence: GNU `ar` 2.44 lists 16 object names in the published SDL 2.32.10
  MinGW x64 `libSDL2_test.a`. Thirteen use the GNU `//` string table at
  `[2368, 2654)`. Scope Binary joins adjacent names, displaying the first as
  `SDL_test_assert.o/.SD…`. Reference `/0` resolves to `SDL_test_assert.o`
  at `[2368, 2385)`, followed by a slash and line feed. Its object bytes
  already occupy the correct `[2714, 25134)` range.
  [SDL 2.32.10 MinGW SDK](https://github.com/libsdl-org/SDL/releases/download/release-2.32.10/SDL2-devel-2.32.10-mingw.tar.gz) ·
  [GNU ar](https://sourceware.org/binutils/docs/binutils/ar.html)
- To reproduce, read `SDL2-2.32.10/x86_64-w64-mingw32/lib/libSDL2_test.a`
  from the release with `tar -xOzf`, compare `ar tv libSDL2_test.a`, then
  open the same library in Scope Binary. The library SHA-256 is
  `ee7d7964f1ca27d3b24814c1391612a5ea3087a9e64e590529b61ae6a9770740`.
- Next: bound GNU decimal name offsets to the declared `//` table range
  and stop at its slash/line-feed delimiter. Preserve the raw reference for
  malformed offsets and unterminated entries, and keep member data ranges.
- Done when: all 16 object names agree with GNU `ar`, the 13 long-name
  payloads remain byte-identical to `ar p`, and an invalid or unterminated
  reference cannot read from the next member.
- Related: app.scope.binary.005, app.scope.binary.019

### app.scope.binary.023 — Show WebAssembly memory import limits

- Tags: #bug #conformance
- Evidence: in the published SQLite Wasm 3.55.0-build1 module, Scope Binary
  reports `env.memory` at `0x2E6` with an empty value. WABT `wasm-objdump`
  1.0.36 reports the first memory import with 128 initial and 32,768 maximum
  pages. Its flags occupy `[0x2F2, 0x2F3)`, its initial limit `[0x2F3, 0x2F5)`,
  and its maximum `[0x2F5, 0x2F8)`, where the next import begins.
  [SQLite Wasm 3.55.0-build1](https://registry.npmjs.org/@sqlite.org/sqlite-wasm/-/sqlite-wasm-3.55.0-build1.tgz) ·
  [WABT wasm-objdump](https://github.com/WebAssembly/wabt/tree/1.0.36#tools)
- To reproduce, read `package/dist/sqlite3.wasm` from the published tarball
  with `tar -xOzf`. Open `Sections → import → Imports` in Scope Binary and
  compare `wasm-objdump -x sqlite3.wasm` on the same module. The module's
  SHA-256 is `179b9ead9276152427a51ff88a9e670fb35a13ff432713f9fdf0a4788ecdb3b5`.
- Next: decode the minimum and optional maximum for ordinary 32-bit memory
  imports within the import section's declared range. Expose both in pages,
  associate each value with its LEB128 byte range, and preserve the next import.
- Done when: the SQLite memory limits and following import agree with WABT,
  an absent maximum is explicit, and a truncated descriptor cannot consume
  bytes outside the import section.
- Related: app.scope.binary.003, app.scope.binary.006

### app.scope.binary.024 — Show the Mach-O code signature byte range

- Tags: #feature #conformance
- Evidence: Scope Binary expands `LC_CODE_SIGNATURE` at `0x830` in the
  published fd v10.3.0 macOS ARM64 executable, showing only `cmd` and
  `cmdsize`. LLVM `llvm-objdump` 19.1.7 reports data offset `0x2CFD40` and
  size 23,184, placing the stored signature at `[0x2CFD40, 0x2D57D0)`.
  The two fields occupy `[0x838, 0x83C)` and `[0x83C, 0x840)`.
  [fd v10.3.0 macOS ARM64 release](https://github.com/sharkdp/fd/releases/download/v10.3.0/fd-v10.3.0-aarch64-apple-darwin.tar.gz) ·
  [LLVM llvm-objdump](https://llvm.org/docs/CommandGuide/llvm-objdump.html)
- To reproduce, read `fd-v10.3.0-aarch64-apple-darwin/fd` from the release
  with `tar -xOzf`. Expand `Load commands → LC_CODE_SIGNATURE` in Scope
  Binary and compare `llvm-objdump --macho --private-headers fd` on the same
  executable. Its SHA-256 is
  `14134aadba85ab2cfe4494d0f44253145f897b77a23fd4d7df2cb4929b53c786`.
- Next: decode the `dataoff` and `datasize` fields with their exact sources
  and expose the resulting file range. Treat the offset as slice-relative
  and keep the command and data reads within their declared bounds.
- Done when: the raw fields and data range agree with LLVM for the original,
  universal slices select their own signature bytes, and invalid ranges
  produce a bounded diagnostic. Signature decoding and verification remain separate.
- Related: app.scope.binary.003, app.scope.binary.006, app.scope.binary.013

### app.scope.binary.025 — Build the ZIP report from Core records

- Tags: #bug #refactor #dedup #conformance #archive
- Next: use `Compress.Zip` directory records and add the raw offsets the report needs.
- Done when: a ZIP64 archive shows its real sizes and counts, and an invalid DOS date is rejected.
- Evidence: `format.zip.swg` parses the directory again and reads only the ZIP64 offset.
- Related: std.core.087
