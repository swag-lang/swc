# Swag Vault Backlog

This backlog covers encrypted container management, recovery and mounted filesystem behavior.
[Platform portability](platform.portability.md) covers operating-system integration, including
locked memory and crash dumps. [Core](std.core.md) covers shared cryptographic primitives.

### app.vault.001 — No block cache

- Tags: #feature #optim #security #memory
- Evidence: `Volume.readPhysical` decrypts and verifies the tag on every call, so repeated reads
  pay authentication again and an unaligned write costs a read, decrypt, encrypt and write.
- Next: add a bounded LRU cache of decrypted blocks held in locked memory, wiped at unmount, with
  an explicit memory budget.
- Done when: repeated reads of a cached block skip decryption, the cache never exceeds its
  budget, mutations and physical-block reuse invalidate cached plaintext, and unmount wipes it.
- Related: platform.portability.075, app.vault.014

### app.vault.003 — Additional password slots are not in the interface

- Tags: #feature #security #ui
- Evidence: `Volume.addPassword` and `Volume.removePassword` have no interface caller, so the
  interface only ever rewrites the password a reader opened with, although a version-1 container
  holds four key slots (`KeySlotCount`). An interrupted add can reserve a slot-mask bit before its
  payload is written. `removePassword` already verifies another working password.
  [cryptsetup](https://github.com/mbroz/cryptsetup/blob/master/man/cryptsetup-luksAddKey.8.adoc)
  exposes adding a new passphrase as a separate user action.
- Next: add a key-slot list that adds and revokes passwords, verifies a retained password before
  revocation, and shows how many slots are occupied without revealing which password maps to which
  slot.
- Done when: a user can add, use and revoke a second password from the interface, and a full
  container refuses a fifth with a clear message.

### app.vault.004 — Header backup and restore

- Tags: #feature #security #dataloss #robustness
- Evidence: key slots and both alternating headers live in the same file; damage to the only
  usable key slot or to both headers makes intact data inaccessible.
  [cryptsetup](https://github.com/mbroz/cryptsetup/blob/master/man/cryptsetup-luksHeaderBackup.8.adoc)
  backs up the LUKS header and key-slot area and documents the effect on revoked credentials.
- Next: add interface commands to export and restore an independent encrypted header file that
  includes the key-slot area, documenting that a restore reinstates the passwords current at
  backup time.
- Done when: a container whose headers and key slots were overwritten opens again after restore,
  the restore authenticates the selected backup and container relationship before writing, and
  the interface warns about reinstated passwords and verifies a reopen.

### app.vault.005 — Filesystem mutations still use one volume-wide lock

- Tags: #optim #concurrency
- Evidence: reads take the shared side of `accessLock`, but mutating callbacks take its exclusive
  side in both backends, so the protected portions of writes to independent files cannot overlap.
- Next: write a concurrent mutation stress test, then replace the exclusive side with per-node
  locks plus a metadata lock.
- Done when: writes to independent files overlap and the stress test stays correct.

### app.vault.008 — No published Swag Vault format test vectors

- Tags: #test #doc #conformance #security
- Next: publish deterministic vectors for key derivation, headers, records, locators and full
  minimal containers.
- Done when: the vectors ship with the format document and a test checks the implementation
  against them.
- Related: app.vault.012

### app.vault.009 — Attacker-controlled container decoders are not fuzzed

- Tags: #bug #crash #test #security
- Next: fuzz `Volume.restore`, `Volume.loadNodes`, `Node.deserialize` and `JournalRecord.decode`
  with reproducible corpora and sanitizer coverage.
- Done when: each decoder has a reproducible fuzz corpus and every crash found is fixed with a
  regression input.
- Related: app.vault.012

### app.vault.010 — Crash tests do not interrupt writes and checkpoints

- Tags: #test #dataloss #robustness
- Evidence: functional `volume.swg` snapshots a live volume between operations and mutates
  completed records. It verifies journal recovery without a checkpoint, but has no interrupted
  write or checkpoint persistence test.
- Next: add deterministic partial-write injection and process termination during checkpoint
  persistence.
- Done when: every injected interruption point reopens to a consistent earlier or later state.

### app.vault.011 — Large metadata has no end-to-end scale benchmark

- Tags: #optim #test #memory
- Evidence: `cases/stress/nodeindex.swg` exercises 100,000 in-memory nodes and `volume.swg`
  crosses metadata paging with 300 nodes; nothing runs a durable container at that scale.
- Next: add a bounded end-to-end run at 100,000 files covering creation, reopen, lookup,
  enumeration, checkpointing, deletion and memory usage.
- Done when: the run is correct and reports time and peak memory for each phase.
- Related: app.vault.001

### app.vault.012 — External audit

- Tags: #validate #security
- Evidence: the published container specification lists implementation limits and reports no
  independent cryptographic audit.
- Next: commission an external audit of the published format and implementation.
- Done when: an independent audit report is published and its findings are resolved.

### app.vault.013 — Test exact WinFsp directory names in Windows integration

- Tags: #test #windows
- Evidence: the WinFsp integration suite checks exact enumerated names across remount and
  reopens the numbered fixtures using constructed paths. It does not reopen paths taken directly
  from enumeration or check embedded NULs in the returned name span.
- Next: extend the mounted mixed-directory integration case to reopen every enumerated file
  directly from its path and verify exact UTF-16 lengths on the Windows side.
- Done when: Windows integration verifies exact names through mounted enumeration and reopen.

### app.vault.014 — Container reads share one seekable cursor

- Tags: #optim #concurrency #api
- Evidence: `VolumeStorage` owns one `FileStream`; `readExactAt` performs a seek followed by a
  read. `Volume.ioLock` therefore serializes independent physical reads. The existing WinFsp
  access benchmark recorded lock contention on concurrent random reads. The gain for video
  previews remains unproven.
- Next: add true position-independent reads to Core's file abstraction on Windows and Linux,
  preserve the volume's metadata synchronization, then compare serial and concurrent random
  reads and video previews on the isolated mount before removing `ioLock` from reads.
- Done when: independent reads overlap safely, concurrent access tests pass, and a repeatable
  mounted-volume benchmark shows the gain and its effect on video preview latency.

### app.vault.015 — Verify a container without mounting or modifying it

- Tags: #feature #security #robustness
- Evidence: `Volume.open` authenticates metadata and journal records as needed and `readPhysical`
  authenticates a block on read. There is no operation to check every mapped block and reconcile
  node, allocation and file-reference facts without mounting. [gocryptfs](https://github.com/rfjakob/gocryptfs/blob/master/Documentation/MANPAGE.md)
  exposes a separate read-only consistency check.
- Next: add a bounded cancellable verification pass over a user-selected read-only volume.
- Done when: the report identifies the checked scope, progress, interrupted work and unreadable
  or inconsistent records without changing the container or persisting decrypted paths by default.
  Valid and deliberately damaged scratch volumes produce distinct outcomes on both hosts.
- Related: app.vault.004, app.vault.016

### app.vault.016 — Offer explicit recovery from an older valid checkpoint

- Tags: #feature #dataloss #robustness
- Evidence: `Volume.open` selects the newer authenticated header before verifying its metadata and
  journal. `format.md` records that failure in that phase stops opening without checking whether
  the older checkpoint has an intact dependency chain.
- Next: evaluate the older candidate independently in a read-only recovery workflow after normal
  open fails, preserving the original volume and reporting the checkpoint and recovery limits.
- Done when: a generated container with one unusable checkpoint and one fully validated older
  checkpoint can be inspected or copied out after explicit selection, and a failed validation or
  missing data is reported without silently mounting or modifying the source.
- Related: app.vault.004, app.vault.010, app.vault.015

### app.vault.017 — Verify a container through local automation

- Tags: #feature #api
- Next: expose Vault's read-only container verification to the MCP client and report its outcome.
- Done when: clients can distinguish successful verification, busy, cancellation, and failure
  on Windows and Linux. Vault collects any credentials in its own window.
- Related: app.vault.015
