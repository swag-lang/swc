#global internal
#global namespace Viewers.Xlsx

using Core

private struct MergeMatches
{
    sheet: *const Sheet
    query: MergedCells
}

impl MergeMatches
{
    #[Macro]
    mtd opVisit!{ptr: bool}(stmt: #code(item, index: u64))
    {
        let mergeSheet = .sheet
        let mergeQuery = .query
        var mergeIndex = mergeSheet.nextMerge(mergeQuery, 0)
        while mergeIndex < mergeSheet.merges.count
        {
            let index = mergeIndex
            let item  = ref mergeSheet.merges[index]
            mergeIndex = mergeSheet.nextMerge(mergeQuery, index + 1)
            #inject(stmt, item = item, index = index)
        }
    }
}

private func intersectsMerge(range, query: *const MergedCells)->bool
{
    return range.first.row <= query.last.row and
           range.last.row >= query.first.row and
           range.first.column <= query.last.column and
           range.last.column >= query.first.column
}

impl Sheet
{
    mtd indexMerges() fail
        where ends .mergeLastRows
    {
        if .merges.isEmpty()
        {
            return
        }

        .merges.sort(func(a, b) => a.first.row == b.first.row ? a.first.column <=> b.first.column : a.first.row <=> b.first.row)

        // In first-row order, only the most recent end in each column can overlap the next merge.
        var columnEnds: Array!{u32}
        columnEnds.resize(.columns.count)
        for range in .merges
        {
            for column in range.first.column until range.last.column + 1
            {
                if columnEnds[column] > range.first.row
                {
                    fail Errors.InvalidFormatError{texts().err_Invalid}
                }

                columnEnds[column] = range.last.row + 1
            }
        }

        .mergeLastRows.resize(.merges.count)
        discard .indexMergeRows(0, .merges.count)
    }

    // The midpoint represents the whole subtree. An off-screen subtree can be skipped even
    // when an earlier merge spans many rows.
    private mtd indexMergeRows(first, end: u64)->u32
    {
        if first == end
        {
            return 0
        }

        let middle = (first + end) / 2
        let last   = Math.max(.merges[middle].last.row, .indexMergeRows(first, middle), .indexMergeRows(middle + 1, end))
        .mergeLastRows[middle] = last
        return last
    }

    private mtd const findMerge(query: *const MergedCells, minimum, first, end: u64)->u64
    {
        if first == end or end <= minimum or .merges[first].first.row > query.last.row
        {
            return .merges.count
        }

        let middle = (first + end) / 2
        if .mergeLastRows[middle] < query.first.row
        {
            return .merges.count
        }

        let left = .findMerge(query, minimum, first, middle)
        if left < .merges.count
        {
            return left
        }

        if middle >= minimum and intersectsMerge(ref .merges[middle], query)
        {
            return middle
        }

        return .findMerge(query, minimum, middle + 1, end)
    }

    mtd const nextMerge(query: MergedCells, first: u64)->u64
    {
        if not .mergeLastRows.isEmpty()
        {
            return .findMerge(ref query, first, 0, .merges.count)
        }

        // A sheet without an index is searched in order.
        for index in first until .merges.count where intersectsMerge(ref .merges[index], ref query)
        {
            return index
        }

        return .merges.count
    }

    mtd const intersectingMerges(query: MergedCells)->MergeMatches => {me, query}
}
