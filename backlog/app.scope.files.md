# Swag Scope File Index Backlog

This backlog covers an instant search of file and folder names across whole volumes, in the
manner of [Everything](https://www.voidtools.com/support/everything/) on Windows and
[FSearch](https://github.com/cboxdoerfer/fsearch) on Linux. Scope keeps one compact index of every
name and its folder, fills it once, keeps it current from the operating system's change records,
and answers each keystroke from memory.

Searching names below the current folder by walking it stays in app.scope.024. Searching what
files contain stays in [app.scope.search.md](app.scope.search.md), which can reuse this index to
learn which files changed. Reading the NTFS change journal and watching whole Linux file systems
belong to platform.portability.108 and platform.portability.109.

### app.scope.files.001 — Accelerate initial volume indexing

- Evidence: `Core.FileIndex` supports snapshots, bounded parallel directory reads and
  bulk NTFS name enumeration for accessible volume roots. Disk Usage can hydrate
  volume records with parallel metadata reads and hard-link enumeration. Reopening Disk
  Usage shows saved totals and the first rows before the folder checkpoint is fully restored
  or replaced by MFT metadata. One captured NTFS enumeration held more than 2.6 million
  records, including 73 entries whose parent record was missing. Scope keeps the reachable
  records and reports unresolved branches.
  On Windows, loading an 880,512-entry snapshot took 22 s when the background worker waited
  at each checkpoint. Grouping the same work into 12 ms slices reduced the measured load
  to 243 ms while retaining pause checks at each boundary.
- Next: Measure cold builds and snapshot loads under `bench/`. Evaluate complete
  coverage and metadata acquisition on real NTFS volumes, including access failures.
- Done when: A benchmark reports memory per million entries and time to fill an SSD volume,
  paths reconstruct correctly, and unreadable folders are counted.
- Related: app.scope.files.002, app.scope.files.003

### app.scope.files.002 — Measure and accelerate name search at scale

- Evidence: `Core.FileIndex.search` scans pre-folded names in memory and bounds returned
  identifiers. Scope exposes the operation through its command catalog. The Lens file
  prefix searches published indexes in the background and refreshes when they change.
  It can also search completed disk analyses and saved folder checkpoints.
  An explicit query can read an existing snapshot while a realtime viewer pauses indexing.
  When volume records are unavailable, the query can start a resumable scan of accessible
  directories and search its published batches.
- Next: Benchmark a million entries, then add SIMD and bounded parallel matching where the
  measurements justify it. Add presorted orders and a virtual results view for interactive use.
- Done when: A substring query returns its count and first visible rows in under 10 ms on the
  benchmark corpus, and changing sort order costs no filesystem scan.
- Related: app.scope.files.001, app.scope.files.004

### app.scope.files.003 — Keep the shared index current

- Evidence: Explorer warms one shared index per local NTFS volume. Its throttled worker
  pauses for realtime viewers and resumes unfinished MFT enumeration from saved packets.
  NTFS name changes are replayed after enumeration, when reopening a saved index, and
  during the session. A journal gap or an unresolved change marks the index stale and
  triggers a fresh name enumeration. Disk Usage replays its own bounded USN cursor into
  the open analysis with a standard or elevated Windows token. It resolves unnamed records
  against the scanned paths and reads metadata under the caller's access rights. It retains duplicate
  hashes for unchanged files. A gap marks the analysis stale and leaves refresh explicit.
- Next: Benchmark replay on accessible NTFS volumes, including journal wrap, busy volumes
  and paths under hard-linked files. Reduce the cost of republishing the shared name index
  after structural changes.
  On Linux use platform.portability.109 and reconcile changes made while Scope was closed.
- Done when: Changes appear during a session within a second, changes made while Scope was
  closed are reconciled on launch, and a lost cursor triggers a visible rescan.
- Related: platform.portability.108, platform.portability.109, app.scope.files.001

### app.scope.files.004 â€” Search with a filter syntax and present results in Explorer

- Evidence: Explorer's query takes a name, `ext:`, `size:` and `modified:`, for the current listing
  or for the folders below it, and shows the latter with their locations. Everything's
  [search syntax](https://www.voidtools.com/support/everything/searching/) adds operators,
  wildcards and functions such as `ext:`, `size:` and `dm:`.
- Next: parse a query with spaces as AND, `|` as OR, `!` as NOT, quoted phrases, wildcards, an
  optional regular expression under the bounded matcher of app.scope.viewers.017, and filters for
  extension, size, dates, folders only and path. Show results in a virtual Explorer list with
  their folders, reveal and open actions, and register `scope.files.search` and
  `scope.files.reveal`.
- Done when: each operator has a table-driven test, a malformed query explains its error without
  clearing the results, results open in their readers and reveal in their folders, and the same
  query works from the Lens, the console and MCP.
- Related: app.scope.024, app.scope.viewers.017, app.scope.files.002

### app.scope.files.005 â€” Let users choose what is indexed

- Evidence: a whole-volume index records names from every user folder, removable drive and
  network share the machine can reach.
- Next: add a settings page listing volumes and folders with their state, entry count and memory,
  with include and exclude rules, separate choices for removable and network volumes, and a
  command that deletes the stored index.
- Done when: nothing outside the chosen locations is read or stored, an excluded folder's
  entries disappear from memory and disk, removable volumes keep their index while detached if
  the user wants it, and network volumes are only rescanned on a schedule the user sets.
- Related: app.scope.files.003, app.scope.search.002

### app.scope.files.006 — Restart in administrator mode from file search

- Implementation: On Windows, file search offers `scope.files.restartAsAdministrator` when
  volume enumeration encounters an access denial on local NTFS. The same executable reopens
  the saved session and acknowledges its first window. The standard instance stays open on
  cancellation or startup failure. Privileged file indexes are kept in process memory.
- Verify on Windows: Confirm same-account UAC consent and cancellation, restoration of several
  open tabs and a scoped Lens query, the switch from folder results to NTFS, and journal replay
  after a rename. Keep the elevated index out of the standard user's cache.
- Related: app.scope.files.003, platform.portability.108
