# Swag Scope MIDI Viewer Backlog

The MIDI viewer already parses Standard MIDI Files into notes, tracks, tempo/time/key signatures,
duration, and a zoomable/filterable piano roll. It deliberately has no synthesis today. This
backlog owns professional sequence inspection and optional audition; structured chunk/event bytes
remain available in the Binary viewer.

### app.scope.midi.015 — Linux MIDI scale-highlight golden differs

- Evidence: the Linux Release CPU golden `viewer.midi.scale-highlight.paper` differs in 56
  pixels, with a maximum channel difference of 21. The generated PNG is byte-identical on
  `4b991b658c` and after the shared renderer and reader optimizations.
- Next: compare Linux and Windows output using the same recorded scene and isolate the draw
  that changes the affected pixels near the bottom of the piano roll.
- Done when: both platforms agree with the shared reference within the justified tolerance.

### app.scope.midi.014 — MIDI has no optional notation reading view

- Evidence: the piano roll accurately shows pitch and time but cannot present familiar staff
  notation. [Synthesia](https://www.synthesiagame.com/support/guide/displaySheetMusic) offers a
  score beside its falling notes. MIDI has no authoritative spelling, voices or engraved rhythm,
  so notation must be labelled as an interpretation of events.
- Next: define bounded, reversible quantization and clef/voice choices over the existing note and
  meter timeline, then render one track as a score synchronized with the piano roll.
- Done when: common monophonic and simple polyphonic MIDI reads as a navigable score with visible
  quantization assumptions; ambiguous passages stay inspectable in the piano roll and raw events,
  and score generation never delays the initial piano-roll view.
- Related: app.scope.midi.003, app.scope.midi.006

### app.scope.midi.012 — MIDI event reports and piano-roll images cannot be exported

- Evidence: the viewer has no copy-note/event, CSV/JSON event export, tempo-map export, or piano-roll
  image export. The current MIDI `Document` retains notes and timing summaries, not
  every raw event; complete event retention remains app.scope.midi.005.
- Next: export selected/all decoded events and tempo maps to stable JSON/CSV plus a rendered image;
  retain source-event provenance through app.scope.midi.005. MIDI file writing is app.scope.midi.013.
- Done when: tabular exports preserve track/channel/tick/time/source offset and raw unknown data,
  images name scale and range, omitted fields are declared, and the original file is never modified.
- Related: app.scope.midi.005, app.scope.midi.013

### app.scope.midi.013 — A selected MIDI range cannot be written as a new SMF file

- Evidence: split from app.scope.midi.012 after reviewing `viewers/midi/document.swg` and the viewer commands.
  The reader has no SMF writer and retains neither every event nor raw source ranges. A report
  export cannot establish the timing and event-state contract needed for a playable excerpt.
- Next: define a normalized writer over the event model in app.scope.midi.005, including initial
  program/controller state, note boundaries, tempo/meter state, and End-of-Track placement.
- Done when: a selected tick range writes a new valid SMF with declared format, timing origin,
  event ordering, running-status policy, and treatment of crossing notes and unknown events;
  round-trip fixtures verify those choices and the source file remains unchanged.
- Related: app.scope.midi.005, app.scope.midi.010, app.scope.midi.012

### app.scope.midi.010 — SMF timing and structural edge cases have no explicit support matrix

- Evidence: the parser caps input at 32 MiB and one million notes, calculates PPQN duration from a
  tempo map, and has a separate SMPTE duration branch. Generated tests now cover formats 0, 1 and 2
  under PPQN and all four legal SMPTE rates, with exact-duration assertions; invalid frame codes,
  zero ticks per frame and multi-track format-0 headers are rejected. Format 2 is parsed into the
  shared score model, however, so independent track timelines and tempo maps are not preserved.
  Multiple End-of-Track cases, running-status boundaries, RIFF RMID, karaoke conventions, huge delta
  times, conflicting tempo tracks, malformed-track recovery, and summary timing labels remain
  untested or unsupported.
- Next: give format-2 tracks independent timeline/tempo state and a clear selection model, then add
  partial-track recovery fixtures for malformed events, multiple End-of-Track and running-status
  boundaries. State the RMID policy and show the format/division in the viewer summary.
- Done when: format 0/1/2 and PPQN/SMPTE behavior are declared and tested, caps report resource
  limits rather than corruption, partial tracks survive safe damage, RMID stance is explicit, and
  the viewer summary names timing mode.

### app.scope.midi.006 — Tempo, meter, key, marker, and lyric changes are reduced to first-value summary

- Evidence: the score's summary reports only the first tempo, time signature, and key signature.
  The information sheet gives the range the tempo moves through, the first meter and the first
  key, each with how many times it changes. Subsequent tempo changes affect PPQN duration
  calculation, but none of these changes has a timeline lane or a position; lyrics, markers, and
  cue points are not parsed into visible lanes.
- Next: add ruler lanes for tempo, meter, key, markers/cues, and lyrics over the exact event timeline.
- Done when: every change is positioned and selectable, ramps versus steps are not confused,
  bar numbering follows meter changes, lyrics preserve syllable/order metadata, and lane visibility
  can be configured.

### app.scope.midi.009 — The piano roll cannot zoom vertically or adapt its keyboard and note labels

- Evidence: horizontal and vertical pitch zoom work, and Page Up/Down pan the vertical viewport while
  the header stays fixed. The keyboard can be compact, standard, or wide; labels can use scientific C4
  names or MIDI key numbers, with both preferences persisted. The tooltip explains C4 = MIDI 60.
  When every note shown is on channel 10 (a selected drum track, or a drums-only piece), each key
  row tall enough for text names its General MIDI percussion sound, and the rows span the keys of
  the selected track. An accessible, persisted option now tints the seven pitch classes from each
  active key signature across the piano-roll timeline; the keyboard shows the signature at the
  first visible time. Relative major/minor signatures use their shared pitch-class set, and a
  percussion-only view receives no tonal coloring. The multi-change MIDI fixture covers C major,
  G major and G minor.
- Next: once note selection from app.scope.midi.004 exists, verify vertical fit and pitch zoom keep
  the selected notes visible and preserve their identity.
- Done when: vertical fit and zoom preserve selected notes, MIDI key number and chosen note name
  are visible, octave convention is declared, channel-10 drum maps can replace pitch names, and
  key-signature/scale highlighting is optional and accessible.
- Related: app.scope.midi.004

### app.scope.midi.011 — Large MIDI files are fully materialized and hard-capped

- Evidence: opening reads the entire file and materializes tracks and up to one million notes
  before publication. The source byte buffer is released after parsing; decoded records remain
  resident. Event-dense captures can hit the 32 MiB or note cap despite needing only a small visible
  time range.
- Next: split a bounded chunk/event index from lazily decoded visible events and publish metadata as
  soon as the header and track directory are known.
- Done when: opening and scrolling memory are explicitly bounded, note/event limits can page
  rather than fail, visible ranges decode first, analysis cancels, and exact counts distinguish
  known from still-indexing values.
- Related: app.scope.viewers.004

### app.scope.midi.001 — MIDI has no playback or synthesis

- Evidence: the viewer is a static piano roll with no play, pause, stop, seek clock, playhead,
  instrument rendering, MIDI output, or explicit silent-playback policy. The
  [File Viewer Plus 7 catalog](https://fileviewerplus.com/file_types) provides no SMF reader
  reference. Keep the piano roll as the reference for playhead and event alignment.
- Next: decide and document one bounded first path: internal General MIDI-compatible synthesis,
  system/user-selected MIDI output, or both, including sound-bank licensing and device latency.
- Done when: the decision records ownership and safety; the chosen path plays tempo changes,
  channels, programs, controllers, percussion, sustain, and note-off timing; transport stays in
  sync with the playhead; and inspection remains fully usable without an output.

### app.scope.midi.002 — MIDI transport has no loop, metronome, count-in, or playback rate

- Evidence: because there is no clocked transport, the reader also cannot loop a tick/time/measure
  range, hear or see a metronome, start with count-in, or audition at a temporary tempo percentage.
- Next: add a tempo-map-aware transport-range model after app.scope.midi.001, with musical and absolute time
  endpoints.
- Done when: loop boundaries can snap to event/beat/bar or remain exact, metronome follows time
  signature and tempo changes, rate leaves source tempo events unchanged, and all timing displays
  agree.
- Related: app.scope.midi.001

### app.scope.midi.003 — The piano roll has no playhead, overview, or direct musical-time address

- Evidence: zoom changes horizontal scale and Fit shows the complete score, but there is no
  scrollbar overview, current tick/time/bar:beat:ticks readout, Go To, selection range, or navigation
  history.
- Next: define one reversible map among SMF ticks, tempo-aware seconds, and bars/beats before adding
  address entry, playhead, range selection, and overview ruler.
- Done when: every coordinate form can be entered and copied, meter/tempo changes are handled,
  SMPTE division is not forced through PPQN arithmetic, overview drag is bounded, and history
  restores track plus time range.

### app.scope.midi.004 — Notes have no selection or detail inspector

- Evidence: notes paint by track and can be counted, but pointer/keyboard cannot select one and show
  pitch/name, start/end/duration, tick/time/bar position, channel, velocity, release velocity,
  instrument, or overlapping note relationships.
- Next: add note hit testing, single/range selection, and an inspector backed by exact parsed events.
- Done when: selected notes expose all available source and derived timing/value fields, chords
  and overlaps can be traversed, velocity is visually explainable, and Open in Binary selects the
  originating event bytes.
- Related: app.scope.hexa.002

### app.scope.midi.005 — Non-note MIDI events cannot be viewed on an event list

- Evidence: parsing uses tempo, time signature, key signature, track name, and notes, but program
  changes, controllers, pitch bend, pressure, SysEx, lyrics, markers, cue points, ports, channel
  prefixes, sequence numbers, text, and unknown meta events disappear from the dedicated view.
- Next: retain every event with tick, track, channel, decoded fields, and source byte range, then add
  a virtual filterable event list synchronized with the piano roll.
- Done when: event type/channel/track/time filters work, running status and malformed lengths are
  diagnosable, unknown payloads remain inspectable, list and roll select each other, and large event
  streams stay bounded.

### app.scope.midi.007 — Tracks and channels cannot be muted, soloed, regrouped, or understood

- Evidence: the selector shows All Tracks or one track by note count. The information sheet lists
  each lane of the roll, one track, with the first channel it plays on, the General MIDI instrument
  of the first program the track selects (the tenth channel reads as percussion) and the count of
  the notes the lane draws, whatever their channel; the roll counts them once when it is created.
  It cannot mute/solo, rename session labels, show ports, banks or later program changes, or explain
  format 0 channel mixtures.
- Next: introduce a track/channel matrix with stable colors and diagnostic mute/solo state independent
  of source events.
- Done when: track and channel filters compose, mute/solo affect display and app.scope.midi.001 playback,
  program/bank/percussion/port facts are visible over time, format 0/1/2 semantics are explicit, and
  reset restores an unfiltered score.

### app.scope.midi.008 — Controller, pitch, velocity, aftertouch, and program automation have no lanes

- Evidence: the piano roll encodes note rectangles only. Continuous and discrete performance data
  cannot be graphed, probed, correlated with notes, or checked for dense/redundant events.
- Next: add one selectable automation lane with step/linear presentation appropriate to each MIDI
  message type, then support stacked lanes under a strict drawing budget.
- Done when: CC, pitch bend, channel/poly pressure, program/bank, sustain, and velocity can be
  shown and probed; 7/14-bit values state resolution; channel scope is explicit; and dense lanes
  aggregate without losing exact event access.
