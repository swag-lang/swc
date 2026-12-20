# Swag Scope Performance Trace Viewer Backlog

This domain owns offline inspection of existing performance captures, including Prism's
Chrome Trace Event JSON and Perfetto traces. The [Prism capture guide](../tools/std/prism/profile.md)
owns recording. Shared viewer lifecycle, resource policy, and standalone delivery are covered by
[app.scope.viewers.md](app.scope.viewers.md).

## Reference workflows

| Reference | What Scope should be able to answer |
| --- | --- |
| Perfetto | Which work occurred on these tracks in this interval, and what woke or blocked this thread? Its UI combines editable area selections, track finding and pinning, and event navigation. Its trace model exposes counters, scheduling, and flow links. [Perfetto UI](https://github.com/google/perfetto/blob/2e4e59d488f22f91e68145d506704b8beea26ab3/docs/visualization/perfetto-ui.md#area-selections) · [PerfettoSQL trace concepts](https://github.com/google/perfetto/blob/2e4e59d488f22f91e68145d506704b8beea26ab3/docs/analysis/perfetto-sql-getting-started.md#core-concepts) |
| Tracy | Which frames or zones account for an outlier, and did a change improve their distribution? Tracy ties inclusive and self-time statistics, per-zone histograms, frame statistics, and comparisons between captures to timeline inspection. [Zone statistics](https://github.com/wolfpld/tracy/blob/460c346d4ffae20469ce628e102ba13aace947e7/manual/tracy.tex#L4473-L4492) · [Compare traces](https://github.com/wolfpld/tracy/blob/460c346d4ffae20469ce628e102ba13aace947e7/manual/tracy.tex#L4720-L4744) |
| Superluminal | Which code path accounts for the time, and was the thread running or waiting? Published examples use the per-thread timeline alongside a sampled call tree and function-time distribution to investigate hot code and stalls. [NVIDIA Kit profiling example](https://github.com/NVIDIA/omniperf/blob/c1d63d4e95dd5a4492e073a32b5a464f9cc0ddf6/dev/docs/profiling-guide.md#132-superluminal-windows) · [Godot rendering investigation](https://github.com/godotengine/godot-website/blob/e45512022ec27e41745fca69e4bc3b8250ac842f/collections/_article/rendering-cpu-optimizations.md) |

### app.scope.trace.002 — Find and inspect occurrences within a useful scope

- Evidence: the search collector matches interned event names in track order. Revealing a match
  selects it, frames it, and can restore a hidden track. Range analysis can reveal the first
  occurrence for an event and track. Tracy can drill from a zone to its
  occurrences and execution-time distribution. [Scope search](../bin/apps/modules/swagscope/src/viewers/trace/panel.swg)
  · [Tracy Find Zone](https://github.com/wolfpld/tracy/blob/460c346d4ffae20469ce628e102ba13aace947e7/manual/tracy.tex#L4537-L4572)
- Next: expose a virtual result list with elapsed start, duration, and track. Add explicit
  track and interval scopes, then duration and recorded argument predicates. Add previous and
  next slice actions on the current track for inspection of neighboring work.
- Done when: a user can find the longest matching asset read on a selected thread in a
  measured interval, reveal it at the current scale or frame it explicitly, and step to its
  neighbors. Hidden-track matches, cancellation, and capped results have visible states.

### app.scope.trace.003 — Organize tracks for dense captures

- Evidence: individual tracks support multi-selection, hiding, and expansion. Process headings
  are painted display rows and the list follows document order. Perfetto adds track finding,
  non-destructive filters, and pinning at the top. [Scope track layout](../bin/apps/modules/swagscope/src/viewers/trace/tracks.swg)
  · [Perfetto track controls](https://github.com/google/perfetto/blob/2e4e59d488f22f91e68145d506704b8beea26ab3/docs/visualization/perfetto-ui.md#finding-tracks)
- Next: give process groups and tracks stable display identities. Add group collapse and pinning,
  followed by a track finder and name/process filters that compose with manual visibility.
- Done when: Frames and chosen CPU/GPU tracks stay visible during vertical scrolling, groups can
  be folded as a unit, and clearing a filter restores the prior display state. Keyboard and named
  commands can reach the same tracks. View state restored for the same capture preserves the
  chosen layout through a resize.
- Related: app.scope.viewers.003

### app.scope.trace.004 — Diagnose slow Prism frames

- Evidence: the viewer links frame indices to GPU passes and frames the selected CPU and GPU
  extent. The capture guide defines the CPU submission boundary and the approximation used for
  uncalibrated GPU timestamps. Tracy provides frame distributions and scope-limited statistics.
  [Prism frame semantics](../tools/std/prism/profile.md#read-the-timeline)
  · [Tracy frame statistics](https://github.com/wolfpld/tracy/blob/460c346d4ffae20469ce628e102ba13aace947e7/manual/tracy.tex#L4956-L4962)
- Next: derive a frame-time series for an instrumented Prism capture. Rank frames by period and
  filter those exceeding a supplied budget. Link median, p95, and worst-frame summaries back to
  the trace, with CPU submission, waits, and GPU queue intervals in the selected-frame view.
- Done when: the known slow frame in a fixture is reachable from the chart and the ranked list.
  CPU submission span, frame period, GPU extent, and GPU busy time have defined units and labels.
  Overlapping queues and approximate or unavailable GPU timing are covered by the fixture.

### app.scope.trace.005 — Plot recorded counters as time series

- Evidence: Chrome counter import reads a scalar `value` or `count` and the Perfetto bridge
  projects each counter sample as a zero-duration event. Scope draws these as markers. Perfetto
  models counters as values that vary over time, including per-core frequency and RSS.
  [Scope Chrome parser](../bin/apps/modules/swagscope/src/viewers/trace/chrome.swg)
  · [Perfetto counters](https://github.com/google/perfetto/blob/2e4e59d488f22f91e68145d506704b8beea26ab3/docs/analysis/perfetto-sql-getting-started.md#counters)
- Next: give samples separate series identities and retain numeric fields, units, and available
  interpolation metadata. Render a value axis, precise sample hover, and a min/max-preserving
  overview for dense data.
- Done when: a fixture with several values per Chrome counter event displays separate named
  series. A native sample series uses the same rendering path. Short extrema, gaps and negative
  values remain visible, and a selected range can report its recorded minimum and maximum.

### app.scope.trace.006 — Follow recorded dependencies between tracks

- Evidence: the Chrome reader pairs async begin/end records and admits flow phases `s`, `t`, and
  `f` as timing records. The event model carries nesting and frame links. Perfetto exposes
  connected, following, and preceding flows.
  [Scope Chrome parser](../bin/apps/modules/swagscope/src/viewers/trace/chrome.swg)
  · [Perfetto flow queries](https://github.com/google/perfetto/blob/2e4e59d488f22f91e68145d506704b8beea26ab3/docs/analysis/perfetto-sql-getting-started.md#connectedfollowingpreceding-flows)
- Next: retain scoped flow IDs as edges between original records. Open the first fixture on a
  dispatch thread, continue on a worker, and end on a different track. Index incoming and
  outgoing edges for selection and navigation.
- Done when: selecting a step can show its recorded links and jump upstream or downstream,
  including to a collapsed track. Reused IDs in different scopes stay distinct, dangling
  endpoints are disclosed, and links correspond to recorded relationships.

### app.scope.trace.007 — Open a supported native Perfetto subset offline

- Evidence: `.perfetto-trace` and `.pftrace` currently require `trace_processor_shell`. Its CSV
  projection retains basic slices, CPU scheduling slices, and scalar counter samples. Scope's
  release contract calls for an offline single executable with built-in readers.
  [Current Perfetto bridge](../bin/apps/modules/swagscope/src/viewers/trace/perfetto.swg)
  · [Perfetto packet schema](https://github.com/google/perfetto/blob/2e4e59d488f22f91e68145d506704b8beea26ab3/protos/perfetto/trace/trace_packet.proto)
- Next: define the initial native Swag import around `TrackEvent`, track descriptors, per-sequence
  interned data, and supported clock snapshots. Use Trace Processor as a development oracle on
  checked-in fixtures, recording the supported packet families and normalization rules.
- Done when: the declared subset opens from a clean offline Scope installation on Windows and
  Linux. Matching fixtures agree with the oracle on track identity, event bounds, arguments,
  and counter samples. Unsupported families and incomplete, damaged or oversized traces have
  explicit outcomes, and cancellation releases decoding resources.
- Related: app.scope.viewers.004, app.scope.viewers.014, app.scope.trace.010

### app.scope.trace.008 — Explain scheduling gaps and wakeups

- Evidence: the Perfetto bridge labels running intervals by CPU and thread name. Its projection
  leaves out thread-state, wakeup, priority, and scheduling-reason data. Perfetto shows per-CPU
  intervals and per-thread states. A Godot case study uses Superluminal's thread activity to
  investigate a stall behind parallel work. [Perfetto CPU scheduling](https://github.com/google/perfetto/blob/2e4e59d488f22f91e68145d506704b8beea26ab3/docs/data-sources/cpu-scheduling.md#ui)
  · [Godot workload investigation](https://github.com/godotengine/godot-website/blob/e45512022ec27e41745fca69e4bc3b8250ac842f/collections/_article/rendering-cpu-optimizations.md)
- Next: add a normalized thread-state lane using recorded stable thread IDs. Prove the mapping
  on a native fixture with a runnable delay, a blocked wait, and an identified waker.
- Done when: selecting a thread interval gives the recorded state and available wait and wakeup
  details, and jumps between the thread and the relevant CPU interval. Missing scheduler data
  remains distinguishable from measured idle time and from instrumented Prism waits.
- Related: app.scope.trace.007

### app.scope.trace.009 — Inspect sampled CPU call stacks

- Evidence: Scope's parent/child links come from timed spans. The Perfetto bridge does not project
  sampling records or callsites. Superluminal examples show the per-thread timeline, call tree,
  and function-time distribution as complementary views. [NVIDIA Kit example](https://github.com/NVIDIA/omniperf/blob/c1d63d4e95dd5a4492e073a32b5a464f9cc0ddf6/dev/docs/profiling-guide.md#132-superluminal-windows)
  · [Perfetto stack sampling schema](https://github.com/google/perfetto/blob/2e4e59d488f22f91e68145d506704b8beea26ab3/docs/analysis/perfetto-sql-getting-started.md#stack-sampling-cpu-profiling)
- Next: read one symbolized Perfetto CPU sample family and build an inclusive/self call tree for
  the chosen thread and range. Retain raw addresses and module identities for unresolved frames.
- Done when: a known hot sampled call path can be found from the interval and narrowed by thread.
  The tree and flame graph agree on sample counts or recorded weights, disclose unresolved
  frames, and label time inferred from samples as an estimate.
- Related: app.scope.trace.007

### app.scope.trace.010 — Qualify large-capture interaction on a shared corpus

- Evidence: `tracescale.swg` generates 250,000 non-overlapping events on eight tracks and times
  opening plus 24 CPU repaints when requested. The JSON reader buffers the file and any gzip
  expansion before indexing, with a five-million-event limit and a 768 MiB JSON input limit.
  Real multi-process captures, deep stacks, and peak memory during opening remain unmeasured
  by this fixture.
  [Scale fixture](../bin/apps/modules/swagscope/tests/cases/functional/viewers/trace/tracescale.swg)
  · [Scope loader](../bin/apps/modules/swagscope/src/viewers/trace/viewer.swg)
- Next: build a licensed corpus with a real Prism run, compressed JSON, and a representative
  native Perfetto trace. Measure cold first usable timeline, peak resident memory, p95 pan/zoom
  latency, search, and cancellation. Compare Scope and Perfetto on shared inputs under recorded
  versions and machine settings, then choose the first indexing or paint bottleneck from data.
- Done when: a reproducible procedure and explicit budgets cover opening, navigation, and
  cancellation. At wide zoom, sampled drawing retains important extrema. At narrow zoom, the
  original events remain individually addressable. Near-limit and malformed fixtures have
  bounded memory and clear diagnostics.
- Related: app.scope.viewers.009, app.scope.trace.007

### app.scope.trace.011 — Compare two captures over equivalent intervals

- Evidence: Scope can open captures in separate tabs and inspect each independently. Tracy
  compares CPU/GPU zone distributions and frame statistics across a baseline and a later
  capture. [Tracy comparison workflow](https://github.com/wolfpld/tracy/blob/460c346d4ffae20469ce628e102ba13aace947e7/manual/tracy.tex#L4720-L4744)
- Next: offer a baseline and a candidate using the existing document scene. Start with matched
  ranges of two Prism runs and a shared frame/event identity rule backed by recorded names and
  roles. Derive comparable counts, median and p95 durations, and deltas from the same aggregation
  code as the single-capture view.
- Done when: a changed CPU zone or GPU pass is identifiable in a known pair and each statistic
  links back into both source traces. The comparison shows both interval bounds, sample counts,
  and unmatched events so run-to-run variance and workload differences remain visible.
- Related: app.scope.trace.004
