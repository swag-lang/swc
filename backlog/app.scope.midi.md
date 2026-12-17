# Swag Scope MIDI Viewer Backlog

The MIDI viewer parses Standard MIDI Files into notes, tracks, tempo, time and key signatures,
and a zoomable piano roll. The Binary viewer owns structured chunk and event bytes.

Reference product: [Synthesia](https://www.synthesiagame.com/support/guide/displaySheetMusic). It is feature evidence for this viewer, not a code or runtime dependency.

### app.scope.midi.001 — MIDI has no playback or synthesis

- Evidence: the viewer is a static piano roll with no play, pause, stop, seek clock, playhead,
  instrument rendering, MIDI output, or explicit silent-playback policy.
  [FluidSynth](https://github.com/FluidSynth/fluidsynth#readme) provides SoundFont-based SMF
  playback; the piano roll provides the basis for checking its time and event alignment.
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

- Evidence: notes paint by track or pitch and can be counted, but pointer/keyboard cannot select one and show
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

### app.scope.midi.006 — Meter, key, markers and lyrics lack navigable timeline lanes

- Evidence: the optional tempo ruler locates each authored tempo event by its tick and shows
  fractional BPM and elapsed source time for a selected mark in SMF formats 0 and 1. Active
  tempo between events and elapsed times for independent format-2 sequences remain open.
  The information sheet summarizes meter and key. Scale highlighting follows key changes in
  the pitch grid. Readers still need selectable key-change marks, a bar grid that follows
  meter changes, and lanes for lyrics, markers and cue points.
  Mido and Scope both identify the tempo change at tick 480 in Bernd Krüger's edition of Bach
  BWV 846 as occurring at 0.810811 s.
  [Published MIDI](https://raw.githubusercontent.com/cheriell/ClassicalPianoMIDI-dataset/505aef5e7539ac56cdb4cbc72d08a98bfaf7a208/midis/Bach/bach_846.mid)
- Next: show the active tempo between authored marks. Add selectable meter, key,
  marker, cue and lyric lanes that share the roll's tick scale.
- Done when: the active tempo is available between changes, changes are positioned and selectable,
  bar numbering follows meter changes, lyrics preserve syllable and source order, and lane
  visibility can be configured independently.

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

### app.scope.midi.009 — Preserve selected MIDI notes during vertical fit and pitch zoom

- Next: once app.scope.midi.004 adds note selection, check vertical fit and pitch zoom against
  selected notes, including channel-10 percussion and mixed-channel scores.
- Done when: vertical fit and zoom keep selected notes visible, preserve their identity and
  respect the existing keyboard and key-highlight presentation choices.
- Related: app.scope.midi.004

### app.scope.midi.010 — SMF timing and structural edge cases have no explicit support matrix

- Evidence: format 2 shares one score timeline and cannot preserve independent track tempos.
  Multiple End-of-Track events, running-status boundaries, RMID, karaoke conventions, huge deltas,
  conflicting tempo tracks and malformed-track recovery need explicit policies. [Mido](https://github.com/mido/mido/blob/main/docs/files/midi.rst)
  treats type-2 tracks as asynchronous and declines one global playback length.
- Next: retain independent timelines and tempo maps for format-2 tracks and add a track selection
  model. Add recovery fixtures for malformed events, multiple End-of-Track and running status.
  Set an RMID policy and name the format and timing division in the viewer summary.
- Done when: the format-2 presentation and remaining edge cases have explicit and tested behavior,
  caps report resource limits, and recoverable damage preserves partial tracks.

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

- Evidence: the reader has no SMF writer and does not retain every event or its source range.
  A playable excerpt needs the program, controller and timing state at its selected start.
- Next: define a normalized writer over the event model in app.scope.midi.005, including initial
  program/controller state, note boundaries, tempo/meter state, and End-of-Track placement.
- Done when: a selected tick range writes a new valid SMF with declared format, timing origin,
  event ordering, running-status policy, and treatment of crossing notes and unknown events;
  round-trip fixtures verify those choices and the source file remains unchanged.
- Related: app.scope.midi.005, app.scope.midi.010, app.scope.midi.012

### app.scope.midi.014 — MIDI has no optional notation reading view

- Evidence: the piano roll accurately shows pitch and time but cannot present familiar staff
  notation. [Synthesia](https://www.synthesiagame.com/support/guide/displaySheetMusic) offers a
  score beside its falling notes. MIDI has no authoritative spelling, voices or engraved rhythm,
  so notation must be labelled as an interpretation of events. MuseScore Studio's import of
  [Bach BWV 846](https://raw.githubusercontent.com/cheriell/ClassicalPianoMIDI-dataset/505aef5e7539ac56cdb4cbc72d08a98bfaf7a208/midis/Bach/bach_846.mid)
  groups the opening right and left parts into a grand staff and prints closely spaced tempo
  markings. Scope shows both parts in separate colored lanes. A notation view needs a way to
  reduce dense tempo labels while retaining access to all the original events.
- Next: define bounded, reversible quantization and clef/voice choices over the existing note and
  meter timeline, then render one track as a score synchronized with the piano roll.
- Done when: common monophonic and simple polyphonic MIDI reads as a navigable score with visible
  quantization assumptions; ambiguous passages stay inspectable in the piano roll and raw events,
  and score generation never delays the initial piano-roll view.
- Related: app.scope.midi.003, app.scope.midi.006

### app.scope.midi.016 — Explain how note-on, note-off and pedal events become displayed notes

- Evidence: `parseTrack` has one active note slot per channel and pitch. A repeated note-on closes
  that slot, an unmatched note-off is dropped, and track end closes surviving notes. The roll
  does not show these recovery decisions or distinguish key release from pedal-held sounding time.
  [pretty_midi](https://github.com/craffel/pretty-midi/blob/main/pretty_midi/pretty_midi.py) makes
  the sustain threshold an explicit piano-roll setting.
- Next: retain the event pair and termination reason for each displayed note, and test the
  overlapping/retriggered note, missing note-off, zero-velocity note-on and sustain cases.
- Done when: the roll can distinguish key-down and sounding duration; inferred ends and unmatched
  events appear as navigable findings; and playback, event inspection and excerpt export share a
  documented pairing policy.
- Related: app.scope.midi.001, app.scope.midi.004, app.scope.midi.005, app.scope.midi.013

### app.scope.midi.017 — Summarize pitch, velocity and activity in a selected score range

- Evidence: the information sheet reports aggregate track and note counts and the global pitch
  extent. It cannot show per-track pitch-class distribution, velocity range, density or polyphony
  over time. [pretty_midi](https://github.com/craffel/pretty-midi/blob/main/pretty_midi/pretty_midi.py)
  computes chroma and instrument-filtered piano-roll data.
- Next: add cancellable aggregates for the visible or selected interval and active track/channel
  filters, beginning with pitch-class and velocity distributions.
- Done when: readers can trace bins and dense intervals to actual notes, weighted versus count
  measures are stated, pitched and percussion events stay separate, and results use bounded memory.
- Related: app.scope.midi.003, app.scope.midi.007, app.scope.midi.011
