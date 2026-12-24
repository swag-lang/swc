#global internal
#global namespace Viewers.Table

using Core, Gui

// What the reader asked of the rows, and the view index that answers it.
//
// The filters and the sort keys on the panel are the wanted ones: the chips name them at once. The
// lines on screen follow when the index is ready, which takes a worker when the table is too large
// to be held decoded.
impl Panel
{
    // Most filters in force together.
    const FilterLimit = 32_u64

    // Returns the number of lines shown.
    mtd const lineCount()->u64 => .indexed ? .order.count : .document.rowCount()

    // Returns the source row under the keyboard, or `Swag.U64.Max`.
    mtd const focusedRow()->u64
    {
        return .list.focusIndex < .lineCount() ? .documentRow(.list.focusIndex) : Swag.U64.Max
    }

    mtd const kindOf(column: u32)->ColumnKind => column < .kinds.count ? .kinds[column] : .Text

    mtd rowQuery()->RowQuery
    {
        var result: #returntype
        result.filters = .filters
        result.kinds   = .kinds
        if .sortColumn < .document.columns.count
        {
            result.sorts.add({.sortColumn, .descending})
            result.sorts.add(.thenBy.toSlice())
        }

        result.sumColumn = .sumColumn()
        return result
    }

    // Brings the lines in step with the wanted filters and sort keys. While the file is still being
    // indexed the request waits for its last record.
    mtd requestOrder()
    {
        .describeStrip()
        if .load.isPending()
        {
            .refreshDetails()
            return
        }

        if .orderLoad.isPending()
        {
            .orderStale = true
            .orderLoad.task.cancel()
            return
        }

        .orderStale = false
        .orderQuery = .rowQuery()
        if not .document.isIndexed()
        {
            var answer:  RowOrder
            var failure: Swag.Error
            catch { answer = try .document.orderRows(ref .orderQuery) } into failure
            .settleOrder(#move answer, Viewer.FailureDiagnostic.fromError(failure.value()))
            return
        }

        if .orderLoad.retiring
        {
            return
        }

        // The worker reads its own copy, whose decoded pages never meet the ones on screen.
        .orderSource = .document
        let view = me
        .orderLoad.start(func|view|()->RowOrder fail => try view.orderSource.orderRows(ref view.orderQuery), me)
        .refreshDetails()
    }

    mtd finishOrder()
    {
        let cancelled = .orderLoad.task.isCancelled()
        var answer: RowOrder
        let failure   = .orderLoad.finishDiagnostic(ref answer)
        .orderSource = {}
        if .orderStale
        {
            .requestOrder()
        }
        else if not cancelled
        {
            .settleOrder(#move answer, failure)
        }
    }

    // Shows the answer, or returns to the filters and keys of the lines on screen when there is none.
    private mtd settleOrder(answer: #move RowOrder, failure: Viewer.FailureDiagnostic)
    {
        if failure.kind == .None and answer.sourceError.isEmpty()
        {
            .installOrder(#move answer)
            return
        }

        if not answer.sourceError.isEmpty()
        {
            .document.failSource(answer.sourceError)
        }

        .filters = .appliedQuery.filters
        .thenBy.clear()
        .sortColumn = Swag.U32.Max
        for sort, rank in .appliedQuery.sorts
        {
            if rank
            {
                .thenBy.add(deref sort)
            }
            else
            {
                .sortColumn = sort.column
                .descending = sort.descending
            }
        }

        // Without this the readout would ask for the same sum again.
        .footSum       = {}
        .footSumColumn = .sumColumn()
        .describeStrip()
        .refreshDetails()
        if failure.kind != .None
        {
            Toast.create(me).show(failure.text(), tone: .Failure)
        }
    }

    private mtd installOrder(answer: #move RowOrder)
    {
        // The keyboard stays on the row it was on, wherever the order moves it.
        let focused  = .focusedRow()
        let filtered = .appliedQuery.filters.count != 0 or .orderQuery.filters.count != 0

        .appliedQuery  = .orderQuery
        .indexed       = answer.indexed
        .order         = #move answer.rows
        .footSumColumn = answer.sumColumn
        if answer.sumColumn < .kinds.count
        {
            .footSum = groupThousands(answer.sum, .kinds[answer.sumColumn] == .Decimal)
        }

        .rowLines.clear()
        if .indexed
        {
            .rowLines.resize(.document.rowCount())
            for ref line in .rowLines
            {
                deref line = Swag.U32.Max
            }

            for row, line in .order
            {
                .rowLines[row] = cast(u32, line)
            }
        }

        .markSort()
        .resetRowWindow()
        .list.unselectAll()
        .list.setEmptyText(filtered ? texts().ui_NoRowMatches : "")
        .list.updateVirtualCount(cast(u32, .lineCount()))
        .applyLayout()
        .fitWidth()

        let line = focused < .document.rowCount() ? .lineOfRow(focused) : Swag.U32.Max
        if line != Swag.U32.Max
        {
            .list.setFocusedIndex(line)
        }
        else
        {
            .list.clearFocusedLine()
        }

        .list.invalidate()
        .requestVisibleRows()
        .refreshDetails()

        // A search reads the lines in their order, so a new order starts a running one over.
        if filtered or .searchRunning
        {
            .services.searchChanged(me)
        }
    }

    // Marks the heading the lines are sorted on first.
    mtd markSort()
    {
        let slot = .appliedQuery.sorts.isEmpty() ? Swag.U32.Max : .slotOf(.appliedQuery.sorts[0].column)
        if slot == Swag.U32.Max
        {
            .list.header.clearSortIndicator()
            return
        }

        .list.header.setSortIndicator(slot, .appliedQuery.sorts[0].descending ? .Descending : .Ascending)
    }

    // Orders the rows by `column`, ascending first and descending when the same column is chosen
    // again. Quantities compare as numbers and words in natural order; empty cells stay last
    // either way, and equal cells keep the order of the file.
    mtd sortBy(column: u32)
    {
        if column < .document.columns.count
        {
            .applySort(column, .sortColumn == column and not .descending)
        }
    }

    // Sorts on `column` first. Turning the same key over keeps the keys that follow it.
    mtd applySort(column: u32, descending: bool)
    {
        if .sortColumn != column
        {
            .thenBy.clear()
        }

        .sortColumn = column
        .descending = descending
        .requestOrder()
    }

    // Orders the rows the keys in force leave equal by `column`, or turns that key over.
    mtd addSort(column: u32, descending: bool)
        where ends .thenBy
    {
        if .sortColumn >= .document.columns.count or .sortColumn == column
        {
            .sortColumn = column
            .descending = descending
        }
        else
        {
            var known = false
            for ref sort in .thenBy where sort.column == column
            {
                sort.descending = descending
                known = true
            }

            if not known
            {
                .thenBy.add({column, descending})
            }
        }

        .requestOrder()
    }

    // Drops one key. The key after the first one takes its place.
    mtd removeSort(column: u32)
    {
        if .sortColumn == column
        {
            .sortColumn = Swag.U32.Max
            if not .thenBy.isEmpty()
            {
                .sortColumn = .thenBy[0].column
                .descending = .thenBy[0].descending
                .thenBy.removeAtOrdered(0)
            }

            .requestOrder()
            return
        }

        for sort, index in .thenBy where sort.column == column
        {
            .thenBy.removeAtOrdered(index)
            .requestOrder()
            return
        }
    }

    // Returns to the order of the file.
    mtd clearSort()
    {
        if .sortColumn != Swag.U32.Max
        {
            .thenBy.clear()
            .sortColumn = Swag.U32.Max
            .requestOrder()
        }
    }

    // Keeps the rows whose cell in `column` answers `text`, on top of the filters in force.
    // Reports whether `text` reads as a filter for that column.
    mtd addFilter(column: u32, text: string)->bool
        where ends .filters
    {
        if column >= .document.columns.count
        {
            return false
        }

        let {valid, filter} = parseColumnFilter(column, text, .kindOf(column))
        if not valid
        {
            return false
        }

        for known in .filters where known.same(ref filter)
        {
            return true
        }

        if .filters.count == FilterLimit
        {
            return false
        }

        .filters.add(filter)
        .requestOrder()
        return true
    }

    mtd removeFilter(index: u64)
        where ends .filters
    {
        if index < .filters.count
        {
            .filters.removeAtOrdered(index)
            .requestOrder()
        }
    }

    mtd clearFilters()
        where ends .filters
    {
        if not .filters.isEmpty()
        {
            .filters.clear()
            .requestOrder()
        }
    }

    // Names what is in force on the chips over the table.
    mtd describeStrip()
    {
        let strings = texts()
        var entries: Array!{ViewStripEntry}
        for filter, index in .filters where filter.column < .document.columns.count
        {
            with var entry: ViewStripEntry
            {
                .label   = filter.label(cellLabel(me.document.columns[filter.column]))
                .toolTip = Format.toString("% · %", .label, appStrings().explore_ClearFilter)
                .command = "scope.table.removeFilter"
                .arguments.add(Format.toString("index: %", index + 1))
            }

            entries.add(#move entry)
        }

        for sort in .thenBy where sort.column < .document.columns.count
        {
            with var entry: ViewStripEntry
            {
                .label   = Format.toString(strings.ui_ThenBy, cellLabel(me.document.columns[sort.column]), sort.descending ? "↓" : "↑")
                .toolTip = strings.ui_RemoveSort
                .command = "scope.table.removeSort"
                .arguments.add(Format.toString("column: %", sort.column + 1))
            }

            entries.add(#move entry)
        }

        let hidden = .layout.hiddenCount()
        if hidden
        {
            with var entry: ViewStripEntry
            {
                .label   = countText(hidden, strings.ui_HiddenColumn, strings.ui_HiddenColumns)
                .toolTip = strings.ui_ShowAllColumns
                .command = "scope.table.showAllColumns"
            }

            entries.add(#move entry)
        }

        .strip.setEntries(#move entries)
        if .built
        {
            .fitWidth()
        }
    }
}
