#global internal
#global namespace Viewers.Midi

using Core, Gui, Pixel

// Shows and selects authored tempo events along the note timeline.
struct TempoRuler
{
    visible:  bool
    selected: u64
}

impl TempoRuler
{
    mtd height(roll: *RollView)->f32 => .visible ? Math.ceil(2.5 * roll.codeFont.height) : 0

    mtd toggle(roll: *RollView)
    {
        if roll.document.tempos.isEmpty()
        {
            return
        }

        .visible = not .visible
        roll.refreshLayout()
        if .visible
        {
            .select(roll, .selected)
        }
    }

    mtd canStep(roll: *RollView, forward: bool)->bool => .visible and
                                                         (forward ? .selected + 1 < roll.document.tempos.count : .selected != 0)

    mtd step(roll: *RollView, forward: bool)
    {
        if .canStep(roll, forward)
        {
            .select(roll, forward ? .selected + 1 : .selected - 1)
        }
    }

    // The full-resolution event remains inspectable even when several marks share one pixel.
    mtd reading(roll: *RollView)->String
    {
        let tempo = ref roll.document.tempos[.selected]
        let bpm   = 60_000_000.0 / cast(f64, tempo.microsPerQuarter)
        if tempo.elapsedSeconds < 0
        {
            return Format.toString(texts().ui_TempoMark, bpm, tempo.tick)
        }

        return Format.toString(texts().ui_TimedTempoMark, bpm, tempo.tick, tempo.elapsedSeconds)
    }

    mtd xAtTick(roll: *RollView, tick: u64)->f64 => cast(f64, roll.plotLeft()) + cast(f64, tick) * cast(f64, roll.pixelsPerTick)

    mtd selectAt(roll: *RollView, x: f32)
    {
        let tick   = cast(f64, x - roll.plotLeft()) / cast(f64, roll.pixelsPerTick)
        let events = roll.document.tempos.toSlice()
        var index  = tempoAtOrAfter(events, cast(u64, Math.ceil(Math.max(tick, 0))))
        if index == events.count or
           (index and tick - cast(f64, events[index - 1].tick) <= cast(f64, events[index].tick) - tick)
        {
            index -= 1
        }

        .select(roll, index)
    }

    private mtd select(roll: *RollView, index: u64)
    {
        .selected = index
        let x     = cast(f32, .xAtTick(roll, roll.document.tempos[index].tick))
        let left  = roll.plotLeft()
        let width = roll.clientRect().width
        if x < roll.scrollPos.x + left or x >= roll.scrollPos.x + width
        {
            roll.scroll.setScrollPos(x - (width + left) * 0.5, roll.scrollPos.y)
        }

        roll.invalidate()
    }

    mtd paint(roll: *RollView, painter: *Painter)
        where ends any FontCache.fonts
        where ends any FontCache.glyphCaches
        where ends painter
    {
        if not .visible
        {
            return
        }

        let lane  = roll.tempoRulerRect()
        let ink   = roll.themeColors()
        let left  = cast(f64, lane.x + roll.plotLeft())
        let right = cast(f64, lane.right())
        let font  = roll.codeFont
        let y     = font.opticalLineTop(lane.y + lane.height * 0.28)
        painter.fillRect(lane, ink.view_Bk)
        painter.drawString(lane.x + roll.themeMetrics().floating_Inset, y, texts().ui_Tempo, font, ink.softText)
        if right <= left
        {
            return
        }

        let reading = .reading(roll)
        let label   = Painter.elideString(reading, font, cast(f32, right - left), roll.deviceScale())
        painter.drawString(cast(f32, left), y, label, font, ink.text)

        let events    = roll.document.tempos.toSlice()
        let origin    = cast(f64, roll.plotLeft())
        let scale     = cast(f64, roll.pixelsPerTick)
        let hairline  = painter.hairline(1)
        let tickStep  = Math.max(cast(u64, Math.ceil(cast(f64, hairline) / scale)), 1)
        let markTop   = lane.y + lane.height * 0.72
        let thickness = lane.bottom() - markTop
        var index     = tempoAtOrAfter(events, cast(u64, Math.ceil((left - origin) / scale)))
        while index < events.count
        {
            let tick = events[index].tick
            let x    = .xAtTick(roll, tick)
            if x >= right
            {
                break
            }

            painter.fillRect(Math.Rectangle{painter.snapToDeviceX(cast(f32, x)), markTop, hairline, thickness}, ink.faintText)

            // Advance by at least one device pixel even when many events share a tick or pixel.
            index = tempoAtOrAfter(events, tick + tickStep)
        }

        let selected = .xAtTick(roll, events[.selected].tick)
        if selected >= left and selected < right
        {
            painter.fillRect(Math.Rectangle{painter.snapToDeviceX(cast(f32, selected)), markTop, 2 * hairline, thickness}, ink.arc)
        }
    }
}

private func tempoAtOrAfter(events: [..] const Tempo, tick: u64)->u64
{
    var lower = 0_u64
    var upper = events.count
    while lower < upper
    {
        let middle = lower + (upper - lower) / 2
        if events[middle].tick < tick
        {
            lower = middle + 1
        }
        else
        {
            upper = middle
        }
    }

    return lower
}
