#global #[Swag.StrictSafety]
#global internal
#global namespace Viewers.Midi

using Core, Core.Errors

private const FileLimit = 32 * 1024 * 1024_u64
private const NoteLimit = 1_000_000_u64

// Channel messages kept for playback. A capture that holds more is shown without being played.
private const PerformanceLimit = 4_000_000_u64

// One channel message at its place in the file.
private struct ChannelMessage
{
    tick:   u64
    order:  u32     // Rank in the file, which orders the messages of one tick.
    track:  u32
    status: u8
    data1:  u8
    data2:  u8
}

// The channel messages gathered while the tracks are parsed.
private struct Recording
{
    messages: Array!{ChannelMessage}
    isKept:   bool     // Cleared for a score that is not to be played.
}

// What ended a note.
enum NoteEnding
{
    Released        // A note-off, or a note-on of velocity zero.
    Retriggered     // Another note-on of the same channel and key, with no release between.
    Unreleased      // The end of the track: the file never released the note.
}

// One sounding note, from its note-on tick to its note-off tick.
struct Note
{
    startTick: u64
    endTick:   u64
    track:     u32
    channel:   u8
    key:       u8
    velocity:  u8
    ending:    NoteEnding
}

impl Note
{
    // Reports whether the note is a hit rather than a held pitch: General MIDI reserves the tenth
    // channel for percussion, whose note-off says nothing a reader hears, so its notes are drawn
    // where they strike and nothing longer.
    mtd const isHit()->bool => .channel == 9
}

// Name and event counts of one track chunk.
struct Track
{
    name:       String
    eventCount: u64
    noteCount:  u64
    lastTick:   u64
    program:    s32 = -1     // First General MIDI program the track selects, negative when it selects none.
}

// A tempo change, in microseconds per quarter note from `tick` on.
struct Tempo
{
    tick: u64
    microsPerQuarter: u32
    elapsedSeconds:   f64 = -1     // Time on a shared score axis, absent for independent format-2 sequences.
}

// A meter change, such as 3/4, from `tick` on.
struct TimeSignature
{
    tick:        u64
    numerator:   u8
    denominator: u32
}

// A stretch of bars of one length, from `tick` on, which is the start of bar `firstBar`.
struct BarSegment
{
    tick:     u64
    firstBar: u64     // Zero-based number of the bar that starts at `tick`.
    barTicks: u64     // Ticks of each bar of the stretch.
}

// A key change from `tick` on: sharps are positive and flats negative.
struct KeySignature
{
    tick:   u64
    sharps: s32
    minor:  bool
}

// A stretch of the score read at one speed, from `tick` on.
struct TimeSegment
{
    tick:           u64
    seconds:        f64     // Time of `tick`.
    secondsPerTick: f64
}

// A Standard MIDI File reduced to what the piano roll shows and plays: its notes, tracks, timing
// and channel messages.
struct Document
{
    title:           String     // The sequence name the first track carries, or the file name.
    format:          u16
    division:        u16
    declaredTracks:  u16
    tracks:          Array!{Track}
    notes:           Array!{Note}
    tempos:          Array!{Tempo}
    timeSignatures:  Array!{TimeSignature}
    keySignatures:   Array!{KeySignature}
    bars:            Array!{BarSegment}           // The bar lengths of the score in order; the first starts at tick 0.
    timeline:        Array!{TimeSegment}          // The speeds of the score in order; the first starts at tick 0.
    performance:     Array!{Audio.Midi.Event}     // Channel messages of a playable score, grouped by track.
    isPlayable:      bool     // Whether `performance` holds the whole score.
    durationTicks:   u64
    durationSeconds: f64
    longestNote:     u64     // Length in ticks of the longest note.

    // What the note pairing had to decide: a release with no sounding note is dropped, and a note
    // the file does not release is ended at its retrigger or at the end of its track.
    unmatchedNoteOffs: u64
    retriggeredNotes:  u64
    unreleasedNotes:   u64
    minKey:          u8 = 127
    maxKey:          u8
}

// Names the major key of a signature with `sharps` sharps, or flats when negative.
private func keySignatureName(sharps: s32)->string
{
    switch sharps
    {
    case -7: return "C-flat"
    case -6: return "G-flat"
    case -5: return "D-flat"
    case -4: return "A-flat"
    case -3: return "E-flat"
    case -2: return "B-flat"
    case -1: return "F"
    case 0:  return "C"
    case 1:  return "G"
    case 2:  return "D"
    case 3:  return "A"
    case 4:  return "E"
    case 5:  return "B"
    case 6:  return "F-sharp"
    case 7:  return "C-sharp"
    }

    return "?"
}

impl TimeSegment
{
    mtd const secondsAt(tick: f64)->f64 => .seconds + (tick - cast(f64, .tick)) * .secondsPerTick
}

impl Document
{
    // Returns the place in the score reached after `seconds`, in ticks and fractions of a tick.
    mtd const tickAtSeconds(seconds: f64)->f64
    {
        if .timeline.isEmpty()
        {
            return 0
        }

        let segment = ref .timeline[.segmentAt(seconds)]
        return cast(f64, segment.tick) + Math.max(seconds - segment.seconds, 0) / segment.secondsPerTick
    }

    // Returns the time `tick` is reached at, in seconds.
    mtd const secondsAtTick(tick: f64)->f64
    {
        var first = 0_u64
        var last  = .timeline.count
        while first < last
        {
            let middle = first + (last - first) / 2
            if cast(f64, .timeline[middle].tick) <= tick
            {
                first = middle + 1
            }
            else
            {
                last = middle
            }
        }

        return first ? .timeline[first - 1].secondsAt(tick) : 0
    }

    // Returns the tempo in force after `seconds`, in quarter notes per minute, or zero for a score
    // timed by film frames, which has none.
    mtd const beatsPerMinuteAt(seconds: f64)->f64
    {
        if .division & 0x8000 or .timeline.isEmpty()
        {
            return 0
        }

        return 60 / (.timeline[.segmentAt(seconds)].secondsPerTick * cast(f64, .division))
    }

    // Returns the last segment that starts at or before `seconds`.
    private mtd const segmentAt(seconds: f64)->u64
    {
        var first = 0_u64
        var last  = .timeline.count
        while first < last
        {
            let middle = first + (last - first) / 2
            if .timeline[middle].seconds <= seconds
            {
                first = middle + 1
            }
            else
            {
                last = middle
            }
        }

        return first ? first - 1 : 0
    }

    // Returns the zero-based number of the bar `tick` falls in.
    mtd const barAtTick(tick: u64)->u64
    {
        var first = 0_u64
        var last  = .bars.count
        while first < last
        {
            let middle = first + (last - first) / 2
            if .bars[middle].tick <= tick
            {
                first = middle + 1
            }
            else
            {
                last = middle
            }
        }

        if not first
        {
            return 0
        }

        let segment = ref .bars[first - 1]
        return segment.firstBar + (tick - segment.tick) / segment.barTicks
    }

    // Returns the tick the zero-based bar `bar` starts at.
    mtd const barStartTick(bar: u64)->u64
    {
        var first = 0_u64
        var last  = .bars.count
        while first < last
        {
            let middle = first + (last - first) / 2
            if .bars[middle].firstBar <= bar
            {
                first = middle + 1
            }
            else
            {
                last = middle
            }
        }

        if not first
        {
            return 0
        }

        let segment = ref .bars[first - 1]
        return segment.tick + (bar - segment.firstBar) * segment.barTicks
    }

    // Returns the first time signature as numerator/denominator, or 4/4 when the file declares none.
    mtd const meterText()->String
    {
        if .timeSignatures.isEmpty()
        {
            return "4/4"
        }

        let meter = ref .timeSignatures[0]
        return Format.toString("%/%", meter.numerator, meter.denominator)
    }

    // Returns the first key signature in words, or C major when the file declares none.
    mtd const keyText()->String
    {
        if .keySignatures.isEmpty()
        {
            return Format.toString("C %", texts().ui_Major)
        }

        let key = ref .keySignatures[0]
        return Format.toString("% %",
                               keySignatureName(key.sharps),
                               key.minor ? texts().ui_Minor : texts().ui_Major)
    }

    // Returns the tempo in beats per minute, as the range it moves through when it changes, followed
    // by how many times it changes; 120 when the file declares none.
    mtd const tempoText()->String
    {
        var low     = Swag.U32.Max
        var high    = 0_u32
        var changes = 0_u64
        var last    = 0_u32
        for tempo in .tempos where tempo.microsPerQuarter
        {
            let bpm = 60_000_000_u32 / tempo.microsPerQuarter
            if high and bpm != last
            {
                changes += 1
            }

            low  = Math.min(low, bpm)
            high = Math.max(high, bpm)
            last = bpm
        }

        if not high
        {
            return Format.toString("% BPM", .bpm())
        }

        if low == high
        {
            return Format.toString("% BPM", low)
        }

        return Format.toString("%–% BPM · %", low, high, changeCountText(changes))
    }

    // Returns the first time signature, followed by how many times the meter changes.
    mtd const meterChangesText()->String
    {
        var changes = 0_u64
        for index in 1 until .timeSignatures.count
        {
            let previous = ref .timeSignatures[index - 1]
            let meter    = ref .timeSignatures[index]
            if meter.numerator != previous.numerator or meter.denominator != previous.denominator
            {
                changes += 1
            }
        }

        return changes ? Format.toString("% · %", .meterText(), changeCountText(changes)) : .meterText()
    }

    // Returns the first key signature, followed by how many times the key changes.
    mtd const keyChangesText()->String
    {
        var changes = 0_u64
        for index in 1 until .keySignatures.count
        {
            let previous = ref .keySignatures[index - 1]
            let key      = ref .keySignatures[index]
            if key.sharps != previous.sharps or key.minor != previous.minor
            {
                changes += 1
            }
        }

        return changes ? Format.toString("% · %", .keyText(), changeCountText(changes)) : .keyText()
    }

    // Returns the first tempo in beats per minute, or 120 when the file declares none.
    mtd const bpm()->u32
    {
        if .tempos.isEmpty() or not .tempos[0].microsPerQuarter
        {
            return 120
        }

        return 60_000_000_u32 / .tempos[0].microsPerQuarter
    }
}

// A MIDI variable-length quantity: its value, the offset that follows it, and whether it ended
// within the four bytes the format allows.
private struct Vlq
{
    value: u64
    next:  u64
    valid: bool
}

// Bounded readers over the raw file: MIDI stores every multi-byte number big-endian.
private func hasBytes(bytes: [..] const u8, offset, count: u64)->bool => offset <= bytes.count and count <= bytes.count - offset

private func matchesAt(bytes: [..] const u8, offset: u64, tag: string)->bool
{
    if not hasBytes(bytes, offset, tag.count)
    {
        return false
    }

    return Slice.equals(bytes[offset until offset + tag.count], cast([..] const u8, tag))
}

private func readU16(bytes: [..] const u8, offset: u64)->u16 => Math.make16(bytes[offset], bytes[offset + 1])

private func readU32(bytes: [..] const u8, offset: u64)->u32
{
    return Math.make32(bytes[offset], bytes[offset + 1], bytes[offset + 2], bytes[offset + 3])
}

// MIDI's SMPTE division stores a negative frame-rate code in its high byte and ticks per frame
// in its low byte. Only the four rates named by SMF are valid.
private func validDivision(division: u16)->bool
{
    if not (division & 0x8000)
    {
        return division != 0
    }

    let frameCode     = cast(u8, division >> 8)
    let ticksPerFrame = cast(u8, division & 0xFF)
    return ticksPerFrame != 0 and
           (frameCode == 0xE8 or frameCode == 0xE7 or frameCode == 0xE3 or frameCode == 0xE2)
}

// Reads a MIDI variable-length quantity at `at`. The result is invalid when it runs past `end` or
// past four bytes.
private func readVlq(bytes: [..] const u8, at, end: u64)->Vlq
{
    var result: #returntype
    result.next = at
    for _ in 4
    {
        if result.next >= end
        {
            return result
        }

        let value = bytes[result.next]
        result.next  += 1
        result.value = (result.value << 7) | cast(u64, value & 0x7F)
        if not (value & 0x80)
        {
            result.valid = true
            return result
        }
    }

    return result
}

// Reads a meta-event text for display: control bytes become dots, and so do bytes above 127 when
// the text is not valid UTF-8.
private func readText(bytes: [..] const u8, at, length: u64)->String
{
    if not length
    {
        return {}
    }

    var text: Array!{u8}
    text.reserve(length)
    for index in length
    {
        let value = bytes[at + index]
        text.add(value < 32 or value == 127 ? '.'_u8 : value)
    }

    if Utf8.isValid(text.toSlice())
    {
        return cast(string, text.toSlice())
    }

    for ref value in text where deref value >= 128
    {
        deref value = '.'_u8
    }

    return cast(string, text.toSlice())
}

// Ends the note an `active` slot holds, as a one-based index into the notes, and frees the slot.
// Returns false when the slot holds none.
private func closeNote(document: *Document, active: *u64, tick: u64, ending: NoteEnding)->bool
{
    if not deref active
    {
        return false
    }

    let note = ref document.notes[deref active - 1]
    note.endTick = Math.max(tick, note.startTick + 1)
    note.ending  = ending
    deref active = 0
    return true
}

// Parses the events of one track chunk, adding its notes, tempos, and time and key signatures to
// `document`. Fails on any malformed event; notes still sounding at the end of the track are closed
// there.
private func parseTrack(document: *Document, recording: *Recording, bytes: [..] const u8, trackIndex: u32, at, end: u64) fail
{
    var track:   Track
    var active:  [16 * 128] u64
    var scan = at
    var tick:    u64
    var running: u8

    while scan < end
    {
        let delta = readVlq(bytes, scan, end)
        if not delta.valid
        {
            fail InvalidFormatError{Errors.mkString(texts().err_Event)}
        }

        tick += delta.value
        scan = delta.next
        if scan >= end
        {
            fail InvalidFormatError{Errors.mkString(texts().err_Event)}
        }

        // An event may reuse the last channel status instead of spelling it again.
        let first = bytes[scan]
        var status: u8
        if first & 0x80
        {
            status = first
            scan   += 1
        }
        else
        {
            status = running
        }

        if status < 0x80
        {
            fail InvalidFormatError{Errors.mkString(texts().err_Event)}
        }

        if status < 0xF0
        {
            // Channel messages carry one or two data bytes.
            running = status
            let kind  = status >> 4
            let count = kind == 0xC or kind == 0xD ? 1_u64 : 2_u64
            if not hasBytes(bytes, scan, count) or scan + count > end
            {
                fail InvalidFormatError{Errors.mkString(texts().err_Event)}
            }

            let data1 = bytes[scan]
            let data2 = count == 2 ? bytes[scan + 1] : 0
            if data1 & 0x80 or data2 & 0x80
            {
                fail InvalidFormatError{Errors.mkString(texts().err_Event)}
            }

            scan += count

            if recording.isKept
            {
                if recording.messages.count < PerformanceLimit
                {
                    recording.messages.add({tick, cast(u32, recording.messages.count), trackIndex, status, data1, data2})
                }
                else
                {
                    recording.isKept = false
                    recording.messages.free()
                }
            }

            // The first program a track selects names the instrument it plays.
            if kind == 0xC and track.program < 0
            {
                track.program = cast(s32, data1)
            }

            if kind == 0x8 or kind == 0x9
            {
                let channel = status & 0x0F
                let key     = data1
                let index   = cast(u64, channel) * 128 + key
                if kind == 0x8 or data2 == 0
                {
                    if not closeNote(document, ref active[index], tick, .Released)
                    {
                        document.unmatchedNoteOffs += 1
                    }
                }
                else
                {
                    if closeNote(document, ref active[index], tick, .Retriggered)
                    {
                        document.retriggeredNotes += 1
                    }

                    if document.notes.count >= NoteLimit
                    {
                        fail UnsupportedFormatError{Errors.mkString(texts().err_TooManyNotes)}
                    }

                    document.notes.add(Note{tick, Swag.U64.Max, trackIndex, channel, key, data2})
                    active[index]   = document.notes.count
                    track.noteCount += 1
                    document.minKey = Math.min(document.minKey, key)
                    document.maxKey = Math.max(document.maxKey, key)
                }
            }
        }
        else if status == 0xFF
        {
            // Meta events carry a kind and a variable-length payload.
            running = 0
            if scan >= end
            {
                fail InvalidFormatError{Errors.mkString(texts().err_Event)}
            }

            let kind   = bytes[scan]
            let length = readVlq(bytes, scan + 1, end)
            if not length.valid or length.value > end - length.next
            {
                fail InvalidFormatError{Errors.mkString(texts().err_Event)}
            }

            let body = length.next

            switch kind
            {
            case 0x03 where track.name.isEmpty():
                track.name = readText(bytes, body, length.value)

            case 0x51 where length.value == 3:
                let micros = Math.make32(0, bytes[body], bytes[body + 1], bytes[body + 2])
                if micros
                {
                    document.tempos.add(Tempo{tick, micros})
                }

            case 0x58 where length.value == 4 and bytes[body + 1] < 16:
                document.timeSignatures.add(TimeSignature{tick, bytes[body], 1_u32 << bytes[body + 1]})

            case 0x59 where length.value == 2:
                let encoded = cast(s32, bytes[body])
                let sharps  = encoded >= 128 ? encoded - 256 : encoded
                document.keySignatures.add(KeySignature{tick, sharps, bytes[body + 1] != 0})
            }

            scan = body + length.value
        }
        else if status == 0xF0 or status == 0xF7
        {
            // Skip system-exclusive data and clear the running status.
            running = 0
            let length = readVlq(bytes, scan, end)
            if not length.valid or length.value > end - length.next
            {
                fail InvalidFormatError{Errors.mkString(texts().err_Event)}
            }

            scan = length.next + length.value
        }
        else
        {
            fail InvalidFormatError{Errors.mkString(texts().err_Event)}
        }

        track.eventCount += 1
    }

    track.lastTick = tick
    for ref slot in active
    {
        if closeNote(document, slot, tick, .Unreleased)
        {
            document.unreleasedNotes += 1
        }
    }

    if trackIndex == 0 and not track.name.isEmpty()
    {
        document.title = track.name
    }

    if track.name.isEmpty()
    {
        track.name = Format.toString(texts().ui_TrackName, trackIndex + 1)
    }

    document.durationTicks = Math.max(document.durationTicks, tick)
    document.tracks.add(#move track)
}

private func secondsPerTick(microsPerQuarter, division: u64)->f64
{
    return cast(f64, microsPerQuarter) / (cast(f64, division) * 1_000_000)
}

// Times the score and its tempo marks from the SMPTE clock or by walking the tempo map from
// the default of 120 beats per minute. Format 2 has no shared elapsed-time axis for its marks.
private func computeDuration(document: *Document)
{
    let shared = document.format != 2
    if document.division & 0x8000
    {
        let encoded = cast(u8, document.division >> 8)
        let frames  = encoded == 0xE3 ? 30_000.0 / 1_001.0 : cast(f64, 256_u32 - encoded)
        let ticks   = cast(f64, document.division & 0xFF)
        if frames > 0 and ticks > 0
        {
            let ticksPerSecond = frames * ticks
            document.timeline.add({0, 0, 1 / ticksPerSecond})
            document.durationSeconds = cast(f64, document.durationTicks) / ticksPerSecond
            if shared
            {
                for ref tempo in document.tempos
                {
                    tempo.elapsedSeconds = cast(f64, tempo.tick) / ticksPerSecond
                }
            }
        }

        return
    }

    let quarter = cast(u64, document.division)
    if not quarter
    {
        return
    }

    document.tempos.sort(func(a, b) => a.tick <=> b.tick)
    var previous: u64
    var micros = 500_000_u64
    document.timeline.add({0, 0, secondsPerTick(micros, quarter)})
    for ref tempo in document.tempos where tempo.tick <= document.durationTicks
    {
        document.durationSeconds += cast(f64, tempo.tick - previous) * cast(f64, micros)
                                    / (cast(f64, quarter) * 1_000_000)
        if shared
        {
            tempo.elapsedSeconds = document.durationSeconds
        }

        previous = tempo.tick
        micros   = tempo.microsPerQuarter
        document.timeline.add({tempo.tick, document.durationSeconds, secondsPerTick(micros, quarter)})
    }

    document.durationSeconds += cast(f64, document.durationTicks - previous) * cast(f64, micros)
                                / (cast(f64, quarter) * 1_000_000)
}

// Lays the meter changes out as bars. A score reads 4/4 until its first signature, and a change
// that falls inside a bar cuts it short and starts a new one there.
private func computeBars(document: *Document)
{
    let beat = documentBeatTicks(document)
    document.bars.add({0, 0, beat * 4})
    for meter in document.timeSignatures
    {
        let numerator   = Math.max(cast(u64, meter.numerator), 1)
        let denominator = Math.max(cast(u64, meter.denominator), 1)
        let barTicks    = Math.max(beat * numerator * 4 / denominator, 1)
        let previous    = ref document.bars[document.bars.count - 1]
        if meter.tick == previous.tick
        {
            previous.barTicks = barTicks
        }
        else if barTicks != previous.barTicks or (meter.tick - previous.tick) % previous.barTicks
        {
            let elapsed = (meter.tick - previous.tick + previous.barTicks - 1) / previous.barTicks
            document.bars.add({meter.tick, previous.firstBar + elapsed, barTicks})
        }
    }
}

// Gives the document the messages of `recording`, in playing order and at their time.
//
// The tracks of a format 2 file are pieces of their own, which nothing plays together: only a file
// with one track is playable.
private func publishPerformance(document: *Document, recording: *Recording)
{
    if not recording.isKept or
       document.timeline.isEmpty() or
       (document.format == 2 and document.tracks.count != 1)
    {
        return
    }

    recording.messages.sort(func(a, b) => a.tick == b.tick ? a.order <=> b.order : a.tick <=> b.tick)
    document.performance.reserve(recording.messages.count)
    var at = 0_u64
    for message in recording.messages
    {
        while at + 1 < document.timeline.count and document.timeline[at + 1].tick <= message.tick
        {
            at += 1
        }

        document.performance.add({document.timeline[at].secondsAt(cast(f64, message.tick)), message.track, message.status, message.data1, message.data2})
    }

    document.isPlayable = true
}

// Loads and parses a Standard MIDI File, with the messages that play it.
//
// Fails as [[readDocument]] does.
func loadDocument(fileName: string)->Document fail => try readDocument(fileName, keepsPerformance: true)

// Loads and parses a Standard MIDI File, and keeps its channel messages when `keepsPerformance`.
//
// Fails when the file cannot be read, is over 32 MiB, has a malformed header, track chain, or
// event, or holds more notes than the viewer can display safely.
func readDocument(fileName: string, keepsPerformance: bool)->Document fail
{
    let info = try File.info(fileName)
    if info.size > FileLimit
    {
        fail UnsupportedFormatError{Errors.mkString(texts().err_TooLarge)}
    }

    let content = try File.readAllBytes(fileName)
    let bytes   = content.toSlice()
    if not hasBytes(bytes, 0, 14) or not matchesAt(bytes, 0, "MThd")
    {
        fail InvalidFormatError{Errors.mkString(texts().err_Header)}
    }

    let headerLength = cast(u64, readU32(bytes, 4))
    if headerLength < 6 or not hasBytes(bytes, 8, headerLength)
    {
        fail InvalidFormatError{Errors.mkString(texts().err_Header)}
    }

    with var result: #returntype
    {
        .format         = readU16(bytes, 8)
        .declaredTracks = readU16(bytes, 10)
        .division       = readU16(bytes, 12)
    }

    if result.format > 2 or
       not result.declaredTracks or
       not validDivision(result.division) or
       (result.format == 0 and result.declaredTracks != 1)
    {
        fail InvalidFormatError{Errors.mkString(texts().err_Header)}
    }

    var recording = Recording{isKept: keepsPerformance}
    var scan      = 8 + headerLength
    for trackIndex in result.declaredTracks
    {
        if not hasBytes(bytes, scan, 8) or not matchesAt(bytes, scan, "MTrk")
        {
            fail InvalidFormatError{Errors.mkString(texts().err_Track)}
        }

        let length = cast(u64, readU32(bytes, scan + 4))
        let body   = scan + 8
        if length > bytes.count - body
        {
            fail InvalidFormatError{Errors.mkString(texts().err_Track)}
        }

        try parseTrack(ref result, ref recording, bytes, trackIndex, body, body + length)
        scan = body + length
    }

    if result.notes.isEmpty()
    {
        result.minKey = 48
        result.maxKey = 72
    }

    if result.title.isEmpty()
    {
        result.title = Path.fileNameWithoutExtension(fileName) orelse ""
    }

    // Draw simultaneous notes in file track order, including when pitches overlap.
    result.notes.sort(func(a, b) => a.startTick == b.startTick ? a.track <=> b.track : a.startTick <=> b.startTick)
    for note in result.notes
    {
        result.longestNote = Math.max(result.longestNote, note.endTick - note.startTick)
    }

    // Each track of a type 1 file may carry its own changes; the timeline orders them all.
    result.tempos.sort(func(a, b) => a.tick <=> b.tick)
    result.timeSignatures.sort(func(a, b) => a.tick <=> b.tick)
    result.keySignatures.sort(func(a, b) => a.tick <=> b.tick)
    computeDuration(ref result)
    computeBars(ref result)
    publishPerformance(ref result, ref recording)
    return result
}
