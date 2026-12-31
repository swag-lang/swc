#global internal

using Core, Gui

// How much of a listing the width of its cell has room for.
enum ExplorerDensity
{
    Narrow      // A strip: one column of names.
    Compact     // Part of a window: smaller tiles, and fewer columns.
    Full
}

// The order columns leave a listing too narrow for them, the least useful first. The location of
// a search result never does, and neither does the column the listing is ordered by.
private const LeavingColumns: [9] ExplorerColumn = [.Type, .Created, .Accessed, .Attributes, .Lines,
                                                    .Dimensions, .Duration, .Size, .Modified]

impl ExplorerDensity
{
    const CompactWidth = 360.0_f32
    const FullWidth    = 520.0_f32

    // Reads the density of a cell of `width`. A cell that is not laid out yet counts as a full one.
    func fromWidth(width: f32)->ExplorerDensity =>
        width <= 0 or width >= FullWidth ? .Full : (width >= CompactWidth ? .Compact : .Narrow)
}

impl Explorer
{
    // The least the name keeps while other columns stand beside it, and once it stands alone.
    const ComfortableNameWidth = 180.0_f32
    const LeastNameWidth       = 120.0_f32

    // Returns the tiles or the list the Auto mode shows in this cell.
    mtd autoLayout(tiles: bool)->ExplorerMode
    {
        let density = ExplorerDensity.fromWidth(.clientRect().width)
        if tiles
        {
            return density == .Full ? .Medium : .Small
        }

        return density == .Narrow ? .Names : .Details
    }

    // Follows the width of the cell when the reader left the mode to Auto. The files are read again
    // only when the width crosses a threshold, not at each step of a drag.
    mtd fitDensity()
    {
        let density = ExplorerDensity.fromWidth(.clientRect().width)
        if density == .density
        {
            return
        }

        .density = density
        if .modeChoice != .Auto or not .listingMatchesRequest or .showingPlaces()
        {
            return
        }

        let mode = .resolvedMode()
        if mode != .mode
        {
            .applyMode(mode, keepSelection: true)
        }
    }

    // Returns the width the reader gave the name column, whatever it was narrowed to since.
    mtd ownNameWidth()->f32
    {
        let width = .list.header.itemWidthForColumn(0)
        return width == .narrowedNameWidth ? .columnWidths[0] : width
    }

    // Returns the chosen columns that stand in the page beside the name, at the widths they have.
    // A name as wide as it starts may narrow first; a width the reader gave it is kept whole.
    mtd columnsInRoom()->Array!{u32}
    {
        var result = .columns.shown(located: .search.active)
        let room   = .list.listView.paddedClientRect().width
        if .mode != .Details or room <= 0
        {
            return result
        }

        let separator = .themeMetrics().header_Separator
        let own       = .columnWidths[0]
        var needed    = (own == explorerColumnWidth(.Name) ? ComfortableNameWidth : own) + separator +
                        .list.header.padding.x
        for column in result where column != 0
        {
            needed += .columnWidths[column] + separator
        }

        // Columns fitted to the page fill it to a rounding.
        for leaving in LeavingColumns where needed > room + 1 and cast(u32, leaving) != .sortColumn
        {
            let column = cast(u32, leaving)
            if result.contains(column)
            {
                result.removeOrdered(column)
                needed -= .columnWidths[column] + separator
            }
        }

        return result
    }

    // Gives a name that is as wide as it starts what the other columns leave it, up to that width.
    mtd fitDetailName()
    {
        let header = .list.header
        let room   = .list.listView.paddedClientRect().width
        if .mode != .Details or room <= 0
        {
            return
        }

        .columnsRoom       = room
        .narrowedNameWidth = 0
        let own = .columnWidths[0]
        if own != explorerColumnWidth(.Name)
        {
            return
        }

        let left  = room - (header.contentWidth() - header.itemWidthAt(0))
        let width = Math.min(own, Math.max(left, LeastNameWidth))
        header.setItemWidth(0, width)
        .narrowedNameWidth = width < own ? header.itemWidthAt(0) : 0
    }

    // Fits the columns to a page whose width changed. A separator the reader drags changes no
    // width of the page, so it is never moved back under the pointer.
    mtd fitDetailColumns()
        where ends any Header.items
    {
        let room = .list.listView.paddedClientRect().width
        if .mode != .Details or .grid.rows or room <= 0 or room == .columnsRoom or .list.header.isResizing()
        {
            return
        }

        .buildColumns()
        .updateSortIndicators()
    }

    // Fits the columns again although the page did not move: the mode or the order did.
    mtd refitDetailColumns()
        where ends any Header.items
    {
        .columnsRoom = 0
        .fitDetailColumns()
    }
}
