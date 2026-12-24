#global internal

using Core, Gui

struct SearchOverviewBar
{
    firstRow: u32
    count:    u32
}

// Each bar covers a bounded interval of the source file. Rows keep their original indexes even
// when several matches share a bar or start at the same byte.
struct ViewerSearchOverview
{
    using wnd: Wnd

    const MaxBars = 128_u32
    const Id      = "scope.search.results.overview"

    bars:     [MaxBars] SearchOverviewBar
    fileSize: u64
    span:     u64
    wideBars: u32
    count:    u32
    maximum:  u32
    range:    Viewer.SearchByteRange
    selected: u64 = Swag.U64.Max

    sigChoose: SigArray!{func||(*Wnd, u32)}
}

impl ViewerSearchOverview
{
    func create(parent: *Wnd)->*ViewerSearchOverview
        where ends parent.children
    {
        let height        = parent.themeMetrics().label_Height
        with let overview = Wnd.create!{ViewerSearchOverview}(parent, {0, 0, 0, height}, Id)
        {
            .dockStyle       = .Top
            .backgroundStyle = .Transparent
            .hide()
        }

        return overview
    }

    mtd setMatches(fileSize: u64, range: Viewer.SearchByteRange, matches: [..] const Viewer.SearchMatch)
    {
        .clear()
        if not fileSize or not matches.count
        {
            return
        }

        .fileSize = fileSize
        .count    = cast(u32, Math.min(fileSize, MaxBars))
        .span     = fileSize / .count
        .wideBars = cast(u32, fileSize % .count)
        if range.length
        {
            let offset = Math.min(range.offset, fileSize)
            .range = {offset, Math.min(range.length, fileSize - offset)}
        }
        else
        {
            .range = {0, fileSize}
        }

        // Share the remainder across the first intervals so the last one remains visible.
        let wideSpan = .span + 1
        let wideEnd  = .wideBars * wideSpan
        for match, index in matches where match.offset <= fileSize
        {
            let offset = Math.min(match.offset, fileSize - 1)
            let bucket = offset < wideEnd ? offset / wideSpan : .wideBars + (offset - wideEnd) / .span
            let bar    = ref .bars[bucket]
            if not bar.count
            {
                bar.firstRow = cast(u32, index)
            }

            bar.count += 1
            .maximum  = Math.max(.maximum, bar.count)
        }

        .show()
        .invalidate()
    }

    mtd select(offset: u64)
    {
        if .selected != offset
        {
            .selected = offset
            .invalidate()
        }
    }

    mtd clear()
    {
        for index in .count
        {
            .bars[index] = {}
        }

        .fileSize = 0
        .span     = 0
        .wideBars = 0
        .count    = 0
        .maximum  = 0
        .range    = {}
        .selected = Swag.U64.Max
        .hide()
    }
}

private impl ViewerSearchOverview
{
    mtd plotRect()->Math.Rectangle
    {
        let area    = .clientRect()
        let padding = .themeMetrics().list_Padding
        let line    = .themeMetrics().separator_HairlineSize
        return {area.x + padding, area.y + line, Math.max(0, area.width - 2 * padding), Math.max(0, area.height - 2 * line)}
    }

    mtd xAtOffset(rect: Math.Rectangle, offset: u64)->f32 =>
        rect.x + rect.width * cast(f32, cast(f64, offset) / cast(f64, .fileSize))

    mtd boundaryByte(index: u32)->u64 => index * .span + Math.min(index, .wideBars)
}

private impl IWnd for ViewerSearchOverview
{
    mtd impl onPaint(evt: *PaintEvent)
    {
        if not .count
        {
            return
        }

        let rect    = .plotRect()
        let painter = evt.paintContext.painter
        let colors  = .themeColors()
        let line    = .themeMetrics().separator_HairlineSize
        painter.fillRect(rect, colors.view_Bk)
        let start = .xAtOffset(rect, .range.offset)
        let end   = .xAtOffset(rect, .range.offset + .range.length)
        painter.fillRect(start, rect.y, end - start, rect.height, colors.raised)

        for bar, index in .bars[until .count] where bar.count
        {
            let left   = .xAtOffset(rect, .boundaryByte(cast(u32, index)))
            let right  = .xAtOffset(rect, .boundaryByte(cast(u32, index + 1)))
            let height = Math.max(line, rect.height * cast(f32, bar.count) / cast(f32, .maximum))
            painter.fillRect(left, rect.bottom() - height, right - left, height, colors.strongLine)
        }

        if .selected != Swag.U64.Max and .selected <= .fileSize
        {
            let left = .xAtOffset(rect, .selected)
            let mark = Math.min(2 * line, rect.width)
            painter.fillRect(Math.min(left, rect.right() - mark), rect.y, mark, rect.height, colors.arc)
        }
    }

    mtd impl onMouseEvent(evt: *MouseEvent)
    {
        if evt.kind == .Pressed and evt.button == .Left
        {
            let rect  = .plotRect()
            let point = .surfaceToLocal(evt.surfacePos)
            if point.y >= rect.y and point.y < rect.bottom()
            {
                for bar, index in .bars[until .count] where bar.count
                {
                    let left  = .xAtOffset(rect, .boundaryByte(cast(u32, index)))
                    let right = .xAtOffset(rect, .boundaryByte(cast(u32, index + 1)))
                    if point.x >= left and point.x < right
                    {
                        .sigChoose.call(me, bar.firstRow)
                        return
                    }
                }
            }
        }

        evt.accepted = false
    }
}
