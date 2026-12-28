#global internal
#global namespace Viewers.Sound

using Core, Pixel, Gui, Audio

struct SoundCommands {}

impl SoundCommands
{
    const GoToLandmark     = "scope.sound.goToLandmark"
    const PreviousLandmark = "scope.sound.previousLandmark"
    const NextLandmark     = "scope.sound.nextLandmark"
    const PlayLoop         = "scope.sound.playLoop"
    const LoopClear        = "scope.sound.loopClear"
    const ReadMarkers      = "scope.sound.readMarkers"
}

// Names the absence of a loop or of a marker.
const NoMark = Swag.U64.Max

// Markers and loops kept from one file. A damaged or hostile chunk can hold hundreds of thousands,
// which no reader can tell apart on a wave or in a list.
const MaxFileMarkers = 16_384_u64
const MaxFileLoops   = 1_024_u64

// Markers that the lens lists before a query asks for some.
const MostListedMarkers = 200_u64

// The markers and the loops that a sound file holds, checked against its length.
struct FileMarks
{
    landmarks:  Array!{Landmark}      // By position.
    loops:      Array!{SoundLoop}     // In the order of the file.
    isDamaged:  bool                  // The file holds markers that cannot be read.
    hasOmitted: bool                  // Some markers or loops lie outside the sound, or exceed the limits.
}

impl FileMarks
{
    // Reads the marks of `fileName`, whose sound has `frameCount` frames. A file whose marks are
    // damaged still plays, so the failure is only noted.
    func read(fileName: string, sampleRate: u32, frameCount: u64)->FileMarks
    {
        if not sampleRate or not frameCount
        {
            return {}
        }

        var failure: Swag.Error
        var source = catch SoundMarkers.read(fileName) into failure orelse {}
        if let error = failure.value()
        {
            return {isDamaged: not (error is Core.Errors.UnsupportedFormatError)}
        }

        return FileMarks.create(ref source, sampleRate, frameCount)
    }

    // Keeps the marks of `source` that a sound of `frameCount` frames can play.
    func create(source: *SoundMarkers, sampleRate: u32, frameCount: u64)->FileMarks
    {
        var result: #returntype
        source.markers.sort(func(a, b)->s32
        {
            return a.position != b.position ? a.position <=> b.position : a.id <=> b.id
        })

        for ref marker in source.markers
        {
            if marker.position > frameCount or result.landmarks.count == MaxFileMarkers
            {
                result.hasOmitted = true
                break
            }

            result.landmarks.add(Landmark{seconds: cast(f64, marker.position) / cast(f64, sampleRate), label: marker.label,
                                          source: .Embedded, id: marker.id, note: marker.note, frameCount: marker.frameCount})
        }

        for loop in source.loops
        {
            // Some writers give the frame after the loop where the format asks for its last one.
            var kept: SoundLoop = loop
            if kept.end == frameCount + 1
            {
                kept.end = frameCount
            }

            if kept.start >= kept.end or kept.end > frameCount or result.loops.count == MaxFileLoops
            {
                result.hasOmitted = true
                continue
            }

            result.loops.add(kept)
        }

        return result
    }
}

// Returns how a loop is described beside its times. The voice plays every loop forward, which is
// said of a loop that asks for something else.
func loopModeText(mode: SoundLoopMode)->string
{
    switch mode
    {
    case .Alternating: return texts().ui_LoopAlternating
    case .Backward:    return texts().ui_LoopBackward
    case .Custom:      return texts().ui_LoopCustom
    default:           return ""
    }
}

private struct PlayLoopOptions
{
    #[CommandLine.ArgParams(help: "Number of the loop, from 1. Without it, the loop at the playhead starts or stops.")]
    loop: u64
}

// One marker of the report, in its order on the command line.
struct MarkerReport
{
    index:      u64     // Number `scope.sound.goToLandmark` takes, from 1.
    id:         u32     // Identifier the file gives, or zero.
    source:     LandmarkSource
    label:      String
    note:       String
    frame:      u64
    frameCount: u64     // Length of the region the marker opens, or zero.
    seconds:    f64
}

// One loop of the report.
struct LoopReport
{
    index:        u64     // Number `scope.sound.playLoop` takes, from 1.
    id:           u32
    startFrame:   u64
    endFrame:     u64     // Frame after the last one.
    startSeconds: f64
    endSeconds:   f64
    mode:         SoundLoopMode
    repeatCount:  u32      // Plays the file asks for, or zero without an end.
    isRelease:    bool     // The loop plays once the note is let go.
    isActive:     bool
}

// What `scope.sound.readMarkers` returns. `ready` is false until the sound has opened.
struct MarkersReport
{
    ready:      bool
    sampleRate: u32
    frameCount: u64
    isDamaged:  bool     // The file holds markers that cannot be read.
    hasOmitted: bool     // Some markers or loops of the file are left out.
    markers:    Array!{MarkerReport}
    loops:      Array!{LoopReport}
    loopStart:  u64     // First frame of the passage that repeats.
    loopEnd:    u64     // Frame after the last one of that passage, or zero without one.
}

impl Panel
{
    // Returns the nearest frame to `seconds`. An instant that [[secondsAt]] gives returns to its frame.
    mtd frameAt(seconds: f64)->u64 => cast(u64, Math.round(Math.max(seconds, 0) * cast(f64, .sound.sampleRateHz())))

    mtd secondsAt(frame: u64)->f64 => .sound.sampleRateHz() ? cast(f64, frame) / cast(f64, .sound.sampleRateHz()) : 0

    // Returns the frame at which playback stands, exact while a voice plays the recording.
    mtd playbackFrame()->u64
    {
        return .voice and not .sceneSilent ? .voice.playbackSampleFrame() : .frameAt(cast(f64, .playbackPosition()))
    }

    // Returns the frames of the looped passage, whose end is zero when there is none.
    mtd loopFrames()->struct { start: u64, end: u64 }
    {
        if .loopStart < 0 or .loopEnd <= .loopStart
        {
            return {0, 0}
        }

        let start = .frameAt(.loopStart)
        let end   = Math.min(.frameAt(.loopEnd), .sound.sampleFrameCount())
        return end > start ? {start, end} : {0, 0}
    }

    // Reports whether the voice repeats the looped passage, and so never reaches the end of the
    // recording.
    mtd repeats()->bool => not .sceneSilent and .playbackFrame() < .loopFrames().end

    // Gives a voice the looped passage, which it repeats without a gap. A voice that refuses it plays
    // on, and [[followLoop]] brings it back.
    mtd holdLoop(voice: *Voice)
    {
        let frames = .loopFrames()
        if frames.end
        {
            catch voice.setLoopRange(frames.start, frames.end)
        }
        else
        {
            catch voice.clearLoopRange()
        }
    }

    // Returns which loop of the file plays, or [[NoMark]].
    mtd activeLoop()->u64
    {
        let frames = .loopFrames()
        for loop, index in .marks.loops where frames.end and loop.start == frames.start and loop.end == frames.end
        {
            return index
        }

        return NoMark
    }

    // Returns the loop to play from where playback stands: the one around it, then the next one, then
    // the first of the file.
    private mtd loopAtPlayhead()->u64
    {
        let frame = .playbackFrame()
        var next  = NoMark
        for loop, index in .marks.loops
        {
            if loop.start <= frame and frame < loop.end
            {
                return index
            }

            if loop.start > frame and (next == NoMark or loop.start < .marks.loops[next].start)
            {
                next = index
            }
        }

        return next == NoMark ? 0 : next
    }

    // Repeats one loop of the file, from where playback stands when it is inside, else from its start.
    mtd playLoop(index: u64)
        where ends .backHistory
    {
        if index >= .marks.loops.count or not .engineReady
        {
            return
        }

        let loop  = .marks.loops[index]
        let frame = .playbackFrame()
        if frame < loop.start or frame >= loop.end
        {
            .goToInstant(.secondsAt(loop.start))
        }

        .loopStart = .secondsAt(loop.start)
        .loopEnd   = .secondsAt(loop.end)
        .refreshLoop()
        if not .playing
        {
            .requestPlaybackToggle()
        }
    }

    mtd playNamedLoop(arguments: [..] const string)
        where ends .backHistory
    {
        var options: PlayLoopOptions
        discard catch Commands.parse(ref options, arguments)
        {
            return
        }
        if options.loop
        {
            .playLoop(options.loop - 1)
        }
        else if .loopFrames().end
        {
            .clearLoop()
        }
        else
        {
            .playLoop(.loopAtPlayhead())
        }
    }

    // Goes to an instant of the recording, on its exact frame when the voice can.
    mtd goToInstant(seconds: f64)
        where ends .backHistory
    {
        if not .goToSampleFrame(.frameAt(seconds))
        {
            .jumpTo(cast(f32, seconds))
        }
    }

    // Reports whether a marker lies ahead of the playhead, or behind it.
    //
    // While the sound plays, the marker just passed is not the previous one: a reader who presses
    // twice goes back twice. A clock that only gives seconds has the same margin both ways.
    private mtd liesBeyond(mark: *const Landmark, forward: bool)->bool
    {
        let margin = .playing or not .canGoToSampleFrame() ? .frameAt(LandmarkMargin) : 0
        let marked = .frameAt(mark.seconds)
        let stands = .playbackFrame()
        if forward
        {
            return marked > stands + (.canGoToSampleFrame() ? 0 : margin)
        }

        return marked + margin < stands
    }

    // Returns the closest marker ahead of the playhead, or behind it, or [[NoMark]].
    private mtd nearestLandmark(forward: bool)->u64
    {
        var result = NoMark
        for ref mark, index in .landmarks where .liesBeyond(mark, forward)
        {
            if result == NoMark or (mark.seconds < .landmarks[result].seconds) == forward
            {
                result = index
            }
        }

        return result
    }

    mtd seekPreviousLandmark()
        where ends .backHistory => .seekLandmark(.nearestLandmark(forward: false))
    mtd seekNextLandmark()
        where ends .backHistory => .seekLandmark(.nearestLandmark(forward: true))

    mtd seekLandmark(index: u64)
        where ends .backHistory
    {
        if index < .landmarks.count
        {
            .goToInstant(.landmarks[index].seconds)
        }
    }

    // Gives the wave the markers and the loops to draw.
    mtd refreshMarks()
    {
        let wave = .waveform
        wave.marks.clear()
        for ref mark, index in .landmarks
        {
            wave.marks.add({seconds: mark.seconds, label: mark.label, landmark: index})
        }

        wave.marks.sort(func(a, b)->s32 => a.seconds <=> b.seconds)
        wave.loops.clear()
        for loop in .marks.loops
        {
            wave.loops.add({start: .secondsAt(loop.start), end: .secondsAt(loop.end)})
        }

        wave.invalidate()
    }

    // Returns the times of the looped passage, in thousandths when the clock tells no difference.
    mtd loopText()->String
    {
        let start = Viewer.timeText(.loopStart)
        let end   = Viewer.timeText(.loopEnd)
        if start != end
        {
            return Format.toString(texts().ui_Loop, start, end)
        }

        return Format.toString(texts().ui_Loop, Format.toString("%{f3}", .loopStart), Format.toString("%{f3} s", .loopEnd))
    }

    // Offers each marker by name. A command that is only looked up by its name needs none of them.
    mtd describeLandmarks(entries: *Viewer.LensEntries)
    {
        if entries.requestedId.count
        {
            return
        }

        for ref mark, index in .landmarks
        {
            let label = mark.label.isEmpty() ? Format.toString(texts().word_Marker, index + 1) : mark.label
            let title = Format.toString("% · % · %", label, Viewer.timeText(mark.seconds), landmarkSourceText(mark.source))
            entries.addOptionInvocation(SoundCommands.GoToLandmark, "position", Format.toString("%", index + 1), title, .GoTo)

            // A reader looks a long list up by name rather than going through it.
            if index + 1 == MostListedMarkers and entries.query.isEmpty()
            {
                break
            }
        }
    }

    // Offers the loops of the file to the lens and to tools.
    mtd describeLoops(entries: *Viewer.LensEntries, ready: bool)
        where entries.invoke keeps me
    {
        let strings = texts()
        let loops   = ref .marks.loops
        if loops.isEmpty() and not entries.collectingCommands and not entries.requestedId.count
        {
            return
        }

        let active = .activeLoop()
        entries.addArgumentCommand(SoundCommands.PlayLoop,
                                   strings.cmd_PlayLoop,
                                   .RepeatAll,
                                   func|view = me|(arguments) { view.playNamedLoop(arguments) },
                                   disabled: not ready or loops.isEmpty(),
                                   defaultKey: {modifiers: .None, key: .L},
                                   argumentHelp: "Use loop: with a one-based loop number of the file. Without it, the loop at the playhead starts, or the looped passage stops.",
                                   argumentType: PlayLoopOptions)
        if entries.requestedId.count
        {
            return
        }

        for loop, index in deref loops
        {
            var title = Format.toString(strings.ui_LoopRow, index + 1, .secondsAt(loop.start), .secondsAt(loop.end))
            let mode  = loopModeText(loop.mode)
            if mode.count
            {
                title = Format.toString("% · %", title, mode)
            }

            entries.addOptionInvocation(SoundCommands.PlayLoop, "loop", Format.toString("%", index + 1), title, .RepeatAll, disabled: not ready, checked: index == active)
        }
    }

    // Returns the markers and the loops of the recording.
    mtd markersReport()->MarkersReport
    {
        if not .opened
        {
            return {}
        }

        let passage = .loopFrames()
        let active  = .activeLoop()
        var result  = MarkersReport{ready: true, sampleRate: .sound.sampleRateHz(), frameCount: .sound.sampleFrameCount(),
                                    isDamaged: .marks.isDamaged, hasOmitted: .marks.hasOmitted,
                                    loopStart: passage.start, loopEnd: passage.end}
        for ref mark, index in .landmarks
        {
            result.markers.add({index: index + 1, id: mark.id, source: mark.source, label: mark.label, note: mark.note,
                                frame: .frameAt(mark.seconds), frameCount: mark.frameCount, seconds: mark.seconds})
        }

        for loop, index in .marks.loops
        {
            result.loops.add({index: index + 1, id: loop.id, startFrame: loop.start, endFrame: loop.end,
                              startSeconds: .secondsAt(loop.start), endSeconds: .secondsAt(loop.end),
                              mode: loop.mode, repeatCount: loop.repeatCount, isRelease: loop.isRelease, isActive: index == active})
        }

        return result
    }

    // Registers the command whose value a tool reads.
    mtd registerViewCommands(catalog: *Commands.Catalog, label: string) fail
        where ends catalog
    {
        let read = Commands.Binding{
            spec: {name: SoundCommands.ReadMarkers, title: texts().cmd_ReadMarkers,
                   description: "Return the markers and the loops of the sound, with their frames and times. When ready is false the sound is still opening: ask again."},
            invoke: func|view = me|(_, _, receive) fail
            {
                if receive
                {
                    try receive(view.markersReport())
                }
            }}
        try catalog.join("scope.sound", label, [read])
    }

    // Lists the loops in the information sheet, with the frames a sampler needs.
    mtd describeLoopFrames(sheet: *InfoSheet)
        where ends sheet
    {
        const MostRows = 32_u64
        let strings = texts()
        if .marks.loops.isEmpty()
        {
            return
        }

        sheet.addSection(strings.ui_Loops)
        for loop, index in .marks.loops where index < MostRows
        {
            var reading = Format.toString("%–%", loop.start, loop.end - 1)
            if loop.repeatCount
            {
                reading += Format.toString(" · ×%", loop.repeatCount)
            }

            let mode = loopModeText(loop.mode)
            if mode.count
            {
                reading += Format.toString(" · %", mode)
            }

            sheet.addReading(Format.toString(strings.ui_LoopNumber, index + 1), reading, copyValue: reading)
        }

        if .marks.loops.count > MostRows
        {
            sheet.addNote(Format.toString(strings.ui_LoopsOmitted, .marks.loops.count - MostRows))
        }
    }
}

// A marker as the wave draws it.
struct WaveMark
{
    seconds:  f64
    label:    String
    landmark: u64     // Index of the marker in the panel.
}

// A loop of the file as the wave draws it.
struct WaveLoop
{
    start, end: f64
}

// A label that the wave has drawn, and where.
struct WaveLabel
{
    area:     Math.Rectangle
    landmark: u64
}

private
{
    const LandmarkMargin  = 0.05     // Seconds after a marker during which it still is the current one.
    const LoopRowHeight   = 14.0     // Height of the row of the loops, under the bars.
    const LoopLineHeight  = 3.0      // Thickness of the line that stands for a loop.
    const LoopLineGap     = 2.0      // Air between two loops that overlap.
    const LabelRowHeight  = 18.0     // Height of the row of the labels, under the loops.
    const LabelSize       = 12_u32
    const LabelGap        = 5.0      // Air between the line of a marker and its label.
    const MinLabelWidth   = 24.0     // A shorter room would hold no word.
    const MinMarkDistance = 3.0      // Markers closer than this share one line.
    const MinMarkedBars   = 40.0     // Least height of the bars that leaves room for the rows under them.
}

impl WaveformView
{
    // Returns the height that the rows of the loops and of the labels take under the bars. A
    // short wave gives up the labels first, then the loops.
    mtd markRowsHeight(room: f32)->struct { loops: f32, labels: f32 }
    {
        var result: #returntype
        result.loops = .loops.isEmpty() ? 0 : LoopRowHeight
        for ref mark in .marks where not mark.label.isEmpty()
        {
            result.labels = LabelRowHeight
            break
        }

        if room - result.loops - result.labels < MinMarkedBars
        {
            result.labels = 0
        }

        if room - result.loops < MinMarkedBars
        {
            result.loops = 0
        }

        return result
    }

    // Returns the line of the row on which a loop stands: loops that overlap take two in turn.
    private mtd loopLine(index: u64)->u64
    {
        var overlaps = 0_u64
        let loop     = .loops[index]
        for other in index where .loops[other].start < loop.end and .loops[other].end > loop.start
        {
            overlaps += 1
        }

        return overlaps % 2
    }

    // Returns the loop drawn at `x` on the row of the loops: the shortest one, as it can stand inside of
    // another.
    mtd loopAt(x: f32)->u64
    {
        let axis = .axis()
        let room = .clientRect()
        var best = NoMark
        for loop, index in .loops
        {
            let left  = room.x + axis.fraction(loop.start) * room.width
            let right = Math.max(room.x + axis.fraction(loop.end) * room.width, left + LoopLineHeight)
            if x < left or x > right
            {
                continue
            }

            if best == NoMark or loop.end - loop.start < .loops[best].end - .loops[best].start
            {
                best = index
            }
        }

        return best
    }

    // Draws the loops of the file: a line under the bars for each one, in Arc for the one that plays.
    mtd paintLoops(painter: *Painter, bars: Math.Rectangle)
        where ends painter
    {
        let colors = .themeColors()
        let axis   = .axis()
        let active = .panel?.activeLoop() orelse NoMark
        for loop, index in .loops
        {
            let first = axis.fraction(loop.start)
            let last  = axis.fraction(loop.end)
            if last < 0 or first > 1
            {
                continue
            }

            let left  = bars.x + Math.clamp(first, 0, 1) * bars.width
            let right = Math.max(bars.x + Math.clamp(last, 0, 1) * bars.width, left + LoopLineHeight)
            let y     = bars.bottom() + LoopLineHeight + cast(f32, .loopLine(index)) * (LoopLineHeight + LoopLineGap)
            painter.fillRoundRect(Math.Rectangle{left, y, right - left, LoopLineHeight}, LoopLineHeight * 0.5, LoopLineHeight * 0.5, index == active ? colors.arc : colors.strongLine)
        }
    }

    // Draws the markers across the bars, and their labels under them as far as the next one.
    mtd paintMarks(painter: *Painter, bars: Math.Rectangle, loopsHeight, labelsHeight: f32)
        where ends .labels
        where ends any FontCache.fonts
        where ends any FontCache.glyphCaches
        where ends painter
    {
        .labels.clear()
        let colors = .themeColors()
        let axis   = .axis()
        let font   = .theme().createDefaultFont(LabelSize)
        let top    = bars.bottom() + loopsHeight
        var drawn  = -MinMarkDistance     // Where the last line stands.
        var taken  = bars.x     // Where the last label ends.
        for ref mark, index in .marks
        {
            let fraction = axis.fraction(mark.seconds)
            if fraction < 0 or fraction > 1
            {
                continue
            }

            let x        = bars.x + Math.min(Math.round(fraction * bars.width), bars.width - 1)
            let labelled = labelsHeight > 0 and not mark.label.isEmpty()
            if x - drawn < MinMarkDistance
            {
                continue
            }

            painter.fillRect(Math.Rectangle{x, bars.y, 1, (labelled ? top + labelsHeight : bars.bottom()) - bars.y}, colors.strongLine)
            drawn = x
            if not labelled
            {
                continue
            }

            // The label ends before the next one that differs in place.
            var limit = bars.right()
            for other in index + 1 until .marks.count where not .marks[other].label.isEmpty()
            {
                let next = ref .marks[other]
                let at   = bars.x + axis.fraction(next.seconds) * bars.width
                if at - x >= MinMarkDistance
                {
                    limit = Math.min(limit, at - LabelGap)
                    break
                }
            }

            // Near the right end, the label stands before its line when no other label is there.
            let room   = limit - x - LabelGap
            let before = room < MinLabelWidth and limit == bars.right()
            let width  = before ? x - LabelGap - taken - LabelGap : room
            if width < MinLabelWidth
            {
                continue
            }

            let text   = Painter.elideString(mark.label, font, width)
            let length = Painter.measureString(text, font).width
            let left   = before ? x - LabelGap - length : x + LabelGap
            painter.drawString(left, top + labelsHeight - font.height, text, font, colors.softText)
            .labels.add({area: {Math.min(left, x), top, length + LabelGap, labelsHeight}, landmark: mark.landmark})
            taken = Math.max(left + length, x)
        }
    }

    // Runs what a click under the bars chose, a loop or the label of a marker, and reports whether it
    // chose one.
    mtd chooseMark(position: Math.Point)->bool
    {
        for label in .labels where label.area.contains(position)
        {
            .sendCommand!{Viewer.PositionOptions}(SoundCommands.GoToLandmark, {position: label.landmark + 1})
            return true
        }

        let loop = .loopsArea.contains(position) ? .loopAt(position.x) : NoMark
        if loop == NoMark
        {
            return false
        }

        if .panel and .panel.activeLoop() == loop
        {
            .sendCommandEvent(SoundCommands.LoopClear)
        }
        else
        {
            .sendCommand!{PlayLoopOptions}(SoundCommands.PlayLoop, {loop: loop + 1})
        }

        return true
    }
}
