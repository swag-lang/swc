#global internal
#global namespace Viewers.Midi

using Core, Pixel, Gui

internal
{
    const HeaderHeight  = 76.0
    const AxisHeight    = 28.0
    const KeyboardWidth = 72.0
    const ContentInset  = 24.0
    const QuarterWidth  = 64.0
    const MinZoom       = 0.01_f32
    const MaxZoom       = 16.0_f32
    const MinPitchZoom  = 0.5_f32
    const MaxPitchZoom  = 8.0_f32

    // A key or lens step scales the timeline or the pitch by a quarter and a wheel notch by an
    // eighth, as the picture and PDF views scale their canvas, so the same gesture moves every canvas
    // viewer alike.
    const ZoomStep      = 1.25_f32
    const WheelZoomStep = 1.12_f32

    // The measures of the tracks presentation, after `scope.midi`.
    const LaneColumn    = 208.0     // Width of the column the names of the tracks stand in.
    const AxisTop       = 40.0      // Distance from the strip to the line of bar numbers.
    const PlotTop       = 60.0      // Distance from the strip to the top of the lanes.
    const PlotBottom    = 168.0     // Room kept under the lanes for the transport and the readings.
    const TransportRoom = 72.0      // Room kept under the key rows for the transport.
    const LanePadding   = 12.0      // Air at the top and the bottom of a lane.
    const NoteHeight    = 7.0       // Height of the rule of a note.
    const BarStride     = 4_u64     // Bars between two numbered bar lines.
    const DotSize       = 8.0       // Diameter of the dot of a track.
}

// How the roll lays the piece out.
enum RollMode
{
    Pitches     // One row per key across the piece, under a piano keyboard.
    Tracks      // One lane per track, its notes spread by pitch in its own range.
}

// One lane of the tracks presentation: the track, the channel it plays on, its range of keys, and
// how many of its notes there are and how many of them are percussion hits.
struct RollLane
{
    track:     u32
    channel:   u8
    lowKey:    u8 = 127
    highKey:   u8
    noteCount: u64
    hitCount:  u64
}

// Paints a MIDI document as a scrolling piano roll under a summary header.
struct RollView
{
    using wnd: Wnd

    late
    {
        scroll:    *ScrollWnd
        titleFont: *Font
        labelFont: *Font
        codeFont:  *Font
    }

    document:       Document
    mode:           RollMode = .Pitches
    lanes:          Array!{RollLane}
    laneOfTrack:    Array!{u32}     // Index in `lanes` of each track, or `Swag.U32.Max` for a track with no notes.
    selectedTrack:  u32      = Swag.U32.Max
    selectedNote:   u64      = Swag.U64.Max
    zoom:           f32      = 1
    pitchZoom:      f32      = 1
    keyboardWidth:  f32      = KeyboardWidth
    scaleHighlight: bool     = false
    fit:            bool     = true
    pitchLabelMode: PitchLabelMode
    lowKey:         u8
    highKey:        u8
    plotTop:        f32
    rowHeight:      f32
    beatTicks:      u64
    pixelsPerTick:  f32
    timelineWidth:  f32
    tempoRuler:     TempoRuler
    playhead:       Playhead
    mix:            TrackMix
    canScrub:       bool     // Whether a press on the time moves the play head: the score can be played.
    sigZoomChanged: SigArray!{func||(*Wnd)}
    sigScrubbed:    SigArray!{func||(*Wnd)}     // Emitted when the pointer lets go of the play head.
}

// Names a key in scientific pitch notation, where middle C, key 60, is C4.
private func pitchName(key: u8)->String
{
    const Names: [12] string = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"]
    var result = String.from(Names[key % 12])
    result += Format.toString("%", cast(s32, key) / 12 - 1)
    return result
}

// Names the General MIDI instrument of `program`, from 0, as the standard spells it.
func instrumentName(program: u8)->string
{
    const Names: [128] string = [
        "Acoustic Grand Piano", "Bright Acoustic Piano", "Electric Grand Piano", "Honky-tonk Piano",
        "Electric Piano 1", "Electric Piano 2", "Harpsichord", "Clavinet", "Celesta", "Glockenspiel",
        "Music Box", "Vibraphone", "Marimba", "Xylophone", "Tubular Bells", "Dulcimer", "Drawbar Organ",
        "Percussive Organ", "Rock Organ", "Church Organ", "Reed Organ", "Accordion", "Harmonica",
        "Tango Accordion", "Acoustic Guitar (nylon)", "Acoustic Guitar (steel)", "Electric Guitar (jazz)",
        "Electric Guitar (clean)", "Electric Guitar (muted)", "Overdriven Guitar", "Distortion Guitar",
        "Guitar Harmonics", "Acoustic Bass", "Electric Bass (finger)", "Electric Bass (pick)",
        "Fretless Bass", "Slap Bass 1", "Slap Bass 2", "Synth Bass 1", "Synth Bass 2", "Violin", "Viola",
        "Cello", "Contrabass", "Tremolo Strings", "Pizzicato Strings", "Orchestral Harp", "Timpani",
        "String Ensemble 1", "String Ensemble 2", "Synth Strings 1", "Synth Strings 2", "Choir Aahs",
        "Voice Oohs", "Synth Voice", "Orchestra Hit", "Trumpet", "Trombone", "Tuba", "Muted Trumpet",
        "French Horn", "Brass Section", "Synth Brass 1", "Synth Brass 2", "Soprano Sax", "Alto Sax",
        "Tenor Sax", "Baritone Sax", "Oboe", "English Horn", "Bassoon", "Clarinet", "Piccolo", "Flute",
        "Recorder", "Pan Flute", "Blown Bottle", "Shakuhachi", "Whistle", "Ocarina", "Lead 1 (square)",
        "Lead 2 (sawtooth)", "Lead 3 (calliope)", "Lead 4 (chiff)", "Lead 5 (charang)", "Lead 6 (voice)",
        "Lead 7 (fifths)", "Lead 8 (bass + lead)", "Pad 1 (new age)", "Pad 2 (warm)", "Pad 3 (polysynth)",
        "Pad 4 (choir)", "Pad 5 (bowed)", "Pad 6 (metallic)", "Pad 7 (halo)", "Pad 8 (sweep)",
        "FX 1 (rain)", "FX 2 (soundtrack)", "FX 3 (crystal)", "FX 4 (atmosphere)", "FX 5 (brightness)",
        "FX 6 (goblins)", "FX 7 (echoes)", "FX 8 (sci-fi)", "Sitar", "Banjo", "Shamisen", "Koto", "Kalimba",
        "Bagpipe", "Fiddle", "Shanai", "Tinkle Bell", "Agogo", "Steel Drums", "Woodblock", "Taiko Drum",
        "Melodic Tom", "Synth Drum", "Reverse Cymbal", "Guitar Fret Noise", "Breath Noise", "Seashore",
        "Bird Tweet", "Telephone Ring", "Helicopter", "Applause", "Gunshot"]
    return Names[program & 0x7F]
}

// Names the General MIDI percussion sound a key plays on the tenth channel, or returns an empty
// string for a key the standard leaves unassigned. The names are the standard's own, as a drum
// map in any sequencer spells them.
func percussionName(key: u8)->string
{
    const FirstKey = 35_u8
    const Names: [47] string = [
        "Acoustic Bass Drum", "Bass Drum 1", "Side Stick", "Acoustic Snare", "Hand Clap",
        "Electric Snare", "Low Floor Tom", "Closed Hi-Hat", "High Floor Tom", "Pedal Hi-Hat",
        "Low Tom", "Open Hi-Hat", "Low-Mid Tom", "Hi-Mid Tom", "Crash Cymbal 1", "High Tom",
        "Ride Cymbal 1", "Chinese Cymbal", "Ride Bell", "Tambourine", "Splash Cymbal", "Cowbell",
        "Crash Cymbal 2", "Vibraslap", "Ride Cymbal 2", "Hi Bongo", "Low Bongo", "Mute Hi Conga",
        "Open Hi Conga", "Low Conga", "High Timbale", "Low Timbale", "High Agogo", "Low Agogo",
        "Cabasa", "Maracas", "Short Whistle", "Long Whistle", "Short Guiro", "Long Guiro", "Claves",
        "Hi Wood Block", "Low Wood Block", "Mute Cuica", "Open Cuica", "Mute Triangle", "Open Triangle"]
    if key < FirstKey or key >= FirstKey + Names.count
    {
        return ""
    }

    return Names[key - FirstKey]
}

func documentBeatTicks(document: *const Document)->u64
{
    if document.division & 0x8000
    {
        let encoded = cast(u8, document.division >> 8)
        return Math.max(cast(u64, 256_u32 - encoded) * cast(u64, document.division & 0xFF), 1)
    }

    return Math.max(cast(u64, document.division), 1)
}

func isBlackKey(key: u8)->bool
{
    let note = key % 12
    return note == 1 or note == 3 or note == 6 or note == 8 or note == 10
}

// Returns the seven pitch classes of a major key. Its relative minor has the same key signature
// and pitch classes; the event's mode remains available to the information sheet.
private func keyPitchMask(key: *const KeySignature)->u16
{
    if key.sharps < -7 or key.sharps > 7
    {
        return 0
    }

    const Tonics: [15] u8 = [11, 6, 1, 8, 3, 10, 5, 0, 7, 2, 9, 4, 11, 6, 1]
    const Steps:  [7] u8  = [0, 2, 4, 5, 7, 9, 11]
    let tonic  = Tonics[cast(u32, key.sharps + 7)]
    var result = 0_u16
    for step in Steps
    {
        result |= 1_u16 << ((tonic + step) % 12)
    }

    return result
}

enum PitchLabelMode
{
    Scientific
    MidiNumber
}

impl RollView
{
    mtd selectedNoteCount()->u64
    {
        if .selectedTrack == Swag.U32.Max
        {
            return .document.notes.count
        }

        if .selectedTrack >= .document.tracks.count
        {
            return 0
        }

        return .document.tracks[.selectedTrack].noteCount
    }

    // The number of keys the roll shows, one row each, from `highKey` at the top down to `lowKey`.
    mtd const keyCount()->u32        => cast(u32, .highKey - .lowKey + 1)
    mtd const keyAtRow(row: u32)->u8 => cast(u8, cast(u32, .highKey) - row)

    // Returns the signature active at `tick`, or zero when none declares a supported key.
    mtd keyPitchMaskAt(tick: u64)->u16
    {
        var first = 0_u64
        var last  = .document.keySignatures.count
        while first < last
        {
            let middle = first + (last - first) / 2
            if .document.keySignatures[middle].tick <= tick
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

        return keyPitchMask(ref .document.keySignatures[first - 1])
    }

    // Percussion hits are not pitches. The keyboard uses the signature at the first visible tick;
    // the note rows change tint at each signature event.
    mtd scaleHighlightMaskAt(tick: u64)->u16
    {
        if not .scaleHighlight or .mode != .Pitches or .showsPercussion()
        {
            return 0
        }

        return .keyPitchMaskAt(tick)
    }

    mtd pitchIsHighlighted(tick: u64, key: u8)->bool => cast(bool, .scaleHighlightMaskAt(tick) & (1_u16 << (key % 12)))

    mtd setScaleHighlight(enabled: bool)
    {
        .scaleHighlight = enabled
        .invalidate()
    }

    mtd visibleFirstTick(plotLeft: f32)->u64
    {
        if not .pixelsPerTick
        {
            return 0
        }

        return cast(u64, Math.max(Math.floor(Math.max(.scrollPos.x - plotLeft, 0) / .pixelsPerTick), 0))
    }

    mtd summaryText()->String => Format.toString(texts().ui_Summary, trackCountText(.document.tracks.count), noteCountText(.selectedNoteCount()), Viewer.durationText(.document.durationSeconds), .document.bpm(), .document.meterText(), .document.keyText())

    // Shows the piece as lanes of tracks or as rows of keys.
    mtd setMode(mode: RollMode)
    {
        .mode         = mode
        .selectedNote = Swag.U64.Max
        .refreshLayout()
        .scroll.setScrollPos(0, 0)
    }

    // Returns the left edge of the notes: after the keyboard, or after the names of the tracks.
    mtd plotLeft()->f32 => .showsTrackLanes() ? LaneColumn + ContentInset : .keyboardWidth + ContentInset

    // Returns the room kept under the key rows, which clears the transport of a playable score.
    mtd rowsBottom()->f32 => .canScrub ? TransportRoom : ContentInset

    mtd showsTrackLanes()->bool => .mode == .Tracks and not .document.notes.isEmpty()

    mtd trackLaneTop()->f32 => .scroll.stripInset() + PlotTop + .tempoRuler.height(me)

    mtd tempoRulerRect()->Math.Rectangle
    {
        let top = .showsTrackLanes() ? .scroll.stripInset() + PlotTop : .scrollPos.y + HeaderHeight + AxisHeight
        return {.scrollPos.x, top, .clientRect().width, .tempoRuler.height(me)}
    }

    // Gathers the tracks that hold notes, in the order of the file, each with the first channel it
    // plays on, its range of keys and its counts of notes.
    //
    // The lanes depend on the document alone, so they are gathered once when the roll is created:
    // walking every note again on each resize or zoom would cost a score of a million notes as
    // much as its loading did.
    mtd collectLanes()
        where ends .laneOfTrack
        where ends .lanes
    {
        var ranges: Array!{RollLane}
        ranges.resize(.document.tracks.count)
        for ref range, index in ranges
        {
            range.track = cast(u32, index)
        }

        // A range still empty has its low key above its high one.
        for note in .document.notes where note.track < ranges.count
        {
            let range = ref ranges[note.track]
            if range.lowKey > range.highKey
            {
                range.channel = note.channel
            }

            range.lowKey    = Math.min(range.lowKey, note.key)
            range.highKey   = Math.max(range.highKey, note.key)
            range.noteCount += 1
            if note.isHit()
            {
                range.hitCount += 1
            }
        }

        .lanes.clear()
        .laneOfTrack.clear()
        .laneOfTrack.reserve(ranges.count)
        for range in ranges
        {
            if range.lowKey > range.highKey
            {
                .laneOfTrack.add(Swag.U32.Max)
                continue
            }

            .laneOfTrack.add(cast(u32, .lanes.count))
            .lanes.add(range)
        }
    }

    // Returns the ticks of one bar, from the first time signature.
    mtd barTicks()->u64
    {
        var numerator   = 4_u64
        var denominator = 4_u64
        if not .document.timeSignatures.isEmpty()
        {
            numerator   = Math.max(cast(u64, .document.timeSignatures[0].numerator), 1)
            denominator = Math.max(cast(u64, .document.timeSignatures[0].denominator), 1)
        }

        return Math.max(.beatTicks * numerator * 4 / denominator, 1)
    }

    // Returns the band lane `index` stands in, in the coordinates of the view.
    mtd laneRect(index: u64)->Math.Rectangle
    {
        let top    = .trackLaneTop()
        let bottom = Math.max(.clientRect().height - PlotBottom, top + 1)
        let height = (bottom - top) / cast(f32, Math.max(.lanes.count, 1))
        return Math.Rectangle{.plotLeft(), top + cast(f32, index) * height, .timelineWidth, height}
    }

    // Recomputes the piano-roll geometry: the key range with two keys of margin, the row height,
    // the ticks per beat and the timeline width, fitting the whole piece when `fit` is set.
    mtd refreshLayout()
    {
        let client = .clientRect()

        // The rows span the keys of the notes shown: a chosen track has its own range, so a drum
        // track fills the view rather than a sliver of the range of the whole piece.
        var low  = .document.notes.isEmpty() ? 60_u8 : .document.minKey
        var high = .document.notes.isEmpty() ? 60_u8 : .document.maxKey
        for lane in .lanes where lane.track == .selectedTrack and lane.lowKey <= lane.highKey
        {
            low  = lane.lowKey
            high = lane.highKey
        }

        .lowKey  = cast(u8, Math.max(cast(s32, low) - 2, 0))
        .highKey = cast(u8, Math.min(cast(s32, high) + 2, 127))
        .plotTop = HeaderHeight + AxisHeight + .tempoRuler.height(me)
        let fittedRowHeight = Math.max((client.height - .plotTop - .rowsBottom()) / cast(f32, .keyCount()), 3)
        .rowHeight = Math.max(fittedRowHeight * .pitchZoom, 3)

        .beatTicks = documentBeatTicks(ref .document)

        let viewport = Math.max(client.width - .plotLeft() - ContentInset, 1)
        let natural  = Math.max(cast(f32, .document.durationTicks) / cast(f32, .beatTicks) * QuarterWidth, 1)
        if .fit
        {
            .zoom = Math.clamp(viewport / natural, MinZoom, 1)
        }

        .timelineWidth = Math.max(viewport, natural * .zoom)
        .pixelsPerTick = .timelineWidth / cast(f32, Math.max(.document.durationTicks, 1))

        // The lanes share the height of the view, so only the time scrolls.
        if .showsTrackLanes()
        {
            .scroll.setScrollSize(.plotLeft() + ContentInset + .timelineWidth, 0)
        }
        else
        {
            .scroll.setScrollSize(.plotLeft() + ContentInset + .timelineWidth, .plotTop + cast(f32, .keyCount()) * .rowHeight + .rowsBottom())
        }

        .invalidate()
        .sigZoomChanged.call(me)
    }

    mtd setTrack(index: u32)
    {
        .selectedTrack = index
        if .selectedNote < .document.notes.count and not .noteOnTrack(ref .document.notes[.selectedNote])
        {
            .selectedNote = Swag.U64.Max
        }

        .refreshLayout()
    }

    mtd setPitchLabelMode(mode: PitchLabelMode)
    {
        .pitchLabelMode = mode
        .invalidate()
    }

    mtd setKeyboardWidth(width: f32)
    {
        .keyboardWidth = width
        .refreshLayout()
    }

    mtd pitchLabel(key: u8)->String
    {
        if .pitchLabelMode == .MidiNumber
        {
            return Format.toString("%", key)
        }

        return pitchName(key)
    }

    // Reports whether every note the roll shows is a percussion hit, so its keys name drums rather
    // than pitches. A selected drum track does; all tracks do only when the piece holds nothing else.
    mtd showsPercussion()->bool
    {
        var notes, hits: u64
        for lane in .lanes where .selectedTrack == Swag.U32.Max or lane.track == .selectedTrack
        {
            notes += lane.noteCount
            hits  += lane.hitCount
        }

        return notes and hits == notes
    }

    mtd applyZoom(value: f32)
    {
        .fit  = false
        .zoom = Math.clamp(value, MinZoom, MaxZoom)
        .refreshLayout()
    }

    // Zooms to `target`, one step from the scale shown, unless the step heads past a limit the
    // timeline already stands at. A step that changes nothing must leave the fit alone, or a score
    // fitted at the smallest zoom would stop following the window.
    mtd stepZoom(target: f32)
    {
        if target > .zoom ? .canZoomIn() : .canZoomOut()
        {
            .applyZoom(target)
        }
    }

    mtd zoomIn()  => .stepZoom(.zoom * ZoomStep)
    mtd zoomOut() => .stepZoom(.zoom / ZoomStep)

    // Report whether a zoom step still widens or narrows the timeline, so the commands that take
    // one can read as unavailable at the limits instead of doing nothing.
    mtd canZoomIn()  => .zoom < MaxZoom
    mtd canZoomOut() => .zoom > MinZoom

    mtd applyPitchZoom(value: f32)
    {
        let oldRowHeight = .rowHeight
        let centerY      = .scrollPos.y + .clientRect().height * 0.5
        let centerKey    = cast(f32, .highKey) - (centerY - .plotTop) / Math.max(oldRowHeight, 1)
        .pitchZoom = Math.clamp(value, MinPitchZoom, MaxPitchZoom)
        .refreshLayout()

        let newCenterY = .plotTop + (cast(f32, .highKey) - centerKey) * .rowHeight
        .scroll.setScrollPos(.scrollPos.x, newCenterY - .clientRect().height * 0.5)
    }

    // The track lanes share the view's height. Only piano-roll rows can change their scale.
    mtd canZoomPitchIn()  => not .showsTrackLanes() and .pitchZoom < MaxPitchZoom
    mtd canZoomPitchOut() => not .showsTrackLanes() and .pitchZoom > MinPitchZoom

    mtd stepPitchZoom(target: f32)
    {
        if target > .pitchZoom ? .canZoomPitchIn() : .canZoomPitchOut()
        {
            .applyPitchZoom(target)
        }
    }

    mtd zoomPitchIn()  => .stepPitchZoom(.pitchZoom * ZoomStep)
    mtd zoomPitchOut() => .stepPitchZoom(.pitchZoom / ZoomStep)

    mtd zoomToFit()
    {
        .fit       = true
        .pitchZoom = 1
        .refreshLayout()
        .scroll.setScrollPos(0, 0)
    }

    // Creates the title, label, and code fonts from the current theme.
    mtd refreshFonts()
        where ends any FontCache.fonts
        where ends any FontCache.glyphCaches
    {
        .titleFont = .theme().createDefaultFont(24, .Bold)
        .labelFont = .theme().createDefaultFont(11, .Bold)
        .codeFont  = .theme().createDefaultFontFs(11)
    }

    mtd paintHeader(painter: *Painter)
        where ends painter
    {
        let colors = .themeColors()
        let left   = .scrollPos.x + ContentInset
        let top    = .scrollPos.y
        painter.fillRect(.scrollPos.x, top, .clientRect().width, HeaderHeight, colors.view_Bk)
        painter.drawString(left, top + 18, .document.title, .titleFont, colors.label_Text)
        let summary = .summaryText()
        painter.drawString(left, top + 48, summary, .codeFont, colors.label_TextFaint)
        painter.drawLine(left, top + HeaderHeight - 1, .scrollPos.x + .clientRect().width - ContentInset, top + HeaderHeight - 1, colors.line, 1)
    }

    mtd trackName(track: u32)->String
    {
        let name = ref .document.tracks[track].name
        return name.isEmpty() ? Format.toString(texts().ui_TrackName, track + 1) : String.from(name.toString())
    }

    // Reports whether a track recedes: another one is chosen, or this one is not heard.
    mtd isTrackFaint(track: u32)->bool => (.selectedTrack != Swag.U32.Max and .selectedTrack != track) or not .mix.isAudible(track)

    // Writes under the name of a lane that it is muted or soloed, or else the channel it plays on.
    mtd laneCaption(lane: *const RollLane)->String
    {
        if .mix.isMuted(lane.track)
        {
            return texts().ui_Muted
        }

        if .mix.isSoloed(lane.track)
        {
            return texts().ui_Solo
        }

        return Format.toString(texts().ui_Channel, cast(u32, lane.channel) + 1)
    }

    // Paints the tracks presentation: the numbered bar lines across the lanes, the notes of each
    // track in its hue, spread by pitch in the lane's own range, and the names of the tracks pinned
    // at the left. A chosen track keeps its hue and the others recede.
    mtd paintTracks(painter: *Painter)
        where ends any FontCache.fonts
        where ends any FontCache.glyphCaches
        where ends painter
    {
        let colors = .themeColors()
        let mono   = .theme().createDefaultFontFs(.themeMetrics().defaultFixedFontSize - 1)
        let left   = .plotLeft()
        let top    = .trackLaneTop()
        let bottom = Math.max(.clientRect().height - PlotBottom, top + 1)

        let client  = .clientRect()
        let visible = Math.Rectangle{.scrollPos.x, top, client.width, bottom - top}
        let names   = .theme().createDefaultFont(.themeMetrics().defaultFontSize)
        .paintTrackLanes(painter, colors, names, mono, visible, left, .scroll.stripInset() + AxisTop)
    }

    // The opening presentation of the reader, without a dependency on a window or scroll bar.
    mtd paintTrackLanes(painter: *Painter, colors: *const ThemeColors, names, mono: *Font, visible: Math.Rectangle, left, axisY: f32, compact = false)
        where ends any FontCache.fonts
        where ends any FontCache.glyphCaches
        where ends painter
    {
        let top        = visible.y
        let bottom     = visible.bottom()
        let spacing    = visible.height / cast(f32, Math.max(.lanes.count, 1))
        let padding    = compact ? Math.min(LanePadding, spacing * 0.18) : LanePadding
        let noteHeight = compact ? Math.min(NoteHeight, Math.max(spacing * 0.24, 2)) : NoteHeight

        // Every fourth bar is numbered and drawn across the lanes; the first stands at the edge.
        let barTicks = .barTicks()
        let lastBar  = .document.durationTicks / barTicks
        let stride   = compact ? Math.max(BarStride, (lastBar / 32 + 1) * BarStride) : BarStride
        var bar      = 0_u64
        while bar <= lastBar
        {
            let x     = left + cast(f32, bar * barTicks) * .pixelsPerTick
            let label = Format.toString("%", bar + 1)
            let width = Painter.measureString(label, mono).width
            painter.drawString(bar ? x - width * 0.5 : x, mono.opticalLineTop(axisY), label, mono, colors.faintText)
            if bar
            {
                painter.fillRect(Math.Rectangle{painter.snapToDeviceX(x), top, painter.hairline(1), bottom - top}, colors.line)
            }

            bar += stride
        }

        // The notes are sorted by start, so one pass over them all, whatever their lane, begins at
        // the first one that can reach the left edge and stops at the first one past the right
        // edge. The lanes stand apart, so the order they are painted in does not show.
        let leftEdge = visible.x + left
        let right    = visible.right()
        for noteIndex in .firstNoteReaching(left, leftEdge, noteHeight) until .document.notes.count
        {
            if compact and noteIndex % 256 == 0 and Swag.isCancelled()
            {
                return
            }

            let note = ref .document.notes[noteIndex]
            if note.track >= .laneOfTrack.count
            {
                continue
            }

            let x = left + cast(f32, note.startTick) * .pixelsPerTick
            if x > right
            {
                break
            }

            let width = note.isHit() ? noteHeight : Math.max(cast(f32, note.endTick - note.startTick) * .pixelsPerTick, 2)
            if x + width < leftEdge
            {
                continue
            }

            let index   = cast(u64, .laneOfTrack[note.track])
            let lane    = ref .lanes[index]
            let laneTop = top + cast(f32, index) * spacing
            let range   = Math.max(cast(f32, lane.highKey - lane.lowKey), 1)
            let spread  = Math.max(spacing - 2 * padding - noteHeight, 0)
            var color   = colors.series[index % colors.series.count]
            if .isTrackFaint(lane.track)
            {
                color = Color.lerp(colors.ground, color, 0.35)
            }

            let y = laneTop + padding + (cast(f32, lane.highKey - note.key) / range) * spread
            painter.fillRoundRect(Math.Rectangle{x, y, width, noteHeight}, noteHeight * 0.5, noteHeight * 0.5, color)
        }

        // The names stand in their own column, which the notes pass under when the time scrolls.
        let column = Math.Rectangle{visible.x, top, left, bottom - top}
        painter.fillRect(column, colors.ground)
        for ref lane, index in .lanes
        {
            let laneTop = top + cast(f32, index) * spacing
            let x       = visible.x + (compact ? 12 : ContentInset + 20)
            let isFaint = .isTrackFaint(lane.track)
            var color   = colors.series[index % colors.series.count]
            if isFaint
            {
                color = Color.lerp(colors.ground, color, 0.35)
            }

            let nameY = laneTop + (compact ? Math.min(padding + names.height * 0.5, spacing * 0.5) : padding + names.height * 0.5)
            painter.fillCircle(x, nameY, compact ? Math.min(DotSize * 0.5, spacing * 0.32) : DotSize * 0.5, color)
            let name = .trackName(lane.track)
            if not compact or spacing >= names.height + padding
            {
                let label = compact ? Painter.elideString(name, names, left - x - 18, 1) : name
                painter.drawString(x + 14, names.opticalLineTop(nameY), label, names, isFaint ? colors.faintText : colors.text)
            }

            if not compact or spacing >= names.height + mono.height + padding + 6
            {
                painter.drawString(x + 14, nameY + names.height * 0.5 + 6, .laneCaption(lane), mono, colors.faintText)
            }
        }
    }

    // Paints the piano-roll grid: shaded black-key rows, row lines, and numbered beat lines,
    // skipping beats by powers of two so labels stay at least 72 pixels apart.
    mtd paintGrid(painter: *Painter)
        where ends painter
    {
        let colors     = .themeColors()
        let plotLeft   = .keyboardWidth + ContentInset
        let plotRight  = plotLeft + .timelineWidth
        let plotBottom = .plotTop + cast(f32, .keyCount()) * .rowHeight

        for row in .keyCount()
        {
            let key = .keyAtRow(row)
            let y   = .plotTop + cast(f32, row) * .rowHeight
            if isBlackKey(key)
            {
                painter.fillRect(plotLeft, y, .timelineWidth, .rowHeight, colors.edit_Bk)
            }
        }

        .paintScaleBands(painter, plotLeft, plotRight)

        for row in .keyCount()
        {
            let y = .plotTop + cast(f32, row) * .rowHeight
            painter.drawLine(plotLeft, y, plotRight, y, colors.line, 1)
        }

        painter.drawLine(plotLeft, plotBottom, plotRight, plotBottom, colors.line, 1)

        .paintBeats(painter, .plotTop, plotBottom, false)
    }

    // Tints in-scale key rows in bounded horizontal bands. A key change starts a new band, so a
    // long score does not need a precomputed per-tick scale map.
    mtd paintScaleBands(painter: *Painter, plotLeft, plotRight: f32)
        where ends painter
    {
        if not .scaleHighlight or .mode != .Pitches or .showsPercussion()
        {
            return
        }

        if not .pixelsPerTick or not .document.keySignatures.count
        {
            return
        }

        let visibleLeft  = Math.max(plotLeft, .scrollPos.x)
        let visibleRight = Math.min(plotRight, .scrollPos.x + .clientRect().width)
        if visibleRight <= visibleLeft
        {
            return
        }

        let firstTick = .visibleFirstTick(plotLeft)
        let lastTick  = cast(u64, Math.min(Math.ceil((visibleRight - plotLeft) / .pixelsPerTick), cast(f32, .document.durationTicks)))
        if lastTick <= firstTick
        {
            return
        }

        var signatureAt = 0_u64
        var after       = .document.keySignatures.count
        while signatureAt < after
        {
            let middle = signatureAt + (after - signatureAt) / 2
            if .document.keySignatures[middle].tick <= firstTick
            {
                signatureAt = middle + 1
            }
            else
            {
                after = middle
            }
        }

        var mask = signatureAt ? keyPitchMask(ref .document.keySignatures[signatureAt - 1]) : 0_u16
        var tick = firstTick
        while tick < lastTick
        {
            let nextTick = signatureAt < .document.keySignatures.count ?
                           Math.min(lastTick, .document.keySignatures[signatureAt].tick) : lastTick
            if nextTick <= tick
            {
                mask        = keyPitchMask(ref .document.keySignatures[signatureAt])
                signatureAt += 1
                continue
            }

            let left  = Math.max(visibleLeft, plotLeft + cast(f32, tick) * .pixelsPerTick)
            let right = Math.min(visibleRight, plotLeft + cast(f32, nextTick) * .pixelsPerTick)
            .paintScaleMask(painter, mask, left, right - left)
            tick = nextTick
            if signatureAt < .document.keySignatures.count and .document.keySignatures[signatureAt].tick == tick
            {
                mask        = keyPitchMask(ref .document.keySignatures[signatureAt])
                signatureAt += 1
            }
        }
    }

    mtd paintScaleMask(painter: *Painter, mask: u16, left, width: f32)
        where ends painter
    {
        if mask == 0 or width <= 0
        {
            return
        }

        let colors = .themeColors()
        for row in .keyCount()
        {
            let key = .keyAtRow(row)
            if mask & (1_u16 << (key % 12)) == 0
            {
                continue
            }

            let y    = .plotTop + cast(f32, row) * .rowHeight
            let base = isBlackKey(key) ? colors.edit_Bk : colors.view_Bk
            painter.fillRect(Math.Rectangle{left, y, width, .rowHeight}, Color.lerp(base, colors.highlight, 0.35))
        }
    }

    // Paints the numbered beat lines from `top` to `bottom`, with their numbers when `numbered`.
    // The beats are thinned until two numbers stand far enough apart to read.
    mtd paintBeats(painter: *Painter, top, bottom: f32, numbered: bool)
    {
        let colors    = .themeColors()
        let plotLeft  = .keyboardWidth + ContentInset
        let beatWidth = .pixelsPerTick * cast(f32, .beatTicks)
        var stride    = 1_u64
        while beatWidth * cast(f32, stride) < 72
        {
            stride *= 2
        }

        let firstVisible = cast(u64, Math.max(Math.floor(Math.max(.scrollPos.x - plotLeft, 0) / beatWidth), 0))
        var beat         = firstVisible / stride * stride
        let lastBeat     = cast(u64, Math.ceil((.scrollPos.x + .clientRect().width - plotLeft) / beatWidth)) + stride
        let maxBeat      = .document.durationTicks / .beatTicks + 1
        while beat < Math.min(lastBeat, maxBeat + 1)
        {
            let x = plotLeft + cast(f32, beat * .beatTicks) * .pixelsPerTick
            painter.drawLine(x, top, x, bottom, colors.line, 1)
            if numbered
            {
                painter.drawString(x + 5, top + 6, Format.toString("%", beat + 1), .codeFont, colors.label_TextFaint)
            }

            beat += stride
        }
    }

    // Paints the band under the header that names the roll and numbers the beats. It stays at the
    // top of the view as the keys scroll under it, as the header does.
    mtd paintAxis(painter: *Painter)
        where ends painter
    {
        let colors = .themeColors()
        let top    = .scrollPos.y + HeaderHeight
        painter.fillRect(.scrollPos.x, top, .clientRect().width, AxisHeight, colors.view_Bk)
        .paintBeats(painter, top, top + AxisHeight, true)
        painter.fillRect(.scrollPos.x, top, .keyboardWidth + ContentInset, AxisHeight, colors.view_Bk)
        painter.drawString(.scrollPos.x + ContentInset, top + 6, texts().ui_PianoRoll, .labelFont, colors.label_TextFaint)
    }

    // Returns the index of the first note that can reach `edge` when the notes start at `left` and
    // a hit is drawn `hitWidth` wide. The notes are sorted by start, and none is wider than the
    // longest one or a hit, so a note that starts that far left of the edge ends before it, as
    // does every note before it.
    mtd firstNoteReaching(left, edge, hitWidth: f32)->u64
    {
        let widest = Math.max(cast(f32, .document.longestNote) * .pixelsPerTick, 2, hitWidth)
        var first  = 0_u64
        var last   = .document.notes.count
        while first < last
        {
            let middle = first + (last - first) / 2
            if left + cast(f32, .document.notes[middle].startTick) * .pixelsPerTick + widest < edge
            {
                first = middle + 1
            }
            else
            {
                last = middle
            }
        }

        return first
    }

    // Paints the visible notes of the selected track, or of every track, shading each track
    // differently. Notes are sorted by start, so painting begins at the first one that can reach
    // the left edge and stops at the first one past the right edge.
    mtd paintNotes(painter: *Painter)
        where ends painter
    {
        let colors    = .themeColors()
        let plotLeft  = .keyboardWidth + ContentInset
        let alternate = .theme().palette.alternate.mark
        let silent    = Color.lerp(colors.view_Bk, alternate, 0.35)
        let height    = Math.max(.rowHeight - 2, 1)
        let leftEdge  = .scrollPos.x + .keyboardWidth

        for index in .firstNoteReaching(plotLeft, leftEdge, height) until .document.notes.count
        {
            let note = ref .document.notes[index]
            if not .noteOnTrack(note)
            {
                continue
            }

            let bounds = .noteBounds(note)
            if bounds.x > .scrollPos.x + .clientRect().width
            {
                break
            }

            if bounds.right() < leftEdge
            {
                continue
            }

            paintRollNote(painter, bounds, note.track, colors.view_Bk, .mix.isAudible(note.track) ? alternate : silent)
        }

        // Paint a selected unison above its coincident neighbours.
        if .selectedNote < .document.notes.count
        {
            let note = ref .document.notes[.selectedNote]
            if .noteOnTrack(note)
            {
                painter.fillRoundRect(.noteBounds(note), 2, 2, colors.arc)
            }
        }
    }

    // Paints the keyboard column pinned to the left of the scrolled view, shading black keys and
    // labelling each C when rows are tall enough. Over drums, every row tall enough for a line of
    // text names the sound its key plays, cut to the keyboard's width.
    mtd paintKeyboard(painter: *Painter)
        where ends any FontCache.fonts
        where ends any FontCache.glyphCaches
        where ends painter
    {
        let colors     = .themeColors()
        let left       = .scrollPos.x
        let percussion = .showsPercussion()
        let drumFont   = .theme().createDefaultFont(11)
        painter.fillRect(left, .scrollPos.y + HeaderHeight, .keyboardWidth + ContentInset, .clientRect().height - HeaderHeight, colors.view_Bk)

        for row in .keyCount()
        {
            let key = .keyAtRow(row)
            let y   = .plotTop + cast(f32, row) * .rowHeight
            if isBlackKey(key)
            {
                painter.fillRect(left + ContentInset, y, .keyboardWidth, .rowHeight, colors.edit_Bk)
            }

            if .scaleHighlightMaskAt(.visibleFirstTick(.keyboardWidth + ContentInset)) & (1_u16 << (key % 12)) != 0
            {
                let base = isBlackKey(key) ? colors.edit_Bk : colors.view_Bk
                painter.fillRect(left + ContentInset, y, .keyboardWidth, .rowHeight, Color.lerp(base, colors.highlight, 0.35))
            }

            painter.drawLine(left + ContentInset, y, left + ContentInset + .keyboardWidth, y, colors.line, 1)
            let labelTop = y + Math.max((.rowHeight - .codeFont.height) * 0.5, 0)
            if percussion
            {
                let name = percussionName(key)
                if name.count and .rowHeight >= drumFont.height
                {
                    let label = Painter.elideString(name, drumFont, .keyboardWidth - 12, .deviceScale())
                    painter.drawString(left + ContentInset + 6, y + Math.max((.rowHeight - drumFont.height) * 0.5, 0), label, drumFont, colors.label_TextLight)
                }

                continue
            }

            let showLabel = .pitchLabelMode == .MidiNumber ? .rowHeight >= 14 : key % 12 == 0 and .rowHeight >= 7
            if showLabel
            {
                let label = .pitchLabel(key)
                painter.drawString(left + ContentInset + 8, labelTop, label, .codeFont, colors.label_TextLight)
            }
        }

        let plotBottom = .plotTop + cast(f32, .keyCount()) * .rowHeight
        painter.drawLine(left + ContentInset + .keyboardWidth, .plotTop, left + ContentInset + .keyboardWidth, plotBottom, colors.line, 1)
    }
}

func describeScoreZoomCommands(entries: *Viewer.LensEntries, roll: maybe *RollView)
{
    let labels  = texts()
    let missing = roll == null
    entries.add(appStrings().cmd_ZoomIn, .ZoomIn, func|roll|() { roll?.zoomIn() }, disabled: not roll or not roll.canZoomIn(), defaultKey: {.Control, .OemPlus}, bindId: "scope.midi.zoomIn")
    entries.add(appStrings().cmd_ZoomOut, .ZoomOut, func|roll|() { roll?.zoomOut() }, disabled: not roll or not roll.canZoomOut(), defaultKey: {.Control, .OemMinus}, bindId: "scope.midi.zoomOut")
    entries.add(appStrings().cmd_ZoomReset, .ActualSize, func|roll|() { roll?.applyZoom(1) }, checked: roll and roll.zoom == 1, disabled: missing, defaultKey: {.Control, .D0}, bindId: "scope.midi.zoomReset")
    entries.add(labels.cmd_ZoomPitchIn, .ZoomIn, func|roll|() { roll?.zoomPitchIn() }, disabled: not roll or not roll.canZoomPitchIn(), defaultKey: {.CtrlShift, .OemPlus}, bindId: "scope.midi.zoomPitchIn")
    entries.add(labels.cmd_ZoomPitchOut, .ZoomOut, func|roll|() { roll?.zoomPitchOut() }, disabled: not roll or not roll.canZoomPitchOut(), defaultKey: {.CtrlShift, .OemMinus}, bindId: "scope.midi.zoomPitchOut")
    entries.add(labels.ui_Fit, .FitView, func|roll|() { roll?.zoomToFit() }, checked: roll and roll.fit, disabled: missing, defaultKey: {.None, .F}, bindId: "scope.midi.fit")
}

impl IWnd for RollView
{
    mtd impl onCommandEvent(evt: *CommandEvent)
    {
        evt.accepted = Utf8.startsWith(evt.id, "scope.midi.") and
                       Viewer.executeCommand(func|roll = me|(entries) { describeScoreZoomCommands(entries, roll) }, .theme(), evt)
    }

    mtd impl onResizeEvent(_: *ResizeEvent)
    {
        if .scroll != null
        {
            .refreshLayout()
        }
    }

    mtd impl onNotifyEvent(evt: *NotifyEvent)
    {
        if evt.kind == .ThemeChanged
        {
            .refreshFonts()
            .refreshLayout()
        }
        else
        {
            evt.accepted = false
        }
    }

    mtd impl onKeyEvent(evt: *KeyEvent)
    {
        if evt.kind != .Pressed
        {
            evt.accepted = false
            return
        }

        let transport = transportCommand(evt)
        if transport.count
        {
            .sendCommandEvent(transport)
            return
        }

        if evt.modifiers == (.Control | .Shift)
        {
            switch evt.key
            {
            case .Add, .OemPlus:       .sendCommandEvent("scope.midi.zoomPitchIn")
            case .Subtract, .OemMinus: .sendCommandEvent("scope.midi.zoomPitchOut")
            default: evt.accepted = false
            }

            return
        }

        switch evt.key
        {
        case .Add, .OemPlus where evt.modifiers == .Control:
            .sendCommandEvent("scope.midi.zoomIn")

        case .Subtract, .OemMinus where evt.modifiers == .Control:
            .sendCommandEvent("scope.midi.zoomOut")

        case .D0 where evt.modifiers == .Control:
            .sendCommandEvent("scope.midi.zoomReset")

        case .PageUp:
            .scroll.setScrollPos(.scrollPos.x, .scrollPos.y - .clientRect().height)

        case .PageDown:
            .scroll.setScrollPos(.scrollPos.x, .scrollPos.y + .clientRect().height)

        case .F:
            .sendCommandEvent("scope.midi.fit")

        case .Enter, .Return where evt.modifiers == .None and not .showsTrackLanes():
            evt.accepted = .selectNote(.noteInViewport())

        case .Escape where evt.modifiers == .None and .selectedNote != Swag.U64.Max:
            .selectedNote = Swag.U64.Max
            .invalidate()

        case .Left where evt.modifiers == .None and .selectedNote != Swag.U64.Max:
            .selectTimeNeighbour(-1)

        case .Right where evt.modifiers == .None and .selectedNote != Swag.U64.Max:
            .selectTimeNeighbour(1)

        case .Up where evt.modifiers == .None and .selectedNote != Swag.U64.Max:
            .selectPitchNeighbour(1)

        case .Down where evt.modifiers == .None and .selectedNote != Swag.U64.Max:
            .selectPitchNeighbour(-1)

        case .Left:
            .scroll.setScrollPos(.scrollPos.x - 96, .scrollPos.y)

        case .Right:
            .scroll.setScrollPos(.scrollPos.x + 96, .scrollPos.y)

        case .Home:
            .scroll.setScrollPos(0, .scrollPos.y)

        case .End:
            .scroll.setScrollPos(.timelineWidth, .scrollPos.y)

        default:
            evt.accepted = false
        }
    }

    mtd impl onMouseEvent(evt: *MouseEvent)
    {
        if evt.kind == .Pressed and evt.button == .Left and .tempoRuler.visible
        {
            let position = .surfaceToLocal(evt.surfacePos) + .scrollPos
            if .tempoRulerRect().contains(position) and position.x >= .scrollPos.x + .plotLeft()
            {
                .setFocus()
                .tempoRuler.selectAt(me, position.x)
                return
            }
        }

        if evt.kind == .Pressed and evt.button == .Left and not .showsTrackLanes()
        {
            let position = .surfaceToLocal(evt.surfacePos) + .scrollPos
            if .selectNote(.noteAtPosition(position), reveal: false)
            {
                .setFocus()
                return
            }
        }

        if .playhead.isScrubbing and .mouseCapture() != me
        {
            .playhead.isScrubbing = false
        }

        if .playhead.isScrubbing
        {
            let position = .surfaceToLocal(evt.surfacePos)
            if evt.kind == .Released and evt.button == .Left
            {
                .endScrub(position)
                return
            }

            if evt.kind == .Move
            {
                .scrubTo(position)
                return
            }
        }

        if evt.kind == .Pressed and evt.button == .Left and .beginScrub(.surfaceToLocal(evt.surfacePos))
        {
            return
        }

        if evt.kind == .Wheel and evt.modifiers == .Control
        {
            if evt.delta.y > 0
            {
                .stepZoom(.zoom * WheelZoomStep)
            }
            else if evt.delta.y < 0
            {
                .stepZoom(.zoom / WheelZoomStep)
            }

            return
        }

        if evt.kind == .Wheel and evt.modifiers == (.Control | .Shift)
        {
            if evt.delta.y > 0
            {
                .stepPitchZoom(.pitchZoom * WheelZoomStep)
            }
            else if evt.delta.y < 0
            {
                .stepPitchZoom(.pitchZoom / WheelZoomStep)
            }

            return
        }

        evt.accepted = false
    }

    mtd impl onPaint(evt: *PaintEvent)
    {
        let painter = evt.paintContext.painter
        painter.setParams(.Antialiased)
        if .showsTrackLanes()
        {
            .paintTracks(painter)
            .tempoRuler.paint(me, painter)
            .paintPlayhead(painter)
            return
        }

        .paintGrid(painter)
        if not .document.notes.isEmpty()
        {
            .paintNotes(painter)
        }
        else
        {
            let colors = .themeColors()
            painter.drawString(.scrollPos.x + .keyboardWidth + 2 * ContentInset, .plotTop + 24, texts().ui_NoNotes, .codeFont, colors.label_TextFaint)
        }

        .paintKeyboard(painter)
        .paintAxis(painter)
        .paintHeader(painter)
        .tempoRuler.paint(me, painter)
        .paintPlayhead(painter)
    }
}

impl RollView
{
    // Builds the piano roll inside its own scroll window, taking ownership of `document`.
    func create(parent: *Wnd, document: #move Document)->*RollView
        where ends parent.children
    {
        with let scroll = Wnd.create!{ScrollWnd}(parent, "scope.midi.scroll", {})
        {
            .dockStyle = .Center
            .updateFlags(.TransparentBars)
        }

        with let result = scroll.createView!{RollView}()
        {
            .scroll          = scroll
            .document        = #move document
            .backgroundStyle = .View
            .focusPolicy     = .Tab
            .wndFlags        |= .NoFocusRing
            .collectLanes()
            .mix.resize(result.document.tracks.count)
            .refreshFonts()
            .refreshLayout()
        }

        return result
    }
}

// A note's track is encoded in the same shade in the roll and in its overview.
func paintRollNote(painter: *Painter, bounds: Math.Rectangle, track: u32, ground, alternate: Color)
    where ends painter
{
    let strength = 0.58_f32 + cast(f32, track % 4) * 0.09
    painter.fillRoundRect(bounds, 2, 2, Color.lerp(ground, alternate, strength))
}
