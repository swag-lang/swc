#global internal
#global namespace Viewers.Table

using Core

// One key of the row order, from the most significant to the least.
struct ColumnSort
{
    column:     u32
    descending: bool
}

// The rows a reader asked for: which ones, in what order, and the column their foot adds up.
struct RowQuery
{
    filters:   Array!{ColumnFilter}
    sorts:     Array!{ColumnSort}
    kinds:     Array!{ColumnKind}
    sumColumn: u64 = Swag.U64.Max
}

impl RowQuery
{
    mtd const isEmpty()->bool => .filters.isEmpty() and .sorts.isEmpty()
}

// The answer to a [[RowQuery]]. `rows` holds the source row of each line, unless the table stands
// in file order without a filter.
struct RowOrder
{
    rows:        Array!{u32}
    indexed:     bool
    sum:         ColumnTotal
    sumColumn:   u64 = Swag.U64.Max
    sourceError: String     // Why the source could not be read to its end; empty when it was.
}

// What one row is ordered by under one key. An unranked cell is empty, or is not of the kind of
// its column, and comes last in both directions.
private struct SortCell
{
    ranked, numeric: bool
    wide:            bool     // An integer too large for `quantity` to hold: its digits decide.
    quantity:        f64
    text:            string
    start, count:    u64
}

private struct SortCells
{
    sorts: Array!{ColumnSort}
    cells: Array!{SortCell}     // One run of `sorts.count` cells for each kept row.
    bytes: Array!{u8}           // Text of the cells of an indexed table, whose pages do not stay decoded.
}

private impl SortCells
{
    mtd add(text: string, kind: ColumnKind, copyText: bool)
    {
        var cell = SortCell{ranked: text.count != 0, numeric: kind != .Text, text: text}
        if cell.ranked and cell.numeric
        {
            if kind == .Date
            {
                cell.ranked   = isDateCell(text)
                cell.quantity = cast(f64, dateKey(text))
            }
            else
            {
                cell.ranked = quantityOf(text, ref cell.quantity)
                cell.wide   = cell.ranked and Math.abs(cell.quantity) >= ExactLimit and isWholeText(text)
            }
        }

        if copyText
        {
            cell.text = ""
            if cell.ranked
            {
                cell.start = .bytes.count
                cell.count = text.count
                .bytes.add(cast([..] const u8, text))
            }
        }

        .cells.add(cell)
    }

    // Orders the kept rows `a` and `b`, numbered as they stand in the file. Equal rows keep that order.
    mtd const compare(a, b: u32)->s32
    {
        let width = .sorts.count
        for sort, key in .sorts
        {
            let order = .compareCells(.cells[a * width + key], .cells[b * width + key], sort.descending)
            if order != 0
            {
                return order
            }
        }

        return a <=> b
    }

    mtd const compareCells(a, b: SortCell, descending: bool)->s32
    {
        if a.ranked != b.ranked
        {
            return a.ranked ? -1 : 1
        }

        if not a.ranked
        {
            return 0
        }

        var order = a.numeric ? (a.quantity <=> b.quantity) : 0
        // Rounding to `f64` keeps the order of integers, so only a tie needs their digits.
        if order == 0 and (a.wide or b.wide)
        {
            order = a.wide == b.wide ? 0 : a.wide ? 1 : -1
            if order == 0
            {
                order = compareWholeMagnitudes(.textOf(a), .textOf(b))
                order = a.quantity < 0 ? -order : order
            }
        }

        if order == 0
        {
            order = Text.compareNames(.textOf(a), .textOf(b))
        }

        return descending ? -order : order
    }

    mtd const textOf(cell: SortCell)->[..] const u8
    {
        return cell.count ? .bytes.toSlice()[cell.start until cell.start + cell.count] : cast([..] const u8, cell.text)
    }
}

impl Document
{
    // Answers `query` with one pass over the records. A cancelled task gets an empty answer.
    //
    // An indexed table decodes one page at a time through its own cache: a worker reads a copy of
    // the document, never the one on screen.
    mtd const orderRows(query: *const RowQuery)->RowOrder fail
    {
        var result: #returntype
        result.indexed   = not query.isEmpty()
        result.sumColumn = query.sumColumn

        var matchers: Array!{FilterMatcher}
        for filter in query.filters
        {
            var matcher = try FilterMatcher.create(deref filter, query.kinds[filter.column])
            matchers.add(#move matcher)
        }

        var keys: SortCells
        keys.sorts = query.sorts
        for index in .rowCount()
        {
            if index % 1024 == 0 and Swag.isCancelled()
            {
                return {}
            }

            let row = .row(index)
            result.sourceError = .sourceError()
            if not result.sourceError.isEmpty()
            {
                return result
            }

            var kept = true
            for ref matcher in matchers where not try matcher.accepts(.cell(row, matcher.filter.column))
            {
                kept = false
                break
            }

            if not kept
            {
                continue
            }

            var quantity: f64
            if query.sumColumn < row.count and quantityOf(.cell(row, query.sumColumn), ref quantity)
            {
                result.sum.add(.cell(row, query.sumColumn), quantity)
            }

            if not result.indexed
            {
                continue
            }

            result.rows.add(cast(u32, index))
            for sort in query.sorts
            {
                keys.add(.cell(row, sort.column), query.kinds[sort.column], .isIndexed())
            }
        }

        if query.sorts.isEmpty() or Swag.isCancelled()
        {
            return result
        }

        // Sort the ranks of the kept rows, which find their keys, then name the rows they stand for.
        var ranks: Array!{u32}
        ranks.reserve(result.rows.count)
        for rank in result.rows.count
        {
            ranks.add(cast(u32, rank))
        }

        let ordering = ref keys
        ranks.sort(func|ordering|(a, b) => ordering.compare(a, b))
        for ref rank in ranks
        {
            deref rank = result.rows[deref rank]
        }

        result.rows = #move ranks
        return result
    }
}
