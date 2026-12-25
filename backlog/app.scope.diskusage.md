# Swag Scope disk usage viewer

### app.scope.diskusage.001 — Complete the disk inspection and cleanup workflow

- Tags: #feature #design #ui #windows
- Evidence: the location viewer produces interactive filesystem scans and CSV and JSON reports.
  A report can be exported but cannot be re-opened as a scan. An open analysis follows
  changes only on local NTFS volumes, through their journal. The file actions open or reveal a
  result and copy its path. WinDirStat also offers scan exclusions, filesystem permissions,
  cleanup, remote sources and deleted-file recovery.
- Next: define the saved scan contract and reopen it in consultation mode. Add scan rules and
  watching outside NTFS, then implement cleanup with platform-supported operations, confirmation
  and identity checks. Add remote source providers and Windows-specific maintenance separately, keeping their
  I/O off the GUI thread. Use the [WinDirStat feature inventory](https://github.com/windirstat/windirstat#major-features)
  to qualify the remaining workflows.
- Done when: an analysis can be saved and reopened, refreshed after a change, and used from Scope
  to inspect permissions or clean up selected files. Supported remote sources report partial
  results and actual allocation coverage. Windows-specific tools have native integration tests.
