# Swag Scope Log Viewer Backlog

This backlog covers log event navigation, live following, queries,
structured fields, and timelines across local logs.

### app.scope.log.001 — Expand log event navigation into a dedicated view

- Evidence: Basic Text offers Lens jumps between recognized events and ERROR/FATAL records in
  bounded UTF-8 `.log` snapshots. In the public Hadoop capture, Scope and lnav locate the same
  first error at source line 668. Event jumps preserve source offsets and skip wrapped display
  lines. End and Ctrl+End seek to the tail. BlueGene/L facility/severity records still need a
  format adapter. [lnav](https://github.com/tstack/lnav#readme) · [Hadoop dataset](https://github.com/logpai/loghub/tree/master/Hadoop)
- Next: offer a dedicated event list for recognized formats, separate warning navigation,
  incremental indexing beyond the current snapshot limit, and an explicit open-at-tail option.
- Done when: recognizable large and multiline logs have navigable events and severity groups,
  the reader can start at the tail, and uncertain formats retain exact searchable source.

### app.scope.log.002 — Live logs cannot follow append, truncation, or rotation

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

- Evidence: the shared query can highlight one expression, but an investigation commonly needs
  several named patterns, include/exclude logic, per-pattern colors, and context around each match.
- Next: layer an immutable event projection over the streamed log index with named query clauses,
  highlight rules, exclusion, and before/after context.
- Done when: literal and regular-expression clauses compose with AND, OR, and NOT; colors remain
  legible in every theme; filtered events retain source offsets and multiline boundaries; counts
  distinguish scanned versus pending input; query sets can be saved without file content; and
  disabling the projection restores source order immediately.
- Related: app.scope.viewers.016

### app.scope.log.004 — Structured logs collapse into undifferentiated lines

- Evidence: JSON Lines, logfmt, key-value prefixes, and common application envelopes carry level,
  timestamp, logger, thread, request, trace, and message fields, but the reader cannot expose,
  select, filter, or correlate them. For JSON Lines, app.scope.json.001 owns the general data tree;
  the log surface owns event-oriented presentation and field conventions.
- Next: define a bounded record/field adapter with JSON Lines first and logfmt second, retaining the
  exact raw event beside normalized fields.
- Done when: detected fields and parse confidence are visible, columns can be selected and
  filtered, nested values remain inspectable, duplicate/malformed fields link to their byte range,
  multiline messages stay intact, and switching back to raw text preserves the event.
- Related: app.scope.json.001

### app.scope.log.005 — Events from several logs cannot share one timeline

- Evidence: failures distributed across client, server, build, and worker logs must be correlated
  manually. File timestamps and embedded timestamps may use different zones, precisions, clock
  skews, or no date at all, so a simple lexical merge would present a false chronology.
- Next: allow an explicit set of local log files to feed one virtual timeline with per-source
  color, parser, timezone, and reversible clock-offset settings.
- Done when: source identity is always visible, timestamp assumptions and unplaced events are
  separated from ordered facts, equal timestamps have deterministic order, filters span sources,
  following remains bounded, and no source file is opened or discovered implicitly.

### app.scope.log.006 — Show the distribution of events over time

- Evidence: Basic Text can jump through recognized events and errors. Event volume and severity
  summaries remain open.
  [lnav](https://github.com/tstack/lnav#readme), with a local format definition for the public
  BlueGene/L log, renders five-minute buckets and separate normal, error, and warning counts.
  [Dataset](https://github.com/logpai/loghub/tree/master/BGL)
- Next: aggregate timestamped events into progressively populated buckets over the current filter,
  with separate counts for unplaced events and incomplete scanning.
- Done when: selecting a bucket navigates to its source events, counts honor filters and severity,
  sparse and empty periods are distinguishable, and zooming the time range stays bounded.
- Related: app.scope.log.001, app.scope.log.003, app.scope.log.005
