#global #[Swag.StrictSafety]
#global internal

using Core, Gui

// The lines of tiles, or of archive rows, that one label names.
struct ExplorerGridBand
{
    first: u64
    end:   u64
    top:   f32     // Where the label stands.
    lines: f32     // Where the first line starts, under the label.
}

// Places the cells of the grid: equal cells in lines, cut into bands when the listing has groups.
// Heights are in the coordinates of the page, before it is scrolled.
struct ExplorerGridFlow
{
    columns:       u64        = 1
    cell:          Math.Point = {160, 152}     // Pitch from one cell to the next.
    headingHeight: f32     // Height of the label of a band, zero when the listing has no groups.
    contentHeight: f32
    bands:         Array!{ExplorerGridBand}
}

impl ExplorerGridFlow
{
    // Lays `count` cells out under `groups`. `inset` is the air left around the page, and kept
    // under a label when the cells need it for their ring.
    mtd arrange(groups: [..] const ListSection, count: u64, headingHeight, inset: f32, insetLines: bool)
        where ends .bands
    {
        .bands.clear()
        .headingHeight = groups.count ? headingHeight : 0
        if not groups.count
        {
            .bands.add({end: count, lines: inset})
            .contentHeight = 2 * inset + cast(f32, .linesOf(count)) * .cell.y
            return
        }

        var top = 0.0_f32
        for ref group, index in groups
        {
            let end   = index + 1 < groups.count ? groups[index + 1].firstRow : count
            let lines = top + headingHeight + (insetLines ? inset : 0)
            .bands.add({first: group.firstRow, end: end, top: top, lines: lines})
            top = lines + cast(f32, .linesOf(end - group.firstRow)) * .cell.y
        }

        .contentHeight = top + inset
    }

    private mtd const linesOf(count: u64)->u64 => (count + .columns - 1) / .columns

    // Returns the band holding `row`.
    mtd const bandOf(row: u64)->u64
    {
        var low  = 0_u64
        var high = .bands.count
        while low + 1 < high
        {
            let middle = (low + high) / 2
            if .bands[middle].first <= row
            {
                low = middle
            }
            else
            {
                high = middle
            }
        }

        return low
    }

    // Returns the band standing at the height `y`, the first one above the page.
    mtd const bandAt(y: f32)->u64
    {
        var low  = 0_u64
        var high = .bands.count
        while low + 1 < high
        {
            let middle = (low + high) / 2
            if .bands[middle].top <= y
            {
                low = middle
            }
            else
            {
                high = middle
            }
        }

        return low
    }

    // Returns where the cell of `row` starts, from the first column.
    mtd const place(row: u64)->Math.Point
    {
        if .bands.isEmpty()
        {
            return {}
        }

        let band = ref .bands[.bandOf(row)]
        let at   = row - band.first
        return {cast(f32, at % .columns) * .cell.x, band.lines + cast(f32, at / .columns) * .cell.y}
    }

    // Returns the row whose cell holds `point`, measured from the first column, or `U64.Max` in
    // the `gap` between two cells and everywhere else.
    mtd const rowAt(point: Math.Point, gap: f32)->u64
    {
        if .bands.isEmpty()
        {
            return Swag.U64.Max
        }

        let band  = ref .bands[.bandAt(point.y)]
        let local = Math.Point{point.x, point.y - band.lines}
        if local.x < 0 or local.y < 0
        {
            return Swag.U64.Max
        }

        let column = cast(u64, local.x / .cell.x)
        let line   = cast(u64, local.y / .cell.y)
        let row    = band.first + line * .columns + column
        if column >= .columns or
           row >= band.end or
           local.x - cast(f32, column) * .cell.x >= .cell.x - gap or
           local.y - cast(f32, line) * .cell.y >= .cell.y - gap
        {
            return Swag.U64.Max
        }

        return row
    }

    // Returns the rows a viewport of `height` shows once scrolled to `scroll`.
    mtd const visibleRange(scroll, height: f32)->struct {first: u64, end: u64}
    {
        if .bands.isEmpty()
        {
            return {first: 0, end: 0}
        }

        let top   = ref .bands[.bandAt(scroll)]
        let line  = cast(u64, Math.max(0.0, scroll - top.lines) / .cell.y)
        let first = Math.min(top.first + line * .columns, top.end)

        // Two lines more than what shows: a partly scrolled page is always covered, and the
        // previews of the next line are ready.
        let bottom = Math.max(0.0, scroll) + Math.max(0.0, height) + 2 * .cell.y
        let last   = ref .bands[.bandAt(bottom)]
        let lines  = cast(u64, Math.ceil(Math.max(0.0, bottom - last.lines) / .cell.y))
        return {first: first, end: Math.max(first, Math.min(last.first + lines * .columns, last.end))}
    }

    // Returns the band whose label is pinned at the top of a page scrolled to `scroll`, and where
    // the label ends in the viewport: the one that follows pushes it out. Zero when nothing is.
    mtd const pinned(scroll: f32)->struct {band: u64, bottom: f32}
    {
        if not .headingHeight
        {
            return {band: 0, bottom: 0}
        }

        let band   = .bandAt(scroll)
        var bottom = .headingHeight
        if band + 1 < .bands.count
        {
            bottom = Math.min(bottom, .bands[band + 1].top - Math.max(scroll, 0))
        }

        return {band: band, bottom: bottom}
    }

    // Returns the row over `row` in its column, in the band before when `row` opens its own, or
    // the first row when nothing stands higher.
    mtd const above(row: u64)->u64
    {
        let index = .bandOf(row)
        let band  = ref .bands[index]
        let at    = row - band.first
        if at >= .columns
        {
            return row - .columns
        }

        if index == 0
        {
            return 0
        }

        let before = ref .bands[index - 1]
        let line   = (before.end - before.first - 1) / .columns
        return Math.min(before.first + line * .columns + at, before.end - 1)
    }

    // Returns the row under `row` in its column, the last one of a shorter line, or `U64.Max`
    // when `row` stands in the last line.
    mtd const below(row: u64)->u64
    {
        let index  = .bandOf(row)
        let band   = ref .bands[index]
        let column = (row - band.first) % .columns
        let next   = row - column + .columns
        if next < band.end
        {
            return Math.min(next + column, band.end - 1)
        }

        if index + 1 >= .bands.count
        {
            return Swag.U64.Max
        }

        let after = ref .bands[index + 1]
        return Math.min(after.first + column, after.end - 1)
    }
}
