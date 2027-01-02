#global internal
#global namespace Viewers.Table

using Core, Gui

// Where the current cell moves from the one the readout names.
enum CellDirection
{
    Left
    Right
    Up
    Down
}

struct CellMove
{
    #[CommandLine.ArgParams(help: "Side of the current cell to move to.")]
    direction: CellDirection
}

const MoveCellCommand = "scope.table.moveCell"

// A place in a table as a reader types it: `12`, `12:3`, `12:price` or `:price`.
//
// The row counts from one, either over the lines shown or over the records of the file: the command
// that receives the address says which. The column is always the one of the file, so a moved column
// keeps its number.
struct CellAddress
{
    row:    u64     // One-based row, or zero when the address only names a column.
    column: u32 = Swag.U32.Max     // Column of the file, or none.
}

impl Document
{
    // Reads `text` as an address, and reports whether it is one. A column answers to its number or
    // to its heading, whatever its case.
    mtd const addressOf(text: string)->struct {valid: bool, address: CellAddress}
    {
        var address: CellAddress
        let typed = Latin1.trim(text)
        var split = 0_u64
        while split < typed.count and typed[split] != ':'
        {
            split += 1
        }

        if split
        {
            address.row = ordinalOf(typed[until split])
            if not address.row
            {
                return {false, {}}
            }
        }

        if split == typed.count
        {
            return {address.row != 0, address}
        }

        let name = Latin1.trim(typed[split + 1 to])
        address.column = .columnNamed(name)
        return {address.column != Swag.U32.Max, address}
    }

    // Finds the column a reader names: by its heading first, so that a year used as a heading is
    // reachable, then by its number.
    private mtd const columnNamed(name: string)->u32
    {
        if not name.count
        {
            return Swag.U32.Max
        }

        for heading, index in .columns where Utf8.compare(heading.toString(), name, .Latin1NoCase) == 0
        {
            return cast(u32, index)
        }

        let number = ordinalOf(name)
        return number and number <= .columns.count ? cast(u32, number - 1) : Swag.U32.Max
    }
}

// Reads a plain decimal number from one, or returns zero for any other text.
private func ordinalOf(text: string)->u64
{
    for c in text where not Latin1.isDigit(c)
    {
        return 0
    }

    return catch StrConv.toU64(text) orelse 0
}

impl Panel
{
    // Answers a typed address in the lens. A sorted or filtered table answers a row number twice,
    // each row naming the space it counts in; any other text lists the headings that hold it.
    mtd describeAddresses(entries: *Viewer.LensEntries)
    {
        let query = Latin1.trim(entries.query.toString())
        if not query.count
        {
            return
        }

        let {valid, address} = .document.addressOf(query)
        if not valid
        {
            .describeHeadings(entries, query)
            return
        }

        if not address.row
        {
            .addHeadingEntry(entries, address.column)
            return
        }

        let strings = texts()
        if address.row <= .lineCount()
        {
            .addRowEntry(entries, "scope.table.goToRow", strings.ui_GoToRow, address, query)
        }

        if .indexed and address.row <= .document.rowCount()
        {
            let hidden = .lineOfRow(address.row - 1) == Swag.U32.Max
            let title  = hidden ? strings.ui_SourceRowHidden : strings.ui_GoToSourceRow
            .addRowEntry(entries, "scope.table.goToSourceRow", title, address, query, disabled: hidden)
        }
    }

    private mtd addRowEntry(entries: *Viewer.LensEntries, id: WndId, title: string, address: CellAddress, query: string, disabled = false)
    {
        var words = Format.toString(title, address.row)
        if address.column != Swag.U32.Max
        {
            words = Format.toString("% · %", words, .document.columns[address.column])
        }

        let entry = entries.addOptionInvocation(id, "position", query, words, .GoTo, disabled: disabled)
        if entry
        {
            entry.lead = Format.toString("%", address.row)
        }
    }

    private mtd describeHeadings(entries: *Viewer.LensEntries, query: string)
    {
        const HeadingLimit = 24_u64
        var matcher = catch Text.NameMatcher.create(query)
        {
            return
        }
        var added: u64
        for name, column in .document.columns where matcher.isMatch(name.toString())
        {
            .addHeadingEntry(entries, cast(u32, column))
            added += 1
            if added == HeadingLimit
            {
                break
            }
        }
    }

    private mtd addHeadingEntry(entries: *Viewer.LensEntries, column: u32)
    {
        // The title does not have to spell a query such as `:3`: the address was already resolved.
        let title  = Format.toString(texts().ui_GoToColumn, cellLabel(.document.columns[column]))
        let option = Format.toString("column: %", column + 1)
        entries.addInvocation("scope.table.goToColumn", [option.toString()], title, .GoTo, answered: true)
    }

    // Goes to the row and the column of a typed address, its row counted in the space of `source`.
    mtd goToAddress(text: string, source: bool)
    {
        let {valid, address} = .document.addressOf(text)
        if not valid
        {
            return
        }

        if address.row
        {
            let limit = source ? .document.rowCount() : .lineCount()
            if address.row > limit
            {
                return
            }

            let line = source ? .lineOfRow(address.row - 1) : cast(u32, address.row - 1)
            if line == Swag.U32.Max
            {
                return
            }

            .revealLine(line)
        }

        .revealColumn(address.column)
    }

    // Moves the current cell one step. Left and Right follow the columns as shown, Up and Down the
    // lines, and the cell stops at the edges of the table.
    mtd moveCell(direction: CellDirection)
    {
        var column = .slotOf(.currentColumn) != Swag.U32.Max ? .currentColumn : .firstShownColumn()
        switch direction
        {
        case .Left, .Right:
            var previous = Swag.U32.Max
            var passed   = false
            for shown in .slots where shown != RowNumberSlot
            {
                if direction == .Right and passed
                {
                    column = shown
                    break
                }

                if shown == column
                {
                    if direction == .Left and previous != Swag.U32.Max
                    {
                        column = previous
                        break
                    }

                    passed = true
                }

                previous = shown
            }

        case .Up:
            if .list.focusIndex != 0 and .list.focusIndex < .lineCount()
            {
                .revealLine(.list.focusIndex - 1)
            }

        case .Down:
            .revealLine(.list.focusIndex < .lineCount() ? .list.focusIndex + 1 : 0)
        }

        .revealColumn(column)
    }

    // Moves the current cell to the column under a press on the lines. The list moves the row itself.
    mtd pressCell(surfacePos: Math.Point)
    {
        let view  = .list.listView
        let local = view.surfaceToLocal(surfacePos)
        if local.x < 0 or local.y < 0 or local.x >= view.clientRect().width or local.y >= view.clientRect().height
        {
            return
        }

        let slot = .list.header.columnAt(surfacePos)
        if slot < .slots.count and .slots[slot] != RowNumberSlot
        {
            .sendCommand!{ColumnOptions}("scope.table.goToColumn", {column: cast(u64, .slots[slot]) + 1})
        }
    }

    // Makes `column` the one the readout names, brings it into view, and shows it when it is hidden.
    mtd revealColumn(column: u32)
    {
        if column >= .document.columns.count
        {
            return
        }

        if .layout.setShown(column, true)
        {
            .presentColumns()
        }

        .currentColumn = column
        let header = .list.header
        let slot   = .slotOf(column)
        if not header.isColumnFrozen(slot)
        {
            // Scroll by what the column lacks on either side, keeping its heading when it is wider.
            let left   = header.itemViewPositionForColumn(slot)
            let edge   = header.frozenExtent()
            let excess = left + header.itemWidthForColumn(slot) - header.clientRect().width
            let delta  = left < edge ? left - edge : Math.clamp(excess, 0, left - edge)
            let scroll = .list.scrollWnd.scrollPosition()
            .list.scrollWnd.setScrollPos(scroll.x + delta, scroll.y)
        }

        .list.invalidate()
        .refreshDetails()
    }
}
