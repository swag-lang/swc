# Swag Scope Log Viewer Backlog

This backlog covers log event navigation, live following, queries,
structured fields, and timelines across local logs.

### app.scope.log.002 — Live logs cannot follow append, truncation, or rotation

- Tags: #feature #robustness #ui
- Evidence: Follow Log in the Lens seeks to the tail of a local UTF-8 log up to 1 MiB. It advances
  after a verified append when the reader is still at the tail. Prefix verification compares every
  prior byte from the same file identity. In-place rewrites, replacement and permission loss keep
  the normal file-watch behavior. Scrolling away keeps the current reading position.
  [lnav](https://github.com/tstack/lnav#readme) follows both new lines and renamed sources.
- Next: extend following using a log cursor with file identity, byte offset and decoder state.
  Label truncation and rotation in the reader and qualify the transition between sources.
- Done when: append resumes on an encoding boundary, manual scrolling pauses auto-follow,
  truncation and replacement are labelled, rotated predecessors can remain available by explicit
  policy, duplicate/omitted byte ranges are reported, and an idle or hot log stays within fixed CPU
  and memory budgets.
- Related: app.scope.viewers.005

### app.scope.log.003 — Logs have no reusable queries, highlighters, or context filters

- Tags: #feature #ui
- Evidence: the shared query can highlight one expression, but an investigation commonly needs
  several named patterns, include/exclude logic, per-pattern colors, and context around each match.
  The event list and its timeline narrow only to one severity group.
- Next: layer an immutable event projection over the streamed log index with named query clauses,
  highlight rules, exclusion, and before/after context.
- Done when: literal and regular-expression clauses compose with AND, OR, and NOT; colors remain
  legible in every theme; filtered events retain source offsets and multiline boundaries; counts
  distinguish scanned versus pending input; the event list and its timeline count only the projected
  events; query sets can be saved without file content; and
  disabling the projection restores source order immediately.

### app.scope.log.004 — Structured logs collapse into undifferentiated lines

- Tags: #feature #ui
- Evidence: JSON Lines, logfmt, key-value prefixes, and common application envelopes carry level,
  timestamp, logger, thread, request, trace, and message fields. The event list reads a date and a
  severity that open a line, and the level, time and message members of a one-line JSON record
  (the row of a long record shows those within its first 256 bytes). The reader cannot expose,
  select, filter, or correlate the other fields, and logfmt fields are not read. For JSON Lines, app.scope.json.001 owns the general data tree;
  the log surface owns event-oriented presentation and field conventions.
- Next: extend the JSON record reading into a bounded record/field adapter that keeps the exact
  raw event beside its fields, then add logfmt.
- Done when: detected fields and parse confidence are visible, columns can be selected and
  filtered, nested values remain inspectable, duplicate/malformed fields link to their byte range,
  multiline messages stay intact, and switching back to raw text preserves the event.
- Related: app.scope.json.001

### app.scope.log.005 — Events from several logs cannot share one timeline

- Tags: #feature #ui #i18n
- Evidence: failures distributed across client, server, build, and worker logs must be correlated
  manually. File timestamps and embedded timestamps may use different zones, precisions, clock
  skews, or no date at all, so a simple lexical merge would present a false chronology.
- Next: allow an explicit set of local log files to feed one virtual timeline with per-source
  color, parser, timezone, and reversible clock-offset settings.
- Done when: source identity is always visible, timestamp assumptions and unplaced events are
  separated from ordered facts, equal timestamps have deterministic order, filters span sources,
  following remains bounded, and no source file is opened or discovered implicitly.
