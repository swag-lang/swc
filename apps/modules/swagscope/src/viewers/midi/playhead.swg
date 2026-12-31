#global #[Swag.StrictSafety]
#global internal
#global namespace Viewers.Midi

using Core, Pixel, Gui

private const PlayheadWidth = 2.0      // Thickness of the line.
private const PageMargin    = 0.1      // Share of the view the play head stands after when the view turns to it.
private const AxisReach     = 12.0     // Distance above the bar numbers from which a press addresses the time.

// The play head of the roll: where it stands, how the view follows it, and the pointer that moves it.
struct Playhead
{
    tick:        f64  = -1       // Place in the score; negative while the score rests at its start.
    isScrubbing: bool            // Whether the pointer holds it.
    isFollowed:  bool = true     // Whether the view turns its page when the play head leaves it.
}

impl RollView
{
    mtd xAtTick(tick: f64)->f64 => cast(f64, .plotLeft()) + tick * cast(f64, .pixelsPerTick)

    // Returns the line the play head draws, in the coordinates of the client area. It is empty when
    // the play head rests or stands outside the view.
    mtd playheadRect()->Math.Rectangle
    {
        let plot = .timePlot()
        if .playhead.tick < 0 or plot.isEmpty()
        {
            return {}
        }

        let x = Math.floor(.xAtTick(.playhead.tick) - cast(f64, .scrollPos.x))
        if x < plot.x or x >= plot.right()
        {
            return {}
        }

        return {cast(f32, x), plot.y, PlayheadWidth, plot.height}
    }

    // Moves the play head to `tick`, or puts it away when negative.
    //
    // The view turns to a play head that leaves it while it is followed; a reader who scrolled away
    // from it is left where they read. `reveal` brings the view to it in every case.
    mtd setPlayhead(tick: f64, reveal = false)
    {
        let before = .playheadRect()
        .playhead.tick = tick
        var after = .playheadRect()
        if tick >= 0 and after.isEmpty() and (reveal or (.playhead.isFollowed and not before.isEmpty()))
        {
            let room = .clientRect().width - .plotLeft()
            .scroll.setScrollPos(cast(f32, .xAtTick(tick)) - .plotLeft() - room * PageMargin, .scrollPos.y)
            .invalidate()
            return
        }

        if after.x == before.x and after.isEmpty() == before.isEmpty()
        {
            return
        }

        for line in [before, after] where not line.isEmpty()
        {
            .invalidateRect({line.x - 1, line.y, line.width + 2, line.height})
        }
    }

    mtd paintPlayhead(painter: *Painter)
        where ends painter
    {
        let line = .playheadRect()
        if not line.isEmpty()
        {
            painter.fillRect({line.x + .scrollPos.x, line.y + .scrollPos.y, line.width, line.height}, .themeColors().caret)
        }
    }

    // Takes a press on the time of the score, and reports whether it did. The play head goes with
    // the pointer from then on, and playback moves when the button is released.
    mtd beginScrub(position: Math.Point)->bool
    {
        if not .canScrub or not .timePlot().contains(position)
        {
            return false
        }

        .playhead.isScrubbing = true
        .setFocus()
        .captureMouse()
        .scrubTo(position)
        return true
    }

    mtd scrubTo(position: Math.Point)
    {
        let ticks = cast(f64, position.x + .scrollPos.x - .plotLeft()) / cast(f64, .pixelsPerTick)
        .setPlayhead(Math.clamp(ticks, 0, cast(f64, .document.durationTicks)))
    }

    mtd endScrub(position: Math.Point)
    {
        .scrubTo(position)
        .playhead.isScrubbing = false
        .releaseMouse()
        .sigScrubbed.call(me)
    }

    // The part of the client area where a horizontal place is a time: the lanes or the key rows, and
    // the numbers above them.
    private mtd timePlot()->Math.Rectangle
    {
        let client = .clientRect()
        let left   = .plotLeft()
        let top    = .showsTrackLanes() ? .scroll.stripInset() + AxisTop - AxisReach : HeaderHeight
        let bottom = .showsTrackLanes() ? Math.max(client.height - PlotBottom, .trackLaneTop() + 1) : client.height
        return {left, top, Math.max(client.width - left, 0), Math.max(bottom - top, 0)}
    }
}
