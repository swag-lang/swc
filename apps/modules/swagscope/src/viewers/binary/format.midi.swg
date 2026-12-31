#global #[Swag.StrictSafety]
#global internal
#global namespace Viewers.Binary

using Core

// Returns whether the file is a Standard MIDI File.
func isMidiFile(image: *BinaryImage)->bool => image.matches(0, "MThd")

// One variable-length quantity and the first byte after it.
private struct MidiNumber
{
    value: u64
    next:  u64
    valid: bool
}

// Facts gathered while one track's events are walked.
private struct MidiTrackResult
{
    name:     String
    events:   u64
    lastTick: u64
    complete: bool
    ended:    bool
}

// Adds an SMF header and every track event stream.
func reportMidiFile(image: *BinaryImage, report: *Report)
    where ends report.rows
    where ends report.summary
    where ends report.formatName
{
    image.bigEndian = true

    let texts        = texts()
    let headerLength = cast(u64, image.u32At(4))
    let format       = image.u16At(8)
    let trackCount   = image.u16At(10)
    let division     = image.u16At(12)
    let headerSize   = Math.min(8 + headerLength, image.bytes.count)
    let formatName   = midiFormatName(format)
    let divisionText = midiDivisionText(division)

    report.beginGroup(texts.midi_File, formatName, "", offset: 0, length: headerSize, open: true)
    report.field(0, 4, texts.fld_ChunkType, image.fixedTextAt(0, 4))
    report.sizeField(4, 4, texts.midi_Length, headerLength)
    report.numField(8, 2, texts.midi_Format, cast(u64, format), formatName)
    report.numField(10, 2, texts.midi_Tracks, cast(u64, trackCount))
    report.numField(12, 2, texts.midi_Division, cast(u64, division), divisionText)
    report.endGroup()

    var scan        = headerSize
    var tracks      = 0_u64
    var totalEvents = 0_u64
    var complete    = headerLength >= 6
    report.beginGroup(texts.midi_Tracks, "", "", offset: scan, length: image.bytes.count - scan, open: true)

    while complete and tracks < cast(u64, trackCount)
    {
        if not image.has(scan, 8) or not image.matches(scan, "MTrk")
        {
            complete = false
            break
        }

        let length = cast(u64, image.u32At(scan + 4))
        let bodyAt = scan + 8
        if length > image.bytes.count - bodyAt
        {
            complete = false
            break
        }

        let shown = tracks < ListLimit
        var trackRow: u64
        if shown
        {
            let label = Format.toString(texts.midi_Track, tracks + 1)
            trackRow = report.rows.count
            report.beginGroup(label, "", "", offset: bodyAt, length: length)
            report.field(scan, 4, texts.fld_ChunkType, image.fixedTextAt(scan, 4))
            report.sizeField(scan + 4, 4, texts.midi_Length, length)
        }

        let track = reportMidiTrack(image, report, bodyAt, bodyAt + length, shown)
        if shown
        {
            let counted = countText(track.events, texts.word_Event, texts.word_Events)
            report.rows[trackRow].value  = #move counted
            report.rows[trackRow].detail = #move track.name
            report.endGroup()
        }

        totalEvents += track.events
        complete    = track.complete
        tracks      += 1
        scan        = bodyAt + length
    }

    if not complete
    {
        report.note(texts.midi_Malformed)
    }

    report.listCut(Math.min(tracks, ListLimit), cast(u64, trackCount))
    report.endGroup()

    let countedTracks = countText(tracks, texts.word_Track, texts.word_Tracks)
    let countedEvents = countText(totalEvents, texts.word_Event, texts.word_Events)
    report.formatName = texts.midi_File
    report.summary    = Format.toString("% · % · %", texts.midi_File, countedTracks, countedEvents)
}

// Adds one track's events and returns its name, extent, and completeness.
private func reportMidiTrack(image: *BinaryImage, report: *Report, at, end: u64, show: bool)->MidiTrackResult
{
    var result: #returntype
    result.complete = true
    var scan = at
    var running: u8

    while scan < end
    {
        let delta = midiNumber(image, scan, end)
        if not delta.valid
        {
            result.complete = false
            break
        }

        result.lastTick += delta.value
        let eventAt = delta.next
        if eventAt >= end
        {
            result.complete = false
            break
        }

        let first = image.u8At(eventAt)
        var status: u8
        var dataAt: u64
        if first & 0x80
        {
            status = first
            dataAt = eventAt + 1
        }
        else
        {
            status = running
            dataAt = eventAt
        }

        if status < 0x80
        {
            result.complete = false
            break
        }

        let shown = show and result.events < ListLimit
        if status < 0xF0
        {
            running = status
            let kind  = status >> 4
            let count = kind == 0xC or kind == 0xD ? 1_u64 : 2_u64
            if not image.has(dataAt, count) or
               dataAt + count > end or
               image.u8At(dataAt) & 0x80 or
               (count == 2 and image.u8At(dataAt + 1) & 0x80)
            {
                result.complete = false
                break
            }

            let next = dataAt + count
            if shown
            {
                reportMidiChannelEvent(image, report, scan, next, status, dataAt, result.lastTick)
            }

            scan = next
        }
        else if status == 0xFF
        {
            running = 0
            if dataAt >= end
            {
                result.complete = false
                break
            }

            let kind   = image.u8At(dataAt)
            let length = midiNumber(image, dataAt + 1, end)
            if not length.valid or length.value > end - length.next
            {
                result.complete = false
                break
            }

            let next = length.next + length.value
            if kind == 0x2F
            {
                result.ended = true
            }

            if shown
            {
                reportMidiMetaEvent(image, report, ref result, scan, next, kind, length.next, length.value, result.lastTick)
            }
            else if kind == 0x03 and result.name.isEmpty()
            {
                result.name = image.fixedTextAt(length.next, length.value)
            }

            scan = next
        }
        else if status == 0xF0 or status == 0xF7
        {
            running = 0
            let length = midiNumber(image, dataAt, end)
            if not length.valid or length.value > end - length.next
            {
                result.complete = false
                break
            }

            let next = length.next + length.value
            if shown
            {
                let value  = displaySize(length.value)
                let detail = Format.toString(texts().midi_At, result.lastTick)
                report.field(scan, next - scan, status == 0xF0 ? texts().midi_SysEx : texts().midi_SysExContinue, value, detail)
            }

            scan = next
        }
        else
        {
            result.complete = false
            break
        }

        result.events += 1
    }

    if show
    {
        report.listCut(Math.min(result.events, ListLimit), result.events)
        if result.complete and not result.ended
        {
            report.note(texts().midi_NoEnd)
        }
    }

    return result
}

// Adds one channel event, preserving its MIDI name and the channel it addresses.
private func reportMidiChannelEvent(image: *BinaryImage, report: *Report, at, next: u64, status: u8, dataAt, tick: u64)
{
    let kind    = status >> 4
    let channel = cast(u64, status & 0x0F) + 1
    let first   = cast(u64, image.u8At(dataAt))
    let second  = next - dataAt == 2 ? cast(u64, image.u8At(dataAt + 1)) : 0
    let detail  = Format.toString(texts().midi_AtChannel, tick, channel)

    var value: String
    switch kind
    {
    case 0x8, 0x9, 0xA: value = Format.toString(texts().midi_Velocity, first, second)
    case 0xB:           value = Format.toString("% = %", first, second)
    case 0xC, 0xD:      value = Format.toString("%", first)
    case 0xE:           value = Format.toString("%", first | second << 7)
    }

    report.field(at, next - at, midiChannelEventName(kind), value, detail)
}

// Adds one meta event, decoding the musical metadata readers look for first.
private func reportMidiMetaEvent(image: *BinaryImage, report: *Report, track: *MidiTrackResult, at, next: u64, kind: u8, bodyAt, length, tick: u64)
{
    let label  = midiMetaEventName(kind)
    let detail = Format.toString(texts().midi_At, tick)
    var value: String

    switch kind
    {
    case 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07:
        value = image.fixedTextAt(bodyAt, length)
        if kind == 0x03 and track.name.isEmpty()
        {
            track.name = value
        }

    case 0x20, 0x21:
        if length
        {
            value = Format.toString("%", image.u8At(bodyAt))
        }

    case 0x51:
        if length == 3
        {
            let micros = image.scalarAt(bodyAt, 3)
            if micros
            {
                value = Format.toString("% BPM", 60_000_000_u64 / micros)
            }
        }

    case 0x54:
        if length == 5
        {
            value = Format.toString("%:%:%:%.%", image.u8At(bodyAt), image.u8At(bodyAt + 1), image.u8At(bodyAt + 2), image.u8At(bodyAt + 3), image.u8At(bodyAt + 4))
        }

    case 0x58:
        if length == 4
        {
            let power = image.u8At(bodyAt + 1)
            if power < 64
            {
                let denominator = 1_u64 << power
                value = Format.toString("%/%", image.u8At(bodyAt), denominator)
            }
        }

    case 0x59:
        if length == 2
        {
            let encoded   = cast(s32, image.u8At(bodyAt))
            let signature = midiKeyName(encoded >= 128 ? encoded - 256 : encoded)
            let mode      = image.u8At(bodyAt + 1) ? texts().midi_Minor : texts().midi_Major
            value = Format.toString("% %", signature, mode)
        }

    default:
        if length
        {
            value = displaySize(length)
        }
    }

    report.field(at, next - at, label, value, detail)
}

// Reads the big-endian, seven-bits-per-byte integer used for delta times and payload lengths.
private func midiNumber(image: *BinaryImage, at, end: u64)->MidiNumber
{
    var result: #returntype
    result.next = at

    for _ in 4
    {
        if result.next >= end
        {
            return result
        }

        let value = image.u8At(result.next)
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

private func midiFormatName(value: u16)->string
{
    switch value
    {
    case 0: return "format 0"
    case 1: return "format 1"
    case 2: return "format 2"
    }

    return "?"
}

private func midiDivisionText(value: u16)->String
{
    if not (value & 0x8000)
    {
        return Format.toString(texts().midi_TicksQuarter, value)
    }

    let frames = 256_u64 - cast(u64, value >> 8)
    let ticks  = cast(u64, value & 0xFF)
    return Format.toString(texts().midi_Smpte, frames, ticks)
}

private func midiChannelEventName(kind: u8)->string
{
    switch kind
    {
    case 0x8: return texts().midi_NoteOff
    case 0x9: return texts().midi_NoteOn
    case 0xA: return texts().midi_PolyPressure
    case 0xB: return texts().midi_ControlChange
    case 0xC: return texts().midi_ProgramChange
    case 0xD: return texts().midi_ChannelPressure
    case 0xE: return texts().midi_PitchBend
    }

    return "?"
}

// Names a meta-event `kind` as the Standard MIDI File specification does.
private func midiMetaEventName(kind: u8)->string
{
    switch kind
    {
    case 0x00: return texts().midi_Sequence
    case 0x01: return texts().midi_Text
    case 0x02: return texts().midi_Copyright
    case 0x03: return texts().midi_TrackName
    case 0x04: return texts().midi_Instrument
    case 0x05: return texts().midi_Lyric
    case 0x06: return texts().midi_Marker
    case 0x07: return texts().midi_Cue
    case 0x20: return texts().midi_ChannelPrefix
    case 0x21: return texts().midi_Port
    case 0x2F: return texts().midi_EndOfTrack
    case 0x51: return texts().midi_Tempo
    case 0x54: return texts().midi_SmpteOffset
    case 0x58: return texts().midi_TimeSignature
    case 0x59: return texts().midi_KeySignature
    case 0x7F: return texts().midi_SequencerEvent
    }

    return texts().midi_MetaEvent
}

// Names the major key of a key signature from its count of sharps (positive) or flats (negative).
private func midiKeyName(value: s32)->string
{
    switch value
    {
    case -7: return texts().midi_CFlat
    case -6: return texts().midi_GFlat
    case -5: return texts().midi_DFlat
    case -4: return texts().midi_AFlat
    case -3: return texts().midi_EFlat
    case -2: return texts().midi_BFlat
    case -1: return texts().midi_FNote
    case 0:  return texts().midi_CNote
    case 1:  return texts().midi_GNote
    case 2:  return texts().midi_DNote
    case 3:  return texts().midi_ANote
    case 4:  return texts().midi_ENote
    case 5:  return texts().midi_BNote
    case 6:  return texts().midi_FSharp
    case 7:  return texts().midi_CSharp
    }

    return "?"
}
