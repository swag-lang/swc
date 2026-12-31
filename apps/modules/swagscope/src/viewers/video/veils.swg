#global internal
#global namespace Viewers.Film

using Core, Pixel, Gui

// The timeline and controls follow the host's palette and bottom action panel.
const VeilInk: Color = 0xFFFFFFFF

// Geometry of the shared two-row media panel.
const VeilInset      = 12.0     // Air between a veil's words and the edges of the window.
const BottomHeight   = 72.0     // Height of the bottom veil's shade.
const TimelineBottom = 56.0     // Distance from the bottom of the window to the timeline's centre.
const TimelineHeight = 24.0     // Height the timeline takes for the pointer.
const RowBottom      = 18.0     // Distance from the bottom of the window to the centre of the row.
const RowGap         = 12.0     // Air between two parts of the row.
const TrackSize      = 3.0      // Thickness of the timeline.
const KnobSize       = 14.0     // Diameter of the timeline's knob.
const ChapterNameMin = 72.0     // Least room worth naming the chapter in.
const KnobInset      = KnobSize * 0.5 + 1     // Room for the knob and its outline at either endpoint.
const TickHeight     = 9.0      // Height of the marks of a looped passage.
const ChapterDotSize = 3.0      // Diameter of a chapter's dot, the thickness of the track.
const ChapterDotInk: Color = 0x8CFFFFFF     // The veil's ink, faint enough not to compete with the knob.
const ChapterMarkGap = 6.0      // Least distance between two chapter dots.

/*
The timeline of a film, as the bottom veil draws it.

The part to come is a faint track, the part already read is lighter, the part played is Arc, and
a white knob stands at the play position. A chapter is a faint dot on the track. What the
pointer points at reads in the tip above the transport. A press moves the knob
there and a drag follows it; the film seeks once the hand lets go.
*/
struct VideoTimeline
{
    using wnd: Wnd

    sigStartChange: SigArray!{func||(*VideoTimeline)}     // Emitted when a press starts moving the knob.
    sigEndChange:   SigArray!{func||(*VideoTimeline)}     // Emitted when the knob is let go, or set by a call.
    sigPointer:     SigArray!{func||(*VideoTimeline)}     // Emitted when the pointer moves over the timeline or leaves it.

    minimum:   f32
    maximum:   f32 = 1
    current:   f32
    buffered:  f32 = -1        // Position read so far, or a negative value when unknown.
    chapters:  Array!{f32}     // Start of each chapter.
    loopStart: f32 = -1        // Where a looped passage starts, or a negative value without one.
    loopEnd:   f32 = -1        // Where it ends, or a negative value while only its start is set.
    railEmphasis: f32
    pointerX:  f32 = -1        // Where the pointer stands over the timeline, or a negative value.
    dragging:  bool
}

impl VideoTimeline
{
    // The knob and its outline stay inside the timeline's paint bounds, even at either endpoint.
    private mtd trackRoom()->Math.Rectangle
    {
        var room  = .clientRect()
        let inset = Math.min(KnobInset, room.width * 0.5)
        room.x     += inset
        room.width = Math.max(room.width - 2 * inset, 0)
        return room
    }

    // Sets the range of the timeline; the step is accepted for the slider it replaces.
    mtd setBounds(minimum, maximum, _: f32)
    {
        .minimum = minimum
        .maximum = Math.max(maximum, minimum)
        .invalidate()
    }

    mtd value()->f32 => .current

    // Moves the knob without telling anyone, as the clock does while the film plays.
    mtd setValueWithoutGesture(value: f32)
    {
        if .dragging
        {
            return
        }

        .current = Math.clamp(value, .minimum, .maximum)
        .invalidate()
    }

    // Moves the knob as a hand would, and tells who listens that it was let go there.
    mtd setValue(value: f32)
    {
        .current = Math.clamp(value, .minimum, .maximum)
        .invalidate()
        .sigEndChange.call(me)
    }

    // Says how far the film has been read, so the timeline can show it apart from what is to come.
    mtd setBuffered(value: f32)
    {
        if .buffered == value
        {
            return
        }

        .buffered = value
        .invalidate()
    }

    // Returns where `value` stands across the timeline.
    mtd positionOf(value: f32)->f32
    {
        let room = .trackRoom()
        let span = Math.max(.maximum - .minimum, 0.0001)
        return room.x + room.width * Math.clamp((value - .minimum) / span, 0, 1)
    }

    // Returns the value at the horizontal position `x`.
    mtd valueAt(x: f32)->f32
    {
        let room = .trackRoom()
        return .minimum + (.maximum - .minimum) * Math.clamp((x - room.x) / Math.max(room.width, 1), 0, 1)
    }
}

impl IWnd for VideoTimeline
{
    mtd impl onPaint(evt: *PaintEvent)
    {
        let painter = evt.paintContext.painter
        let room    = .clientRect()
        let rail    = .trackRoom()
        let centerY = room.vertCenter()
        let height  = TrackSize + .railEmphasis * .themeMetrics().wnd_BorderSize
        let track   = Math.Rectangle{rail.x, centerY - height * 0.5, rail.width, height}

        painter.setParams(.Antialiased)
        painter.fillRoundRect(track, height * 0.5, height * 0.5, .themeColors().line)
        if .buffered >= .minimum
        {
            let right = .positionOf(.buffered)
            painter.fillRoundRect(Math.Rectangle{track.x, track.y, right - track.x, height}, height * 0.5, height * 0.5, .themeColors().softText)
        }

        let knobX = .positionOf(.current)
        painter.fillRoundRect(Math.Rectangle{track.x, track.y, knobX - track.x, height}, height * 0.5, height * 0.5, .themeColors().arc)

        // A looped passage stands as a faint band across the rail, its start alone as a tick.
        if .loopStart >= .minimum
        {
            var band = .themeColors().arc
            band.a = 64
            let left = .positionOf(.loopStart)
            if .loopEnd > .loopStart
            {
                painter.fillRect(Math.Rectangle{left, centerY - TickHeight * 0.5, .positionOf(.loopEnd) - left, TickHeight}, band)
            }
            else
            {
                painter.fillRect(Math.Rectangle{Math.round(left), centerY - TickHeight * 0.5, 1, TickHeight}, .themeColors().arc)
            }
        }

        // Marks closer than their own air would merge into a band.
        var previousMark = -ChapterMarkGap
        for chapter in .chapters
        {
            let x = Math.round(.positionOf(chapter))
            if x - previousMark < ChapterMarkGap
            {
                continue
            }

            previousMark = x
            painter.fillCircle(x, centerY, ChapterDotSize * 0.5, ChapterDotInk)
        }

        painter.fillCircle(knobX, centerY, KnobSize * 0.5 + 1, .themeColors().faintText)
        painter.fillCircle(knobX, centerY, KnobSize * 0.5, VeilInk)
    }

    mtd impl onMouseEvent(evt: *MouseEvent)
    {
        let x = .surfaceToLocal(evt.surfacePos).x
        switch evt.kind
        {
        case .Enter:
            // Briefly acknowledge the pointer without changing the resting rail or its hit area.
            var options: AnimationOptions
            options.duration = Time.Duration.fromSeconds(.themeMetrics().motion_QuickSeconds)
            options.easing   = .EaseOut
            discard .app().animator.animateF32(me, AnimationChannel.from("Scope.Timeline.Hover"), 1, 0,
                func(track, value) { track.railEmphasis = value }, options,
                func|track = me|(_) { track.railEmphasis = 0 })

        case .Leave:
            .pointerX = -1
            .sigPointer.call(me)

        case .Pressed where evt.button == .Left and .isEnabled():
            .dragging = true
            .captureMouse()
            .current = .valueAt(x)
            .sigStartChange.call(me)
            .invalidate()

        case .Move:
            .pointerX = x
            if .dragging
            {
                .current = .valueAt(x)
                .invalidate()
            }

            .sigPointer.call(me)

        case .Released where .dragging:
            .dragging = false
            .releaseMouse()
            .current = .valueAt(x)
            .invalidate()
            .sigEndChange.call(me)

        default:
            evt.accepted = false
        }
    }
}

/*
The veil at the bottom of the picture: the timeline, then a row of the play button, the time in
mono and the chapter on the left, and on the right the options, tracks and sound.
*/
struct BottomVeil
{
    using wnd: Wnd

    late
    {
        timeline:      *VideoTimeline
        playButton:    *IconButton
        optionsButton: *IconButton
        tracksButton:  *IconButton
        volumeControl: *Viewer.VolumeControl
        timeButton:    *IconButton
    }

    elapsed: String     // Time played, written first and strong.
    length:  String     // Length of the film, written after it.
    chapter: String     // The chapter played, or empty.
    compact: bool       // A short cell uses one row for play, timeline and options.
}

impl BottomVeil
{
    // Creates a themed action button, matching the other viewers.
    private func createGlyph(parent: *Wnd, icon: ThemeIcons, id: WndId, flags = IconButtonFlags.None)->*IconButton
    {
        let button = Viewer.createActionButton(parent, icon, flags)
        button.id = id
        return button
    }

    func create(parent: *Wnd, toggleMute: func||(), setVolume: func||(f32), stepVolume: func||(s32))->*BottomVeil
    {
        with let result = Wnd.create!{BottomVeil}(parent, "scope.video.controls", Math.Rectangle{0, 0, 0, BottomHeight})
        {
            .backgroundStyle = .Transparent
            .wndFlags        |= .TopMost
        }

        result.timeline   = Wnd.create!{VideoTimeline}(result, "scope.video.timeline", Math.Rectangle{0, 0, 0, TimelineHeight})
        result.playButton = createGlyph(result, .Play, "scope.video.play")
        result.timeButton = IconButton.createQuiet(result, "scope.video.time", menu: false)
        result.timeButton.style.setFont(parent.theme().createDefaultFontFs(parent.themeMetrics().defaultFixedFontSize), .Regular)
        result.optionsButton = createGlyph(result, .Options, "scope.video.optionsButton")
        result.tracksButton  = createGlyph(result, .AudioTracks, "scope.video.tracksButton")
        result.volumeControl = Viewer.VolumeControl.create(result, toggleMute, setVolume, stepVolume)
        return result
    }

    // Returns the time the row writes: played, then the length.
    mtd timeText()->String => Format.toString("% / %", .elapsed, .length)

    // Writes the time of the row.
    mtd setTime(elapsed, length: string)
    {
        if .elapsed == elapsed and .length == length
        {
            return
        }

        .elapsed = elapsed
        .length  = length
        .timeButton.setQuietText(.timeText())
        .arrange()
        .invalidate()
    }

    // Places the timeline across the veil and the parts of the row along its line.
    mtd arrange()
    {
        let room  = .clientRect()
        let width = Math.max(room.width - 2 * VeilInset, 1)
        let glyph = .playButton.position.width
        let gap   = width < 300 ? .themeMetrics().miniBar_Padding : RowGap
        let time  = Math.ceil(.timeButton.itf.measureContent({}).x)
        let left  = room.x + VeilInset - glyph * 0.25
        let edge  = room.right() - VeilInset + glyph * 0.25
        if .compact
        {
            .volumeControl.hide()
            .tracksButton.hide()
            .playButton.setPosition({left, room.y, glyph, glyph})
            .optionsButton.setPosition({edge - glyph, room.y, glyph, glyph})
            var start = .playButton.position.right() + gap
            let clock = .optionsButton.position.x - start - time - 2 * gap >= 80
            .timeButton.show(clock)
            if clock
            {
                .timeButton.setPosition({start, room.vertCenter() - .timeButton.position.height * 0.5,
                                         time, .timeButton.position.height})
                start += time + gap
            }

            .timeline.setPosition({start, room.vertCenter() - TimelineHeight * 0.5,
                                   Math.max(1, .optionsButton.position.x - gap - start), TimelineHeight})
            return
        }

        let roomForExtras = edge - left - 2 * glyph - time - 2 * gap
        let iconGap       = .themeMetrics().action_Gap     // The gap of the chart between icon cells.
        let tracks        = roomForExtras >= 2 * (glyph + gap)
        .tracksButton.show(tracks)
        .timeButton.show(roomForExtras >= 0)
        .volumeControl.fit(roomForExtras - iconGap - (tracks ? glyph + iconGap : 0))
        let lineY = room.bottom() - RowBottom
        .timeline.setPosition(Math.Rectangle{room.x + VeilInset - KnobInset,
                                             room.bottom() - TimelineBottom - TimelineHeight * 0.5,
                                             width + 2 * KnobInset,
                                             TimelineHeight})
        .playButton.setPosition(Math.Rectangle{left, lineY - glyph * 0.5, glyph, glyph})
        .timeButton.setPosition(Math.Rectangle{.playButton.position.right() + gap,
                                               lineY - .timeButton.position.height * 0.5,
                                               time, .timeButton.position.height})

        // The right end of the row reads from the edge inwards: volume, tracks and options.
        var right = edge
        if .volumeControl.isLocallyVisible()
        {
            right -= .volumeControl.position.width
            .volumeControl.setPosition({right, lineY - glyph * 0.5, .volumeControl.position.width, glyph})
            right -= iconGap
        }

        if .tracksButton.isLocallyVisible()
        {
            right -= glyph
            .tracksButton.setPosition(Math.Rectangle{right, lineY - glyph * 0.5, glyph, glyph})
            right -= iconGap
        }

        right -= glyph
        .optionsButton.setPosition(Math.Rectangle{right, lineY - glyph * 0.5, glyph, glyph})
    }
}

impl IWnd for BottomVeil
{
    mtd impl onResizeEvent(_: *ResizeEvent)
    {
        if .volumeControl != null
        {
            .arrange()
        }
    }

    mtd impl onPaint(evt: *PaintEvent)
    {
        let painter = evt.paintContext.painter
        let room    = .clientRect()

        let metrics = .themeMetrics()
        let words   = .theme().createDefaultFont(metrics.defaultFontSize)
        let lineY   = room.bottom() - RowBottom

        let x        = .timeButton.position.right() + 2 * RowGap
        let textEnd  = .optionsButton.position.x
        let nameRoom = textEnd - RowGap - x
        if not .compact and not .chapter.isEmpty() and nameRoom >= ChapterNameMin
        {
            let name = Painter.elideString(.chapter, words, nameRoom, .deviceScale())
            painter.drawString(x, words.opticalLineTop(lineY), name, words, .themeColors().faintText)
        }
    }
}
