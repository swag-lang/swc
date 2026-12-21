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

### app.scope.files.001 — Store every name of a volume in one compact index

- Evidence: Explorer lists one folder at a time and has no record of the rest of a volume.
  Everything holds roughly one million names in under 100 MB by storing each name once with the
  index of its parent folder.
- Next: define an index of entries holding a name offset in one contiguous UTF-8 buffer, the
  parent entry, size, modification time and attributes, with full paths rebuilt from parents on
  demand. Fill it by walking a volume with bounded parallel directory reads.
- Done when: a benchmark under `bench/` reports the memory per million entries and the time to
  fill an SSD volume, the index rebuilds any entry's full path, and unreadable folders are counted
  instead of silently dropped.
- Related: app.scope.files.002, app.scope.files.003

### app.scope.files.002 — Answer each keystroke in a few milliseconds

- Evidence: a search that waits for a traversal cannot feel instant; a scan of names held in
  memory can.
- Next: match the query against the name buffer with `Math.Simd` substring comparison split
  across `TaskGraph` workers, after case and accent folding. Return the result count at once and
  the visible rows on demand, with presorted orders by name, path, size and date.
- Done when: on an index of one million entries, a substring query returns its count and the first
  visible rows in under 10 ms and changing the sort order costs no rescan, as measured by the
  benchmark of app.scope.files.001.
- Related: app.scope.files.001, app.scope.files.004

### app.scope.files.003 — Persist the index and keep it current

- Evidence: `Core.Directory.Watcher` already reports normalized changes and an `Overflow` status
  that requires a rescan, but nothing records a whole volume between sessions. Scope does not run
  in the background, so the index must be usable the moment Scope opens. NTFS and Linux file
  systems update a folder's modification time when an entry is created, deleted or renamed in it.
- Next: save the index in the application cache with each volume's identity and change cursor,
  in a layout that is searched directly from a memory map. On launch, map it and accept queries
  at once on the state of the last session, then catch up in the background: replay the NTFS
  journal from the cursor through platform.portability.108, or compare each folder's stored
  modification time with its current one and reread only the folders that differ. Apply the
  corrections to visible results as they arrive.
- Done when: a query typed as Scope opens returns results from a million-entry index in under
  200 ms after launch, results show that they are being verified until catch-up ends, changes
  made while Scope was closed appear within seconds through the journal and within the folder
  check otherwise, a file changed while Scope runs appears within a second, and a lost cursor
  triggers a visible rescan instead of stale results.
- Related: platform.portability.108, platform.portability.109, app.scope.files.001

### app.scope.files.004 — Search with a filter syntax and present results in Explorer

- Evidence: Explorer's filter matches names in the current listing only. Everything's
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

### app.scope.files.005 — Let users choose what is indexed

- Evidence: a whole-volume index records names from every user folder, removable drive and
  network share the machine can reach.
- Next: add a settings page listing volumes and folders with their state, entry count and memory,
  with include and exclude rules, separate choices for removable and network volumes, and a
  command that deletes the stored index.
- Done when: nothing outside the chosen locations is read or stored, an excluded folder's
  entries disappear from memory and disk, removable volumes keep their index while detached if
  the user wants it, and network volumes are only rescanned on a schedule the user sets.
- Related: app.scope.files.003, app.scope.search.002
