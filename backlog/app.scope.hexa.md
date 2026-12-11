# Swag Scope Hexadecimal Viewer Backlog

This backlog covers the read-only hexadecimal viewer under
`bin/apps/modules/swagscope/src/viewers/hex`. The grid reads local files in bounded windows. See
[app.scope.md](app.scope.md) for window and document lifecycle work and
[app.scope.viewers.md](app.scope.viewers.md) for shared viewer contracts.

The grid uses a 256 KiB resident window aligned to 64 KiB, 64-bit offsets,
proportional whole-file scrolling, mouse and keyboard selection, a named 1 MiB clipboard bound,
expression-based absolute, named, percentage, decimal, and caret-relative jumps (including Hex
base and bookmark origins), fitted or fixed row widths, and
8/16/32/64-bit signed, unsigned, hexadecimal, binary, octal, and floating-point readings in either
byte order. Streamed search
accepts hexadecimal byte/nibble wildcards, exact UTF-8, and the active scalar, marks all visible
occurrences. At the exact caret, the scrollable inspector also shows signed and unsigned
64-bit integers and binary64 in the active byte order, independent of grid representation.
The lens copies each available reading.

### app.scope.hexa.001 — Extend the hex inspector with timestamp and color readings

- Evidence: timestamp readings cover the FAT date/time pair and Windows FILETIME. Color readings
  cover file-order RGBA8. The footer already shows the selection start, end and length.
  [ImHex](https://github.com/WerWolv/ImHex#features) offers timestamp visualization.
- Next: add named Unix epoch seconds/milliseconds and common packed color readings such as
  RGB565, using exact source bytes independently from the grid grouping.
- Done when: each new reading describes width, byte order and epoch or channel order. Invalid
  values are explicit and each available reading is copyable.

### app.scope.hexa.002 — Synchronize Binary report selection with Hex byte ranges

- Evidence: Hex already builds structure tabs from `Binary.Document`, each tab selects its
  range, and the caret resolves a top-level group and supported scalar field in the local
  inspector. The separate Binary report and Hex grid do not share selection, overlap resolution
  or address translation.
- Next: reuse the existing report ranges in a shared selection contract across viewers, and
  define precedence for overlapping and nested fields.
- Done when: selecting a structured field reveals and marks its byte range in hexadecimal,
  placing the hexadecimal caret selects the narrowest owning field, nested fields remain
  distinguishable, and PE/ELF/Mach-O views can name file offset plus relevant RVA/VA addresses.
- Related: app.scope.hexa.019

### app.scope.hexa.003 — Compare byte ranges with insertion alignment and bounded input

- Evidence: whole-file comparison aligns formatted 16-byte lines and limits either input to
  8 MiB. A byte insertion can shift all following rows, and the model cannot compare regions.
  [Hex Fiend](https://github.com/HexFiend/HexFiend#features) shows differences between binary files
  with synchronized views.
- Next: design a bounded byte-difference stream for two ranges and project the first differing
  block into synchronized grids. Keep the existing difference band and navigation.
- Done when: two files or regions can be compared, insertions/deletions align at byte granularity,
  differing blocks are selectable, and navigation stays bounded on multi-gigabyte inputs.

### app.scope.hexa.004 — Persist named hexadecimal range bookmarks

- Evidence: Hex keeps one session-local offset. [ImHex](https://github.com/WerWolv/ImHex#features)
  has named, colored range bookmarks with comments and jump commands.
- Next: extend the existing offset history and session-local bookmark with named ranges, color,
  notes, previous/next navigation, listing, export, and identity-checked restoration.
- Done when: range bookmarks retain their annotation and can be restored only for the matching
  file identity, with existing Back/Forward still returning to visited offsets.

### app.scope.hexa.005 — The text lane is ASCII-only

- Evidence: `Viewers.Hex.isPrintable` accepts only bytes `0x20..0x7E`; every other byte becomes a dot. The
  lane cannot decode UTF-8, UTF-16/32, Windows/OEM pages, or EBCDIC, and selection has no way to
  associate a multi-byte character with its source bytes.
- Next: introduce a text-lane decoder contract that consumes a bounded row window and maps every
  rendered character back to an exact byte range.
- Done when: ASCII, Windows-1252, OEM, UTF-8, UTF-16/32 LE/BE, and EBCDIC can be selected;
  invalid sequences and control characters are visible; selection, copy, and search use the same
  encoding; and multi-byte characters highlight all contributing bytes.

### app.scope.hexa.007 — Scrolling can perform synchronous file I/O during paint

- Evidence: `Viewers.Hex.GridView.onPaint` calls `Document.ensure`; crossing a resident-window boundary
  can seek and read 256 KiB on the GUI thread. Local SSD tests hide the stall, while slow disks,
  removable media, and network shares can block input and painting.
- Next: add cancellable background prefetch for the visible window and its immediate neighbors,
  with a stable placeholder while a requested range is pending.
- Done when: painting never waits for file I/O, sequential scrolling normally hits prefetched
  data, distant jumps retire obsolete reads, progress/error presentation is shared with the host,
  and resident memory remains explicitly bounded.

### app.scope.hexa.008 — External file changes can make offsets and search results stale

- Evidence: `Viewers.Hex.Document` records size at open, display and search use separate streams, and a
  later short read permanently fails that document instance. The host now detects stable metadata
  changes and reloads while retiring searches, but display, copy, search and analysis do not
  validate a shared file-version token around each operation. A read can therefore fail before
  the asynchronous watcher confirms a change, without distinguishing that race from a read error.
- Next: connect the host identity/version contract to bounded checks around display, copy,
  search and analysis, with retryable-change status distinct from permanent read failure.
- Done when: external change is detected, stale matches and interpretations are invalidated,
  reload can preserve a still-valid offset, truncation never presents old bytes as current, and the
  user can distinguish retryable change from a genuine read failure.
- Related: app.scope.viewers.005

### app.scope.hexa.010 — Configure hex grid grouping and address presentation

- Evidence: row width is auto or 8/16/32/64 bytes. Raw-byte grouping is fixed at eight, and
  changing scalar width also changes the visual grouping.
- Next: make row width and visual grouping independent of scalar interpretation. Persist
  presentation alongside byte order and font scale.
- Done when: bounded custom row widths, 1/2/4/8/16-byte groups, sector or structure separators,
  address radix and control-character style remain readable at the minimum window size.

### app.scope.hexa.011 — Copy is capped text, not bounded binary interchange

- Evidence: copy materializes at most the first 1 MiB and emits spaced hex, printable ASCII with
  dots, or the visible dump. There is no raw-byte clipboard form, streamed save-selection path,
  source literal, encoded export, or direct copy of the selection length. The lens already
  copies the caret offset, active interpreted value and individual readings.
- Next: split small clipboard representations from a streamed selection-export operation.
- Done when: the viewer can copy range length, raw bytes where the platform clipboard supports
  them, C/C++/Swag arrays, escaped strings, Base64, Intel HEX, and
  Motorola S-record text; a selection of any size can be exported to a file without becoming
  resident; and every bounded clipboard command names its exact limit before execution.

### app.scope.hexa.012 — A proportional scrollbar gives no whole-file overview

- Evidence: the fixed-span scrollbar keeps every row reachable but shows no distribution of search
  matches, selections, bookmarks, differences, structures, or high-entropy regions. Search now
  marks every occurrence that lies in the visible grid, but there is no whole-file minimap.
- Next: define a downsampled, asynchronously produced overview model whose bins reference byte
  ranges rather than pixels.
- Done when: a compact minimap marks current viewport, selection, search results, bookmarks,
  comparison blocks, structured ranges, and optional entropy without loading the file or obscuring
  ordinary scrollbar interaction.
- Related: app.scope.hexa.003, app.scope.hexa.004

### app.scope.hexa.013 — Hexadecimal state is not restored

- Evidence: application serialization persists window, search, recent-file, and viewer-choice
  state, but not hexadecimal width, representation, endian, row layout, encoding, font size,
  caret, selection, scroll position, panels, or bookmarks.
- Next: separate global hexadecimal preferences from per-file session state and give the latter a
  file-identity guard.
- Done when: stable presentation preferences survive application restarts, reopening the same
  file restores its last useful position and panels, changed files do not inherit unsafe offsets or
  annotations, and state remains bounded across recent files.
- Related: app.scope.hexa.004, app.scope.hexa.005, app.scope.hexa.010, app.scope.viewers.003

### app.scope.hexa.014 — The custom-painted grid exposes no accessibility semantics

- Evidence: bytes, characters, caret, selection, and column headers are painted directly by one
  `Wnd`; no accessible grid, cell, value, or selection model is published.
- Next: determine the smallest `std/gui` accessibility contract a virtual binary grid needs and
  expose a bounded logical row around the caret through it.
- Done when: a screen reader can announce current offset, byte, decoded character, selection,
  column, and active inspector value; keyboard-only operation reaches every command; high-contrast
  themes retain caret and selection distinction; and virtualization does not materialize the file.
- Related: platform.portability.048, app.scope.viewers.007

### app.scope.hexa.015 — Selection is limited to one contiguous range

- Evidence: the grid stores one anchor and one caret, so it cannot represent rectangles or
  disjoint byte ranges.
- Next: define a bounded range collection and specify how rectangular row slices and independently
  added ranges share copy, export, caret and search-reveal behavior.
- Done when: rectangular selection addresses repeated row columns, multiple ranges copy and export
  in documented order, and commands identify whether they act on the primary range or the collection.
- Related: app.scope.hexa.001, app.scope.hexa.011

### app.scope.hexa.016 — Expose byte comparison and finish hexadecimal shortcuts

- Evidence: existing lens and popup actions include bounded copying, numeric presentation,
  bookmarks and analysis. File comparison is launched from the scene, without a Hex action for
  comparing the currently selected range.
- Next: expose the comparison from app.scope.hexa.003 alongside existing Hex lens actions and
  audit shortcut discoverability, remapping and disabled states for empty selections.
- Done when: comparison and analysis are available through normal viewer actions, the important
  commands have documented conflict-free shortcuts, and the document keeps most of the minimum
  surface.
- Related: app.scope.viewers.008, app.scope.hexa.003, app.scope.hexa.004

### app.scope.hexa.019 — There is no safe declarative binary schema for unknown formats

- Evidence: the `Binary` viewer contains curated compiled readers, but a reader cannot describe a
  private or experimental structure without changing and rebuilding Swag Scope. General-purpose
  tools such as [Kaitai Struct](https://github.com/kaitai-io/kaitai_struct#readme) define binary
  layouts declaratively for inspection.
- Next: design a deliberately read-only, deterministic schema model with integers, arrays,
  structures, unions, conditions, bounded loops, local endian, and placement at an offset; exclude
  native calls, network, writes, and unbounded execution.
- Done when: a local schema can parse on demand in bounded work, produces the common
  field/value/offset/meaning tree, colors exact hexadecimal ranges, reports resource limits and
  invalid reads, and never acquires authority beyond reading the open file.
- Related: app.scope.hexa.002

### app.scope.hexa.020 — Executable bytes cannot be disassembled

- Evidence: PE, ELF, and Mach-O structure readers identify executable regions, but the hexadecimal
  viewer cannot interpret a selected code range or use image metadata to choose architecture,
  address base, and section bounds.
- Next: define a read-only disassembly result contract over an explicit bounded range and evaluate
  which existing backend decoder can serve it without importing an editor or debugger.
- Done when: supported executable architectures disassemble selected bytes with file offset and
  virtual address, instructions navigate back to exact byte ranges, invalid opcodes advance safely,
  and no execution or process attachment is introduced.
- Related: app.scope.hexa.002

### app.scope.hexa.021 — Selected binary data has no domain visualizers

- Evidence: a raw selection cannot be previewed as pixels, palette entries, PCM samples, or a
  numeric series even though Swag Scope already ships reusable image, audio, and plot-capable
  primitives.
- Next: define a viewer-owned, read-only visualization request with explicit type, dimensions,
  stride, endian, and range limits; implement one bitmap and one numeric-plot consumer.
- Done when: bitmap/palette, PCM waveform, and numeric line/scatter views can visualize a
  selected range without copying the file, invalid dimensions fail locally, and every visualizer
  keeps its source range navigable.

### app.scope.hexa.022 — Existing hexadecimal guarantees lack boundary and interaction tests

- Evidence: slow-I/O behavior, external file-version changes, and accessibility have no
  deterministic test seam; `Viewers.Hex.Document` reads the file directly.
- Next: add the injectable range-reader seam with app.scope.hexa.007/app.scope.hexa.008, then test delayed completion and
  version changes without timing or filesystem races, and add accessibility coverage with app.scope.hexa.014.
- Done when: those remaining guarantees have deterministic focused tests, generated fixtures
  remain bounded on disk, and future feature entries add their own acceptance coverage instead of
  accumulating here.
- Related: app.scope.viewers.009

### app.scope.hexa.023 — Verify a calculated digest against an expected value

- Evidence: the range analyzer streams CRC, MD5, SHA and BLAKE2 results and the lens copies them
  with range coordinates. A user must compare them against a published digest outside Scope.
  [GNU Coreutils](https://www.gnu.org/software/coreutils/manual/html_node/cksum-common-options.html)
  supports checking expected digests as a distinct operation.
- Next: accept an explicitly pasted digest with an algorithm and byte range, reusing the existing
  streamed analyzer and verifying the file version before publishing the comparison.
- Done when: whole-file and selected-range verification distinguishes verified, mismatch,
  malformed or ambiguous input, stale file and interrupted analysis. It always displays the
  algorithm and exact range used and never opens a path from pasted text.
- Related: app.scope.hexa.008, app.scope.hexa.011

### app.scope.hexa.024 — Complete short signed readings and fit long scalar headlines

- Evidence: at byte zero of the published Airflow 3.1.3 pin icon, GHex 3.18.4 displays
  signed 8- and 16-bit values alongside unsigned readings. Scope's inspector omits the two
  signed rows although the grid can use those interpretations. The 20-digit PNG signature
  headline also runs past the edge of the wide inspector, while its individual u64 reading
  fits in the value column.
  [GHex](https://apps.gnome.org/GHex/) ·
  [Airflow source PNG](https://raw.githubusercontent.com/apache/airflow/3.1.3/airflow-core/src/airflow/ui/public/pin_32.png)
- Next: surface s8 and s16 at the exact byte under the caret and fit the scalar headline inside
  the available card width.
- Done when: s8 and s16 are individually copyable, s16 uses the active byte order and disappears
  when fewer than two bytes remain, and a full-width 64-bit scalar headline stays legible at
  the minimum width that shows the card.

---

## Deliberate boundary

Byte replacement, insertion, deletion, replace, undo/redo, save, raw-disk writing, and process-memory
writing are not missing hexadecimal features. Swag Scope is a read-only viewer; those operations
would create a different application and security model. Printing the hexadecimal dump remains the
shared viewer task app.scope.viewers.002 in [app.scope.viewers.md](app.scope.viewers.md).
