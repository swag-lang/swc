#global internal
#global namespace Viewers.Table

using Core, Gui

// Bounds the work done on the UI thread when a reader opens one column's report.
struct FrequencyLimits
{
    rows:   u64 = 100_000
    bytes:  u64 = 2 * 1024 * 1024
    values: u64 = 2_048
}

// A value and its first source row. The value borrows the current document's decoded bytes.
struct FrequencyValue
{
    text:     string
    count:    u64
    firstRow: u64
}

struct ColumnFrequencies
{
    values:        Array!{FrequencyValue}
    analyzedRows:  u64
    tooManyValues: bool
}

impl Document
{
    // Counts exact decoded values across a bounded prefix in source order. Missing and empty
    // cells share a value. A high-cardinality column yields no ranking: omitted keys may have
    // more occurrences than any of the retained keys.
    mtd const columnFrequencies(column: u64, limits: FrequencyLimits = {})->ColumnFrequencies
    {
        var result: #returntype
        if column >= .columns.count
        {
            return result
        }

        var lookup: HashTable!{string, u64}
        var remaining = limits.bytes
        for index in Math.min(.rows.count, limits.rows)
        {
            let text = .cell(.rows[index], column)
            if text.count > remaining
            {
                break
            }

            remaining -= text.count
            result.analyzedRows += 1
            if let entry = lookup.tryFind(text)
            {
                result.values[entry.value].count += 1
                continue
            }

            if result.values.count >= limits.values
            {
                result.values.clear()
                result.tooManyValues = true
                return result
            }

            lookup.add(text, result.values.count)
            result.values.add({text, 1, index})
        }

        result.values.sort(func(a, b)->s32
        {
            let count = b.count <=> a.count
            return count != 0 ? count : a.firstRow <=> b.firstRow
        })
        return result
    }
}

impl Panel
{
    mtd showFrequencySheet()
    {
        if .load.isPending() or not .document.rows.count
        {
            return
        }

        let sheet = OptionSheet.View.create(me, func|view = me|(page) { view.describeFrequencyColumns(page) }, owner: me)
        let rect  = .surfaceRect()
        sheet.doModal(Math.Point{rect.horzCenter(), rect.y}, autoDestroy: true)
    }

    mtd describeFrequencyColumns(page: *OptionSheet.Page)
    {
        page.addHeading(texts().ui_ColumnFrequencies)
        for name, column in .document.columns
        {
            page.addLink(frequencyLabel(name.toString()), "", func|view = me, column|(report)
            {
                view.describeFrequencies(report, column)
            })
        }
    }

    mtd describeFrequencies(page: *OptionSheet.Page, column: u64)
    {
        let strings = texts()
        let limits: FrequencyLimits
        let counts  = .document.columnFrequencies(column, limits)
        let scanned = groupThousands(cast(f64, counts.analyzedRows), false)
        let total   = groupThousands(cast(f64, .document.rows.count), false)
        page.addHeading(Format.toString(strings.ui_FrequencyScope, scanned, total))
        if counts.tooManyValues
        {
            let limit = groupThousands(cast(f64, limits.values), false)
            page.addHeading(Format.toString(strings.ui_FrequencyTooMany, limit))
            return
        }

        const DisplayLimit = 100_u64
        let values = groupThousands(cast(f64, counts.values.count), false)
        page.addHeading(Format.toString(strings.ui_FrequencyDistinct, values))
        if counts.values.count > DisplayLimit
        {
            page.addHeading(Format.toString(strings.ui_FrequencyDisplayed, DisplayLimit))
        }

        for index in Math.min(counts.values.count, DisplayLimit)
        {
            let value   = counts.values[index]
            let count   = groupThousands(cast(f64, value.count), false)
            let portion = groupThousands(100.0 * cast(f64, value.count) / cast(f64, counts.analyzedRows), true)
            let detail  = Format.toString(strings.ui_FrequencyCountShare, count, portion, "%")
            let label   = value.text.count ? frequencyLabel(value.text) : String.from(strings.ui_FrequencyEmpty)
            let line    = .lineOfRow(value.firstRow)
            page.addChoice(label,
                           .list.focusIndex == line,
                           func|view = me, row = value.firstRow|()
                           {
                               if row < view.document.rows.count
                               {
                                   let position = view.lineOfRow(row) + 1
                                   view.sendCommandEvent("scope.table.goToRow", [Format.toString("--position=%", position).toString()])
                               }
                           },
                           detail: detail)
        }
    }
}

// Makes a multiline cell visible on a single chooser row, without changing its counted value.
private func frequencyLabel(value: string)->String
{
    let range  = cellPreviewRange(value)
    var result = String.from(value[range.start until range.end])
    result.replace("\n", "↵")
    if range.end < value.count
    {
        result += "…"
    }

    return result
}
