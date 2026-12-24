#global internal
#global namespace Viewers.PlainText

using Core, Gui, Pixel

// Draws the events of a log over time, one bar for each period, errors at the foot of the bar.
struct LogHistogram
{
    using wnd: Wnd

    const Id     = "scope.text.log.timeline"
    const Height = 60.0_f32

    // Room under the bars for the mark of the period in force, clear of what the bars cover.
    private const MarkHeight = 4.0_f32

    timeline: LogTimeline
    selected: LogTimeRange           // Period in force, or empty.
    hovered:  u64 = Swag.U64.Max     // Period under the pointer, or `U64.Max`.

    sigChoose:  SigArray!{func||(*Wnd, u64)}     // The start of the period the reader chose.
    sigZoom:    SigArray!{func||(*Wnd)}          // The reader asked for the detail of the period in force.
    sigHovered: SigArray!{func||(*Wnd)}          // Another period stands under the pointer, or none.
}

impl LogHistogram
{
    func create(parent: *Wnd)->*LogHistogram
        where ends parent.children
    {
        with let result = Wnd.create!{LogHistogram}(parent, {0, 0, 0, Height}, LogHistogram.Id)
        {
            .dockStyle       = .Top
            .margin.y        = 8
            .focusPolicy     = .Tab
            .backgroundStyle = .Transparent
            .hide()
        }

        return result
    }

    mtd setTimeline(timeline: LogTimeline)
    {
        .timeline = timeline
        .setHovered(Swag.U64.Max)
        .invalidate()
    }

    mtd select(range: LogTimeRange)
    {
        .selected = range
        .invalidate()
    }

    private mtd setHovered(index: u64)
    {
        if .hovered != index
        {
            .hovered = index
            .sigHovered.call(me)
            .invalidate()
        }
    }

    private mtd choose(index: u64)
    {
        if index < .timeline.buckets.count
        {
            .sigChoose.call(me, .timeline.rangeOf(index).start)
        }
    }

    mtd plotRect()->Math.Rectangle
    {
        let inset = .themeMetrics().focusRing_Size
        let area  = .clientRect()
        return {area.x + inset, area.y + inset, Math.max(0, area.width - 2 * inset), Math.max(0, area.height - 2 * inset - MarkHeight)}
    }

    mtd barRect(plot: Math.Rectangle, index: u64)->Math.Rectangle
    {
        let count = cast(f32, .timeline.buckets.count)
        let left  = plot.x + plot.width * cast(f32, index) / count
        let right = plot.x + plot.width * cast(f32, index + 1) / count
        return {left, plot.y, right - left, plot.height}
    }

    private mtd indexUnder(surfacePos: Math.Point)->u64
    {
        let plot  = .plotRect()
        let point = .surfaceToLocal(surfacePos)
        if not plot.contains(point) or .timeline.buckets.isEmpty()
        {
            return Swag.U64.Max
        }

        let share = (point.x - plot.x) / plot.width
        return Math.min(cast(u64, share * cast(f32, .timeline.buckets.count)), .timeline.buckets.count - 1)
    }
}

impl IWnd for LogHistogram
{
    mtd impl onPaint(evt: *PaintEvent)
    {
        if .timeline.buckets.isEmpty()
        {
            return
        }

        let painter = evt.paintContext.painter
        let colors  = .themeColors()
        let metrics = .themeMetrics()
        let line    = metrics.separator_HairlineSize
        let plot    = .plotRect()

        // The base line runs under every period, so an empty one reads as measured and empty.
        painter.fillRect(plot.x, plot.bottom() - line, plot.width, line, colors.line)
        let selected = .selected.isEmpty() ? Swag.U64.Max : .timeline.indexAt(.selected.start)
        for bucket, index in .timeline.buckets
        {
            let cell = .barRect(plot, index)
            if index == selected
            {
                painter.fillRect(cell, colors.selection)
                painter.fillRect(cell.x, cell.bottom() + MarkHeight * 0.5, cell.width, MarkHeight * 0.5, colors.arc)
            }
            else if index == .hovered
            {
                painter.fillRect(cell, colors.raised)
            }

            if not bucket.total()
            {
                continue
            }

            // One error among thousands of records keeps a visible foot.
            func barHeight(count, maximum: u32, full, least: f32)->f32
            {
                return count ? Math.max(least, full * cast(f32, count) / cast(f32, maximum)) : 0
            }

            let gap      = cell.width > 4 * line ? line : 0
            let warnings = barHeight(bucket.warnings, .timeline.maximum, plot.height, 2 * line)
            let errors   = Math.min(barHeight(bucket.errors, .timeline.maximum, plot.height, 2 * line), plot.height - warnings)
            let total    = Math.max(barHeight(bucket.total(), .timeline.maximum, plot.height, 2 * line), errors + warnings)
            let bottom   = plot.bottom()
            painter.fillRect(cell.x, bottom - total, cell.width - gap, total - errors - warnings, colors.faintText)
            painter.fillRect(cell.x, bottom - errors - warnings, cell.width - gap, warnings, colors.caution)
            painter.fillRect(cell.x, bottom - errors, cell.width - gap, errors, colors.critical)
        }

        if .showsFocusRing()
        {
            .theme().drawFocusRing(painter, .clientRect(), metrics.corner_Control)
        }
    }

    mtd impl onFocusEvent(evt: *FocusEvent)
    {
        .invalidate()
        evt.accepted = false
    }

    mtd impl onMouseEvent(evt: *MouseEvent)
    {
        switch evt.kind
        {
        case .Enter, .Move:                          .setHovered(.indexUnder(evt.surfacePos))
        case .Leave:                                 .setHovered(Swag.U64.Max)
        case .Pressed where evt.button == .Left:     .choose(.indexUnder(evt.surfacePos))
        case .DoubleClick where evt.button == .Left: .sigZoom.call(me)
        default:                                     evt.accepted = false
        }
    }

    mtd impl onKeyEvent(evt: *KeyEvent)
    {
        evt.accepted = evt.kind == .Pressed and evt.modifiers == .None
        if not evt.accepted
        {
            return
        }

        let selected = .selected.isEmpty() ? Swag.U64.Max : .timeline.indexAt(.selected.start)
        switch evt.key
        {
        case .Left:  .choose(.timeline.occupiedFrom(selected, forward: false))
        case .Right: .choose(.timeline.occupiedFrom(selected, forward: true))
        case .Enter: .sigZoom.call(me)
        default:     evt.accepted = false
        }
    }
}
