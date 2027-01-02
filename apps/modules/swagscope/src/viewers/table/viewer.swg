#global internal
#global namespace Viewers.Table

using Core, Core.Errors, Pixel, Gui

// Describes the delimited-text table viewer to the host.
func viewerPlugin()->Viewer.Plugin
{
    with var result: #returntype
    {
        .key          = "table"
        .staticName   = "Table"
        .resolveName  = func()->string => texts().ui_Name
        .attach       = ref registerTexts
        .iconAtlas    = viewerIcons()
        .iconIndex    = cast(s32, ViewerIcons.Table)
        .create       = ref createViewer
        .thumbnail    = ref loadThumbnail
        .textual      = true
        .smokeFixture = "csv/sample.csv"
        .addSelectors(".csv;.tsv;.tab")
    }

    return result
}

// Draws a small sample of the parsed rows without reading the rest of a large table.
func loadThumbnail(fileName: string, maxSide: u32)->Image fail => try renderThumbnail(fileName, maxSide)

func renderThumbnail(fileName: string, maxSide: u32, colors: maybe *const Gui.ThemeColors = null)->Image fail
{
    const SourceLimit = 16 * 1024_u64
    const MaxColumns  = 5_u64
    const MaxRows     = 5_u64
    const Margin      = 8.0

    let width  = cast(s32, Math.max(Math.min(maxSide, 256_u32), 64_u32))
    let height = Math.max(width * 3 / 4, 64)
    var canvas = try ImageCanvas.create(width, height)
    let ground = colors ? colors.view_Bk : Color.fromRgb(248, 249, 250)
    let header = colors ? colors.edit_Bk : Color.fromRgb(232, 235, 238)
    let rule   = colors ? colors.edit_Border : Color.fromRgb(224, 227, 230)
    let ink    = colors ? colors.text : Color.fromRgb(45, 52, 59)
    canvas.clear(ground)

    var stream = catch File.openReadLive(fileName) { return {} }
    let sample = catch stream.readUtf8Chunk(SourceLimit) { return {} }
    let model  = catch parseDocument(sample.toString(), detectDelimiter(fileName, sample.toString())) { return {} }
    if model.columns.isEmpty()
    {
        return try canvas.toImage()
    }

    let columns     = Math.min(model.columns.count, MaxColumns)
    let shownRows   = Math.min(model.rowCount(), MaxRows)
    let left        = Margin
    let top         = Margin
    let tableWidth  = cast(f32, width) - Margin * 2
    let rowHeight   = cast(f32, height - cast(s32, Margin * 2)) / cast(f32, shownRows + 1)
    let columnWidth = tableWidth / cast(f32, columns)
    let painter     = ref canvas.painter
    painter.fillRect({left, top, tableWidth, rowHeight}, header)

    let face = try Gui.embeddedTypeFace(false, .Regular)
    let font = painter.renderer().fontCache().createFont(face, 10, .Bitmap)
    for rowIndex in 0 to shownRows
    {
        let header = rowIndex == 0
        let y      = top + cast(f32, rowIndex) * rowHeight
        if rowIndex > 0 and rowIndex % 2 == 0
        {
            painter.fillRect({left, y, tableWidth, rowHeight}, ground)
        }

        for column in columns
        {
            var value = model.columns[column].toString()
            if not header
            {
                value = model.cell(model.row(rowIndex - 1), column)
            }

            var text:   RichString = String.from(value)
            var format: RichStringFormat
            format.font.regular  = font
            format.palette       = [ink, ink, ink, ink]
            format.minLineHeight = format.font.regular.height
            format.maxLines      = 1
            format.flags         = .Clip
            painter.drawRichString({left + cast(f32, column) * columnWidth + 3,
                                    y + 2,
                                    Math.max(columnWidth - 6, 1),
                                    Math.max(rowHeight - 4, 1)},
                                   ref text,
                                   format)
            painter.fillRect({left + cast(f32, column + 1) * columnWidth - 1, y, 1, rowHeight},
                             rule)
        }

        painter.fillRect({left, y + rowHeight - 1, tableWidth, 1}, rule)
    }

    return try canvas.toImage()
}

private
{
    func inputLimit()->u64 => Hardware.memoryShare(512 * 1024 * 1024_u64)
    func indexLimit()->u64 => Hardware.memoryShare(1024 * 1024 * 1024_u64)
    const PageRows          = 2_048_u64
    const ColumnLimit       = 256_u64

    func readSize()->u64 => Hardware.memoryShare(256 * 1024_u64, 1024)
    func progressiveSize()->u64 => Hardware.memoryShare(32 * 1024 * 1024_u64, 1024)
    func indexPublishBytes()->u64 => Hardware.memoryShare(2 * 1024 * 1024_u64, 1024)
}

const ColumnMinWidth = 96.0
const ColumnMaxWidth = 320.0
const CellWidth      = 8.0

// Heading that numbers the rows of the file rather than standing for one of its columns.
const RowNumberSlot = Swag.U32.Max

func cellPreviewBytes()->u64 => Hardware.memoryShare(1024_u64, 16 * 1024)

// First is a cell index in a decoded table and a source record number in an indexed table.
struct Row
{
    first, count: u64
}

private struct Cell
{
    start, count: u64
}

private struct RecordPage
{
    first, start, end: u64
    skipLf: bool     // The previous page ended with a record's CR, before an optional LF.
}

private struct RecordCache
{
    page:  u64 = Swag.U64.Max
    data:  Document
    error: String
}

private struct ColumnSample
{
    longest: u64
    numeric, textual, decimal: bool
    dates:   bool = true
    sum:     ColumnTotal
}

private impl ColumnSample
{
    mtd read(value: string, sum = false)
    {
        .longest = Math.max(.longest, value.count)
        if not value.count
        {
            return
        }

        .dates = .dates and isDateCell(value)
        if not isNumericCell(value)
        {
            .textual = true
            return
        }

        .numeric = true
        .decimal = .decimal or
                   Utf8.contains(value, ".") or
                   (Utf8.contains(value, ",") and not isThousands(value))
        if sum
        {
            var quantity: f64
            if quantityOf(value, ref quantity)
            {
                .sum.add(value, quantity)
            }
        }
    }

    mtd const kind()->ColumnKind
    {
        if .dates and (.numeric or .textual)
        {
            return .Date
        }

        if .numeric and not .textual
        {
            return .decimal ? .Decimal : .Integer
        }

        return .Text
    }
}

private const LayoutRows = 128_u64

// Small tables own their decoded cells. Large tables retain source ranges and decode one page at a time.
struct Document
{
    columns:             Array!{String}
    delimiter:           u8
    generatedColumns:    Array!{u32}
    firstRecordIsHeader: bool

    private
    {
        rows:             Array!{Row}
        firstRecord:      Row
        cells:            Array!{Cell}
        bytes:            Array!{u8}
        source:           String
        version:          File.Version
        pages:            Array!{RecordPage}
        records:          u64
        cache:            maybe *RecordCache
        headings:         Array!{String}
        headerLayout:     Array!{ColumnSample}
        dataLayout:       Array!{ColumnSample}
        openingSumColumn: u64 = Swag.U64.Max
        openingSum:       ColumnTotal
    }
}

impl Document
{
    mtd opPostCopy()
    {
        if .cache
        {
            .cache = Memory.new!{RecordCache}()
        }
    }

    mtd opDrop()
    {
        if .cache
        {
            Memory.delete(.cache)
        }
    }

    mtd const rowCount()->u64 => .cache ? .records - cast(u64, .firstRecordIsHeader) : .rows.count

    mtd const row(index: u64)->Row
    {
        if not .cache
        {
            return .rows[index]
        }

        let record  = index + cast(u64, .firstRecordIsHeader)
        let current = .recordData(record)
        return {record, current.row.count}
    }

    // The returned text borrows the current decoded page. Read it before visiting a different page.
    mtd const cell(row: Row, column: u64)->string
    {
        if column >= row.count
        {
            return ""
        }

        if .cache
        {
            let current = .recordData(row.first)
            return current.data ? current.data.decodedCell(current.row, column) : ""
        }

        return .decodedCell(row, column)
    }

    private mtd const decodedCell(row: Row, column: u64)->string
    {
        if column >= row.count
        {
            return ""
        }

        let cell = .cells[row.first + column]
        return cell.count ? Swag.makeString(.bytes.storage() + cell.start, cell.count) : ""
    }

    private mtd const pageOf(record: u64)->u64
    {
        let cache   = unwrap .cache
        let current = cache.page
        if current < .pages.count and
           record >= .pages[current].first and
           (current + 1 == .pages.count or record < .pages[current + 1].first)
        {
            return current
        }

        var first = 0_u64
        var end   = .pages.count
        while first + 1 < end
        {
            let middle = first + (end - first) / 2
            if record < .pages[middle].first
            {
                end = middle
            }
            else
            {
                first = middle
            }
        }

        return first
    }

    private mtd const recordData(record: u64)->struct {data: maybe *const Document, row: Row}
    {
        let cache = unwrap .cache
        if cache.error.count
        {
            return {null, Row{}}
        }

        let index = .pageOf(record)
        if index != cache.page
        {
            cache.page = index
            cache.data = {}
            catch { cache.data = try readRecordPage(.source, .version, .delimiter, .pages[index]) } as failure
            {
                cache.error = Viewer.failureText(failure)
            }
        }

        let local = record - .pages[index].first
        if local < cache.data.rows.count
        {
            return {ref cache.data, cache.data.rows[local]}
        }

        return {null, Row{}}
    }

    // Reports whether the records are read from the file as they are needed.
    mtd const isIndexed()->bool => .cache != null

    // Returns how many bytes the records take in the file, or decoded when they are all held.
    mtd const sourceBytes()->u64 => .cache and not .pages.isEmpty() ? .pages[.pages.count - 1].end : .bytes.count

    // Reports whether the sum of `column` was collected while the file was indexed.
    mtd const hasOpeningSum(column: u64)->bool => .firstRecordIsHeader and .openingSumColumn == column

    // Stops reading a source a worker found unreadable.
    mtd failSource(reason: string)
    {
        if .cache
        {
            .cache.error = reason
        }
    }

    mtd const sourceError()->string => .cache ? .cache.error.toString() : ""

    // Turns the first row into the column names, as wide as the widest row, and names each column
    // the header leaves empty. False when the rows are wider than `ColumnLimit`.
    mtd promoteHeader()->bool
    {
        if .rows.isEmpty()
        {
            return true
        }

        let count = .widestRecord()
        if count > ColumnLimit
        {
            return false
        }

        .firstRecord = .row(0)
        .columns.resize(count)
        discard .setFirstRecordAsHeader(true)
        return true
    }

    private mtd const widestRecord()->u64
    {
        var widest = 0_u64
        for row in .rows
        {
            widest = Math.max(widest, row.count)
        }

        return widest
    }

    // Reuses the decoded first row as headings or as data without reparsing the source.
    mtd setFirstRecordAsHeader(enabled: bool)->bool
        where ends .generatedColumns
        where ends .rows
    {
        if .columns.isEmpty() or enabled == .firstRecordIsHeader
        {
            return false
        }

        .firstRecordIsHeader = enabled
        if not .cache
        {
            if enabled
            {
                .rows.removeAtOrdered(0)
            }
            else
            {
                .rows.insertAt(0, .firstRecord)
            }
        }

        .generatedColumns.clear()
        for index in .columns.count
        {
            .setColumnName(index)
        }

        return true
    }

    private mtd setColumnName(index: u64)
    {
        var heading = ""
        if .firstRecordIsHeader
        {
            if not .cache
            {
                heading = .cell(.firstRecord, index)
            }
            else if index < .headings.count
            {
                heading = .headings[index].toString()
            }
        }

        if heading.count
        {
            .columns[index] = heading
        }
        else
        {
            .columns[index] = Format.toString(texts().ui_Column, index + 1)
            .generatedColumns.add(cast(u32, index))
        }
    }

    // Infers layout from the same opening sample for the reader and its worker.
    mtd const columnLayout(index: u64)->struct {kind: ColumnKind, longest: u64}
    {
        var stats: ColumnSample
        if .cache
        {
            let layout = .firstRecordIsHeader ? .headerLayout.toSlice() : .dataLayout.toSlice()
            if index < layout.count
            {
                stats = layout[index]
            }
        }
        else
        {
            for line in Math.min(.rowCount(), LayoutRows)
            {
                stats.read(.cell(.row(line), index))
            }
        }

        return {stats.kind(), Math.max(stats.longest, .columns[index].length)}
    }

    mtd const displaySum(column: u64)->ColumnTotal
    {
        if .hasOpeningSum(column)
        {
            return .openingSum
        }

        return .sumValues(column)
    }

    private mtd const sumValues(column: u64)->ColumnTotal
    {
        var total: ColumnTotal
        for index in .rowCount()
        {
            if index % 1024 == 0 and Swag.isCancelled()
            {
                break
            }

            let row = .row(index)
            if .sourceError().count
            {
                break
            }

            var value: f64
            if column < row.count and quantityOf(.cell(row, column), ref value)
            {
                total.add(.cell(row, column), value)
            }
        }

        return total
    }

    // Collect the first displayed summary during indexing, while each page is still decoded.
    private mtd readOpeningPage(decoded: *const Document)
    {
        if not .records
        {
            let row = decoded.rows[0]
            for column in row.count
            {
                .headings.add(String.from(decoded.cell(row, column)))
            }
        }

        for row, index in decoded.rows
        {
            let record = .records + index
            if record < LayoutRows
            {
                .dataLayout.growResize(Math.max(.dataLayout.count, row.count))
                for column in row.count
                {
                    .dataLayout[column].read(decoded.cell(deref row, column))
                }
            }

            if record and record <= LayoutRows
            {
                .headerLayout.growResize(Math.max(.headerLayout.count, row.count))
                for column in row.count
                {
                    .headerLayout[column].read(decoded.cell(deref row, column), sum: true)
                }

                if record == LayoutRows
                {
                    .selectOpeningSum()
                }
            }
            else if record > LayoutRows
            {
                var quantity: f64
                if .openingSumColumn < row.count and quantityOf(decoded.cell(deref row, .openingSumColumn), ref quantity)
                {
                    .openingSum.add(decoded.cell(deref row, .openingSumColumn), quantity)
                }
            }
        }
    }

    private mtd selectOpeningSum()
    {
        for stats, column in .headerLayout
        {
            let kind = stats.kind()
            if kind == .Integer or kind == .Decimal
            {
                .openingSumColumn = column
                .openingSum       = stats.sum
                return
            }
        }
    }

    mtd finishCell(start, end: u64)
        where ends .cells => .cells.add({start, end - start})
    mtd finishRow(first: u64)
        where ends .rows => .rows.add({first, .cells.count - first})
}

private struct TablePreviewReadyEvent
{
    using base: Event
    document:   Document
}

impl IEvent for TablePreviewReadyEvent {}

// Appends completed source ranges. A queued batch contains no decoded records.
private struct TableIndexReadyEvent
{
    using base:                Event
    firstPage, records, width: u64
    delimiter:                 u8
    version:                   File.Version
    pages:                     Array!{RecordPage}
    headings:                  Array!{String}
    headerLayout, dataLayout:  Array!{ColumnSample}
}

impl IEvent for TableIndexReadyEvent {}

private func loadDocument(fileName: string,
                          publishPreview: func||(preview: *Document),
                          publishIndex: func||(batch: *TableIndexReadyEvent))->Document fail
{
    var stream = try File.openRead(fileName)
    let size   = try stream.size()
    if size > inputLimit()
    {
        fail UnsupportedFormatError{Errors.mkString(texts().err_TooLarge)}
    }

    let indexed = size > progressiveSize()
    let version = indexed ? try stream.version() : File.Version{}
    let sample  = try stream.readUtf8Chunk(readSize())
    let skip    = Text.hasBom(cast([..] const u8, sample.toString()), .Utf8) ? Text.bomLength(.Utf8) : 0
    let prefix  = sample.toString()[skip to]
    var document: Document
    var width   = 0_u64
    var parser:   Parser
    parser.document.delimiter = detectDelimiter(fileName, prefix)
    parser.sourceOffset       = skip
    parser.pageStart          = skip
    try parser.consume(prefix)

    // Expose complete records from the first read while the rest is indexed.
    let previewRecords = parser.document.rows.count
    if indexed and previewRecords >= 2 and not Swag.isCancelled()
    {
        var preview = parser.document
        preview.cells.resize(parser.firstCell)
        preview.bytes.resize(parser.cellStart)
        discard preview.promoteHeader()
        publishPreview(ref preview)
    }

    if indexed
    {
        document.source    = fileName
        document.version   = version
        document.delimiter = parser.document.delimiter
        parser.publishPage = func|ref document, ref width|(page: RecordPage, decoded: *const Document)
        {
            document.readOpeningPage(decoded)
            document.pages.add(page)
            document.records += decoded.rows.count
            width = Math.max(width, decoded.widestRecord())
        }
    }

    var inputBytes     = sample.length
    var publishedPages = 0_u64
    var publishedEnd   = 0_u64
    var publishedAt    = Time.monotonicMilliseconds()
    while not Swag.isCancelled()
    {
        let chunk = try stream.readUtf8Chunk(readSize())
        if chunk.isEmpty()
        {
            if not indexed
            {
                return try parser.finish()
            }

            try parser.finishRecords()
            parser.flushPage(parser.sourceOffset, false)
            if not document.version.sameVersion(try stream.version())
            {
                fail InvalidFormatError{Errors.mkString(texts().err_SourceChanged)}
            }

            if document.records
            {
                document.cache = Memory.new!{RecordCache}()
                document.columns.resize(width)
                discard document.setFirstRecordAsHeader(true)
                if document.records <= LayoutRows
                {
                    document.selectOpeningSum()
                }
            }

            return #move document
        }

        inputBytes += chunk.length
        if inputBytes > inputLimit()
        {
            fail UnsupportedFormatError{Errors.mkString(texts().err_TooLarge)}
        }

        try parser.consume(chunk.toString())
        if document.records < Math.max(previewRecords, 2) or
           document.pages.count <= publishedPages or
           Swag.isCancelled()
        {
            continue
        }

        let end = document.pages[document.pages.count - 1].end
        let now = Time.monotonicMilliseconds()
        if publishedPages and end - publishedEnd < indexPublishBytes() and now - publishedAt < 100
        {
            continue
        }

        let batch = Event.create!{TableIndexReadyEvent}()
        batch.firstPage = publishedPages
        batch.records   = document.records
        batch.width     = width
        batch.delimiter = document.delimiter
        batch.version   = document.version
        if not publishedPages
        {
            batch.headings = document.headings
        }

        batch.headerLayout = document.headerLayout
        batch.dataLayout   = document.dataLayout
        batch.pages.add(document.pages.toSlice()[publishedPages to])
        publishedPages = document.pages.count
        publishedEnd   = end
        publishedAt    = now
        publishIndex(batch)
    }

    return {}
}

private func checkRecordVersion(stream: *const File.FileStream, version: File.Version) fail
{
    if not version.sameVersion(try stream.version())
    {
        fail InvalidFormatError{Errors.mkString(texts().err_SourceChanged)}
    }
}

private func readRecordRange(stream: *File.FileStream, delimiter: u8, page: RecordPage)->Document fail
{
    try stream.seek(.Begin, page.start)
    var parser: Parser
    parser.document.delimiter = delimiter
    parser.skipLf = page.skipLf
    parser.completedRecords   = page.first
    var buffer: Array!{u8}
    buffer.resize(Math.min(readSize(), page.end - page.start))
    var offset = page.start
    while offset < page.end
    {
        if Swag.isCancelled()
        {
            return {}
        }

        let count = Math.min(buffer.count, page.end - offset)
        let bytes = buffer.toSlice()[until count]
        if not try stream.readExact(bytes)
        {
            fail InvalidFormatError{Errors.mkString(texts().err_SourceChanged)}
        }

        try parser.consume(Swag.makeString(bytes.buffer, count))
        offset += count
    }

    try parser.finishRecords()
    return #move parser.document
}

private func readRecordPage(fileName: string, version: File.Version, delimiter: u8, page: RecordPage)->Document fail
{
    var stream = try File.open(fileName, .Open, .Read, .ReadWrite | .Delete)
    try checkRecordVersion(ref stream, version)
    let decoded = try readRecordRange(ref stream, delimiter, page)
    try checkRecordVersion(ref stream, version)
    return #move decoded
}

// Bounds the text handed to the single-line rich-text renderer. A table keeps the complete cell
// for search, but shaping a megabyte-long CSV field merely to paint its first few glyphs makes
// every virtual-row repaint linear in the hidden tail.
func cellPreviewRange(value: string, focus = Swag.U64.Max)->struct { start, end: u64 }
{
    var result: #returntype
    result.end = value.count
    let previewBytes = cellPreviewBytes()
    if result.end <= previewBytes
    {
        return result
    }

    if focus != Swag.U64.Max and focus < result.end and focus > previewBytes / 3
    {
        result.start = focus - previewBytes / 3
    }

    while result.start and (value[result.start] & 0xC0) == 0x80
    {
        result.start -= 1
    }

    result.end = Math.min(result.start + previewBytes, value.count)
    while result.end < value.count and (value[result.end] & 0xC0) == 0x80
    {
        result.end -= 1
    }

    return result
}

private enum FieldState
{
    Unquoted
    Quoted
    ClosingQuote
    ClosedQuote
}

// Carries a record across UTF-8 chunks. An escaped quote and a CRLF can straddle two reads.
private struct Parser
{
    document:         Document
    firstCell:        u64
    cellStart:        u64
    written:          u64
    field:            FieldState
    skipLf:           bool
    touched:          bool
    orphanQuote:      bool
    completedRecords: u64
    sourceOffset:     u64
    pageStart:        u64
    pageSkipLf:       bool
    publishPage:      maybe func||(RecordPage, *const Document)
}

private impl Parser
{
    mtd finishCell() fail
    {
        if .document.cells.count - .firstCell == ColumnLimit
        {
            fail UnsupportedFormatError{Errors.mkString(texts().err_TooManyColumns)}
        }

        .document.finishCell(.cellStart, .written)
        .cellStart = .written
    }

    mtd finishRow(end: u64)
    {
        .document.finishRow(.firstCell)
        .firstCell        = .document.cells.count
        .completedRecords += 1
        if .publishPage and (end - .pageStart >= readSize() or .document.rows.count >= PageRows)
        {
            .flushPage(end, .skipLf)
        }
    }

    mtd flushPage(end: u64, skipLf: bool)
    {
        if .document.rows.isEmpty()
        {
            return
        }

        let publish = unwrap .publishPage
        publish({.completedRecords - .document.rows.count, .pageStart, end, .pageSkipLf}, ref .document)
        .pageStart  = end
        .pageSkipLf = skipLf
        .document.rows.clear()
        .document.cells.clear()
        .firstCell, .cellStart, .written = 0
    }

    mtd consume(text: string) fail
    {
        // Decoding never writes more bytes than this chunk supplies.
        .document.bytes.resize(.written + text.count)
        let delimiter = .document.delimiter
        for index in text.count
        {
            let value = text[index]
            .orphanQuote = false
            if .skipLf
            {
                .skipLf = false
                if value == '\n'
                {
                    continue
                }
            }

            if .field == .ClosingQuote
            {
                if value == '"'
                {
                    .document.bytes[.written] = '"'
                    .written += 1
                    .field   = .Quoted
                    continue
                }

                .field = .ClosedQuote
            }

            if .field == .Quoted
            {
                if value == '"'
                {
                    .field = .ClosingQuote
                }
                else
                {
                    .skipLf  = value == '\r'
                    .document.bytes[.written] = .skipLf ? '\n'_u8 : value
                    .written += 1
                }

                continue
            }

            if value == delimiter
            {
                try .finishCell()
                .touched = true
                .field   = .Unquoted
                continue
            }

            if value == '\r' or value == '\n'
            {
                try .finishCell()
                .touched = false
                .field   = .Unquoted
                .skipLf  = value == '\r'
                .finishRow(.sourceOffset + index + 1)
                continue
            }

            if value == '"' and .written == .cellStart and .field == .Unquoted
            {
                .orphanQuote = not .touched and .completedRecords != 0
                .touched     = true
                .field       = .Quoted
                continue
            }

            if .field == .ClosedQuote and (value == ' ' or value == '\t')
            {
                continue
            }

            .document.bytes[.written] = value
            .written += 1
            .touched = true
            .field   = .Unquoted
        }

        .sourceOffset += text.count
        .document.bytes.resize(.written)
        if .publishPage and .written <= readSize() and .document.bytes.capacity > 4 * readSize()
        {
            var compact: Array!{u8}
            compact.add(.document.bytes.toSlice())
            .document.bytes = #move compact
        }

        let indexBytes = .document.rows.count * #sizeof(Row) + .document.cells.count * #sizeof(Cell)
        if indexBytes > indexLimit()
        {
            fail UnsupportedFormatError{Errors.mkString(texts().err_TooLarge)}
        }
    }

    mtd finishRecords() fail
    {
        if .field == .Quoted and not .orphanQuote
        {
            fail InvalidFormatError{Errors.mkString(texts().err_UnclosedQuote)}
        }

        // An orphan quote on its own final line is an incomplete record.
        if .touched and not .orphanQuote
        {
            try .finishCell()
            .finishRow(.sourceOffset)
        }
    }

    mtd finish()->Document fail
    {
        try .finishRecords()
        discard .document.promoteHeader()
        return #move .document
    }
}

// Parses RFC-4180 quoting and the line-ending forms commonly found in CSV and TSV files.
func parseDocument(text: string, delimiter: u8)->Document fail
{
    var parser: Parser
    parser.document.delimiter = delimiter
    try parser.consume(text)
    return try parser.finish()
}

// What one delimiter candidate makes of the opening records.
private struct DelimiterScore
{
    matching:    u64     // Records that hold the most frequent non-zero count.
    count:       u64     // That count.
    betweenOnly: bool    // Every occurrence stands between two digits, as a decimal comma does.
}

// Counts `delimiter` outside quotes in each of the first records of `text`, a sample bounded in bytes
// and records, and keeps the count that most records agree on.
private func delimiterScore(text: string, delimiter: u8)->DelimiterScore
{
    const SampleBytes   = 16 * 1024
    const SampleRecords = 8

    var counts:  [SampleRecords] u64
    var records: u64
    var current: u64
    var quoted, content: bool
    var result  = DelimiterScore{betweenOnly: true}
    var at      = 0_u64
    let end     = Math.min(text.count, SampleBytes)
    while at < end and records < SampleRecords
    {
        let value = text[at]
        if value == '"'
        {
            content = true
            if quoted and at + 1 < end and text[at + 1] == '"'
            {
                at += 2
            }
            else
            {
                quoted = not quoted
                at     += 1
            }

            continue
        }

        if not quoted and (value == '\r' or value == '\n')
        {
            // A blank line says nothing about the delimiter.
            if content
            {
                counts[records] = current
                records         += 1
            }

            current = 0
            content = false
            at      += value == '\r' and at + 1 < end and text[at + 1] == '\n' ? 2_u64 : 1_u64
            continue
        }

        content = true
        if not quoted and value == delimiter
        {
            current += 1
            if not at or at + 1 >= text.count or not Latin1.isDigit(text[at - 1]) or not Latin1.isDigit(text[at + 1])
            {
                result.betweenOnly = false
            }
        }

        at += 1
    }

    // The sample may cut its last record short: it counts only when it is the whole text or the only one.
    if content and records < SampleRecords and (end == text.count or not records)
    {
        counts[records] = current
        records         += 1
    }

    for index in records
    {
        let count = counts[index]
        if not count
        {
            continue
        }

        var matching: u64
        for other in records where counts[other] == count
        {
            matching += 1
        }

        if matching > result.matching or (matching == result.matching and count > result.count)
        {
            result.matching = matching
            result.count    = count
        }
    }

    return result
}

// Chooses the delimiter that splits the most opening records into the same number of fields. At
// equal agreement, a comma that only ever stands between digits yields to another delimiter, since
// it reads as a decimal comma; otherwise the larger count wins. A TSV extension remains unambiguous.
func detectDelimiter(fileName, text: string)->u8
{
    let extension = Path.lowercaseExtension(fileName)
    if extension == ".tsv" or extension == ".tab"
    {
        return '\t'
    }

    const Candidates: [3] u8 = [';'_u8, '\t'_u8, '|'_u8]
    var result = ','_u8
    var best   = delimiterScore(text, ',')
    for candidate in Candidates
    {
        let score = delimiterScore(text, candidate)
        if not score.matching or score.matching < best.matching
        {
            continue
        }

        let decimalCommas = result == ',' and best.matching and best.betweenOnly
        if score.matching > best.matching or decimalCommas or score.count > best.count
        {
            best   = score
            result = candidate
        }
    }

    return result
}

// The air between the table and the edges of the window, as the columns fit their content.

// What the values of one column add up to: how many cells are empty and, over those reading as
// quantities, their range and their sum.
struct ColumnProfile
{
    empty:        u64
    inconsistent: u64
    quantities:   u64
    minimum:      Quantity
    maximum:      Quantity
    sum:          ColumnTotal
}

// The most columns the information sheet profiles; a wider table names how many it leaves out.
const ProfiledColumnLimit = 48_u64

// Names the kind of values of a column, as its header writes it under its name.
func kindName(kind: ColumnKind)->string
{
    switch #complete kind
    {
    case .Text:    return texts().ui_KindText
    case .Integer: return texts().ui_KindInteger
    case .Decimal: return texts().ui_KindDecimal
    case .Date:    return texts().ui_KindDate
    }
}

// Reports whether commas before the decimal point group thousands in three-digit blocks.
func isThousands(text: string)->bool
{
    var decimalPoint = false
    for byte, at in text
    {
        if byte == '.'
        {
            decimalPoint = true
        }

        if byte != ','
        {
            continue
        }

        if decimalPoint
        {
            return false
        }

        var digits = 0_u64
        var next   = at + 1
        while next < text.count and Latin1.isDigit(text[next])
        {
            digits += 1
            next   += 1
        }

        if digits != 3
        {
            return false
        }
    }

    return true
}

// Writes `value` with its thousands grouped by a narrow space, rounded to two decimals when
// `decimal` and to a whole number otherwise.
func groupThousands(value: f64, decimal: bool)->String
{
    // Cents are rounded before the whole part is taken, so 1.999 reads 2.00 rather than 1.100. A
    // value that rounds to nothing has no sign: -0.001 reads 0.00, not -0.00.
    let cents    = cast(u64, Math.round(Math.abs(value) * 100))
    let whole    = decimal ? cents / 100 : cast(u64, Math.round(Math.abs(value)))
    let negative = value < 0 and (decimal ? cents : whole) != 0
    var result   = groupDigits(Format.toString("%", whole))
    if decimal
    {
        result += Format.toString(".%{02}", cents % 100)
    }

    return negative ? Format.toString("-%", result) : result
}

// Sets the thousands of a run of digits apart with a narrow space.
func groupDigits(digits: String)->String
{
    var result: String
    for byte, at in digits.toString()
    {
        if at and (digits.length - at) % 3 == 0
        {
            result += " "
        }

        result += cast(rune, byte)
    }

    return result
}

// Names the kind of delimited text that `delimiter` separates. Comma- and tab-separated text keep
// the format names every language uses; the other delimiters are described.
func delimiterKind(delimiter: u8)->string
{
    switch delimiter
    {
    case '\t': return "TSV"
    case ';':  return texts().ui_SemicolonKind
    case '|':  return texts().ui_PipeKind
    default:   return "CSV"
    }
}

// Reports whether `text` reads as a quantity: digits, with signs, separators, and a percent sign
// as the only other characters.
func isNumericCell(text: string)->bool
{
    var digits = false
    for byte in text
    {
        if byte >= '0' and byte <= '9'
        {
            digits = true
        }
        else if byte != '+' and byte != '-' and byte != '.' and byte != ',' and byte != '%' and byte != ' '
        {
            return false
        }
    }

    return digits
}

// Reads the quantity `text` spells into `result`, and reports whether it spells one. Spaces and a
// percent sign are dropped; a comma is a thousands separator beside a decimal point or before a
// group of three digits, and a decimal comma otherwise.
func quantityOf(text: string, result: *f64)->bool
{
    var hasDot, commas, digitsAfterComma: u64
    var dropped = false
    for byte in text
    {
        if byte == '.'
        {
            hasDot += 1
        }
        else if byte == ','
        {
            commas += 1
            digitsAfterComma = 0
        }
        else if byte >= '0' and byte <= '9'
        {
            digitsAfterComma += 1
        }
        else if byte == ' ' or byte == '%'
        {
            dropped = true
        }
    }

    // Sorting, summing and profiling read every cell of a column: a quantity written plainly is
    // read where it stands rather than copied first.
    if not commas and not dropped
    {
        let value = catch StrConv.toF64(text) { return false }
        deref result = value
        return true
    }

    let decimalComma = not hasDot and commas == 1 and digitsAfterComma != 3
    if commas and not decimalComma and not isThousands(text)
    {
        return false
    }

    var clean: String
    for byte in text
    {
        if byte == ' ' or byte == '%'
        {
            continue
        }

        if byte == ','
        {
            if decimalComma
            {
                clean += '.'
            }

            continue
        }

        clean += cast(rune, byte)
    }

    let value = catch StrConv.toF64(clean.toString()) { return false }
    deref result = value
    return true
}

func countText(count: u64, one, many: string)->String
{
    if count == 1
    {
        return one
    }

    return Format.toString(many, count)
}

// What the values of a column read as, written under its name.
enum ColumnKind
{
    Text
    Integer
    Decimal
    Date
}

// Reports whether `text` begins with a valid year-first date, optionally followed by a timestamp.
func isDateCell(text: string)->bool
{
    if text.count < 10
    {
        return false
    }

    if text[4] != '-' and text[4] != '/'
    {
        return false
    }

    if text[7] != text[4]
    {
        return false
    }

    for at in 4 where not Latin1.isDigit(text[at])
    {
        return false
    }

    if text.count > 10 and text[10] != 'T' and text[10] != ' '
    {
        return false
    }

    let month = cast(u32, (text[5] - '0') * 10 + (text[6] - '0'))
    let day   = cast(u32, (text[8] - '0') * 10 + (text[9] - '0'))
    var year: u32
    for at in 4
    {
        year = year * 10 + cast(u32, text[at] - '0')
    }

    for at in 5 until 7 where not Latin1.isDigit(text[at])
    {
        return false
    }

    for at in 8 until 10 where not Latin1.isDigit(text[at])
    {
        return false
    }

    var daysInMonth = 31_u32
    switch month
    {
    case 2: daysInMonth = year % 4 == 0 and (year % 100 != 0 or year % 400 == 0) ? 29 : 28
    case 4, 6, 9, 11: daysInMonth = 30
    }

    return month >= 1 and month <= 12 and day >= 1 and day <= daysInMonth
}

// Returns a sortable YYYYMMDD key for a valid year-first date or timestamp.
internal func dateKey(text: string)->u32
{
    if not isDateCell(text)
    {
        return Swag.U32.Max
    }

    var year: u32
    for at in 4
    {
        year = year * 10 + cast(u32, text[at] - '0')
    }

    let month = cast(u32, (text[5] - '0') * 10 + (text[6] - '0'))
    let day   = cast(u32, (text[8] - '0') * 10 + (text[9] - '0'))
    return year * 10_000 + month * 100 + day
}

private struct DisplayCell
{
    text:        string = ""
    start, size: u64
}

private func displayCell(value: string, focus = Swag.U64.Max)->DisplayCell
{
    let range = cellPreviewRange(value, focus)
    return {value[range.start until range.end], range.start, value.count}
}

private struct RowWindowRange
{
    generation, first, end: u64
}

private impl RowWindowRange
{
    mtd const has(line, generation: u64)->bool => .generation == generation and line >= .first and line < .end

    mtd const covers(other: RowWindowRange)->bool => .has(other.first, other.generation) and other.end <= .end
}

private struct RowWindowCell
{
    offset, count, start, size: u64
}

private struct RowWindow
{
    range: RowWindowRange
    rows:  Array!{Row}
    cells: Array!{RowWindowCell}
    bytes: Array!{u8}
}

private impl RowWindow
{
    mtd append(line: u64, decoded: *const Document, row: Row, matchColumn, matchOffset: u64)
    {
        .rows[line - .range.first] = {.cells.count, row.count}
        for column in row.count
        {
            let focus = column == matchColumn ? matchOffset : Swag.U64.Max
            let cell  = displayCell(decoded.cell(row, column), focus)
            .cells.add({.bytes.count, cell.text.count, cell.start, cell.size})
            .bytes.add(cast([..] const u8, cell.text))
        }
    }

    mtd const cell(line, column: u64)->DisplayCell
    {
        let row = .rows[line - .range.first]
        if column >= row.count
        {
            return {}
        }

        let cell = .cells[row.first + column]
        return {cell.count ? Swag.makeString(.bytes.storage() + cell.offset, cell.count) : "", cell.start, cell.size}
    }
}

private struct WindowRecord
{
    page:         RecordPage
    line, record: u64
}

private struct RowWindowRequest
{
    range:     RowWindowRange
    fileName:  String
    version:   File.Version
    delimiter: u8
    records:   Array!{WindowRecord}
    matchLine: u64 = Swag.U64.Max
    matchColumn, matchOffset: u64
}

// Group visible rows by source page. A sorted viewport can draw from many distant pages.
private func readRowWindow(request: *const RowWindowRequest)->RowWindow fail
{
    if Swag.isCancelled()
    {
        return {}
    }

    var stream = try File.open(request.fileName, .Open, .Read, .ReadWrite | .Delete)
    try checkRecordVersion(ref stream, request.version)
    var window: #returntype
    window.range = request.range
    window.rows.resize(request.range.end - request.range.first)
    var decoded: Document
    var pageStart = Swag.U64.Max
    for record in request.records
    {
        if Swag.isCancelled()
        {
            return {}
        }

        if record.page.start != pageStart
        {
            decoded   = {}
            decoded   = try readRecordRange(ref stream, request.delimiter, record.page)
            pageStart = record.page.start
        }

        let local = record.record - record.page.first
        if local >= decoded.rows.count
        {
            if Swag.isCancelled()
            {
                return {}
            }

            fail InvalidFormatError{Errors.mkString(texts().err_SourceChanged)}
        }

        let column = record.line == request.matchLine ? request.matchColumn : Swag.U64.Max
        window.append(record.line, ref decoded, decoded.rows[local], column, request.matchOffset)
    }

    try checkRecordVersion(ref stream, request.version)
    return #move window
}

// The table viewer: rows under each column's name and kind, quantities aligned on the right,
// and search matches highlighted in place. File and selection facts use the host's reading line.
#[Swag.ReflectPublic]
struct Panel
{
    using wnd: Wnd

    late list:  *ListCtrl
    late strip: *ViewStrip

    kinds:    Array!{ColumnKind}
    profiles: Array!{ColumnProfile}     // What each column holds, counted the first time the sheet asks.
    built:    bool     // Whether the parts exist: a resize reaches the panel while it is built.

    document: Document
    numeric:  Array!{bool}

    // The view index: which source rows are shown, and on which line. It answers `appliedQuery`.
    indexed:      bool            // Whether the lines differ from the rows of the file.
    order:        Array!{u32}     // Source row shown at each line, when indexed.
    rowLines:     Array!{u32}     // Line each source row is shown at, or `Swag.U32.Max` when filtered out.
    appliedQuery: RowQuery

    // What the reader wants, which the index follows.
    filters:     Array!{ColumnFilter}
    sortColumn:  u32 = Swag.U32.Max     // First sort key.
    descending:  bool
    thenBy:      Array!{ColumnSort}     // Keys that order the rows the first one leaves equal.
    orderLoad:   Viewer.BackgroundLoad!{RowOrder}
    orderQuery:  RowQuery     // The request being answered.
    orderSource: Document     // The worker's own reader of an indexed table.
    orderStale:  bool         // Whether the request changed since the worker started.

    // The columns presented. `slots` names the column of the file under each heading.
    layout:         ColumnLayout
    slots:          Array!{u32}
    rowNumbers:     bool     // Whether the first heading numbers the rows of the file.
    placingColumns: bool
    currentColumn:  u32 = Swag.U32.Max     // Column the readout names, once the reader went to one.

    exportLoad:    Viewer.BackgroundLoad!{u64}
    profileLoad:   Viewer.BackgroundLoad!{Array!{ColumnProfile}}
    profileQuery:  ProfileRequest
    profileSource: Document     // The worker's own reader of an indexed table.
    profileStale:  bool         // Whether the table changed since the worker started.
    profileFailed: bool
    exportRequest: ExportRequest

    searchRow:          u64 = Swag.U64.Max
    searchColumn:       u64
    searchOffset:       u64
    searchLength:       u64
    searchRunning:      bool     // Whether the last collection stopped before the last line.
    load:               Viewer.BackgroundLoad!{Document}
    windowLoad:         Viewer.BackgroundLoad!{RowWindow}
    window:             RowWindow
    windowRequest:      RowWindowRequest
    windowGeneration:   u64
    revealSearchBounds: bool
    services:           Viewer.HostServices
    failure:            Viewer.FailureDiagnostic

    // The sum the foot shows and the column it adds up. Moving the focus renames the row in the
    // foot but leaves the sum alone, so the column is added up again only when it changes.
    footSum:       String
    footSumColumn: u64 = Swag.U64.Max
}

private impl IWnd for Panel
{
    mtd impl onCommandEvent(evt: *CommandEvent)
    {
        evt.accepted = Utf8.startsWith(evt.id, "scope.table.") and
                       Viewer.executeCommand(func|view = me|(entries) { view.describeLens(entries) }, .theme(), evt)
    }

    mtd impl onResizeEvent(_: *ResizeEvent)
    {
        if .built
        {
            .fitWidth()
            .requestVisibleRows()
        }
    }

    mtd impl onNotifyEvent(evt: *NotifyEvent)
    {
        if evt.kind == .LanguageChanged and not .load.isPending() and .failure.kind == .None
        {
            .refreshColumnNames()
            .describeStrip()
            .refreshDetails()
        }

        .wnd.IWnd.onNotifyEvent(evt)
    }

    mtd impl onTaskEvent(evt: *TaskEvent)
    {
        if evt.task == ref .windowLoad.task
        {
            // The body has returned, but the notification can reach the GUI before the task settles.
            .windowLoad.task.waitSubmission(evt.submission)
            if evt.submission == .windowLoad.task.currentSubmission() and .windowLoad.claim(evt)
            {
                .finishRowWindow()
            }

            return
        }

        if evt.task == ref .orderLoad.task
        {
            .orderLoad.task.waitSubmission(evt.submission)
            if evt.submission == .orderLoad.task.currentSubmission() and .orderLoad.claim(evt)
            {
                .finishOrder()
            }

            return
        }

        if evt.task == ref .exportLoad.task
        {
            .exportLoad.task.waitSubmission(evt.submission)
            if evt.submission == .exportLoad.task.currentSubmission() and .exportLoad.claim(evt)
            {
                .finishExport()
            }

            return
        }

        if evt.task == ref .profileLoad.task
        {
            .profileLoad.task.waitSubmission(evt.submission)
            if evt.submission == .profileLoad.task.currentSubmission() and .profileLoad.claim(evt)
            {
                .finishProfiles()
            }

            return
        }

        if not .load.claim(evt)
        {
            evt.accepted = false
            return
        }

        var finished: Document
        .failure = .load.finishDiagnostic(ref finished)
        if .failure.kind != .None
        {
            .resetRowWindow()
            .services.failed(me, ref .failure)
            return
        }

        let focused  = .focusedRow()
        let header   = .document.columns.isEmpty() or .document.firstRecordIsHeader
        let keepRows = finished.cache != null and .list.isVirtual
        if keepRows and not .document.cache
        {
            .seedWindowFromPreview()
        }

        discard finished.setFirstRecordAsHeader(header)
        .document = #move finished
        if keepRows
        {
            .dropProfiles()
            .refreshColumns()
            .showIndexedRows()
            if not .rowQuery().isEmpty()
            {
                .requestOrder()
            }
        }
        else
        {
            .clearSearch()
            .rebuildColumns()
            .revealSourceRow(focused)
        }

        .services.informationChanged(me)
        .services.searchChanged(me)
        .services.loadingChanged(me)
    }

    mtd impl onKeyEvent(evt: *KeyEvent)
    {
        if evt.kind == .Pressed and evt.modifiers == .Control and evt.key == .C
        {
            .sendCommandEvent("scope.table.copyRows")
        }
        else
        {
            evt.accepted = false
        }
    }
}

private impl Panel
{
    mtd rebuildColumns()
    {
        .list.clear()
        .list.header.clearColumns()
        .slots.clear()
        .numeric.clear()
        .kinds.clear()
        .dropProfiles()
        .publishDocument()
        if not .rowQuery().isEmpty()
        {
            .requestOrder()
        }
    }

    mtd refreshColumnNames()
    {
        for index in .document.generatedColumns
        {
            .document.columns[index] = Format.toString(texts().ui_Column, index + 1)
            let slot = .slotOf(index)
            if slot != Swag.U32.Max
            {
                .list.header.itemForColumn(slot).name.set(.document.columns[index])
            }
        }

        .list.header.invalidate()
    }

    // Adds newly discovered columns and updates inferred kinds without resetting the headers.
    mtd refreshColumns()
    {
        .refreshColumnNames()
        .numeric.resize(.document.columns.count)
        .kinds.resize(.document.columns.count)
        for index in .document.columns.count
        {
            let kind = .document.columnLayout(index).kind
            .numeric[index] = kind == .Integer or kind == .Decimal
            .kinds[index]   = kind
        }

        .layout.resize(.document.columns.count)
        .presentColumns()
    }

    mtd publishDocument()
    {
        .resetRowWindow()
        .indexed = false
        .order.clear()
        .rowLines.clear()
        .appliedQuery = {}
        .refreshColumns()
        .footSumColumn = Swag.U64.Max
        .list.setVirtualCount(cast(u32, .document.rowCount()))
        .applyLayout()
        .fitWidth()

        .requestVisibleRows()
        .refreshDetails()
    }

    mtd showIndexedRows()
    {
        let count = cast(u32, .document.rowCount())
        if .list.isVirtual
        {
            .list.extendVirtualCount(count)
        }
        else
        {
            .list.setVirtualCount(count)
        }

        .applyLayout()
        .fitWidth()
        .requestVisibleRows()
        .refreshDetails()
    }

    mtd acceptIndex(batch: *TableIndexReadyEvent)
    {
        if batch.firstPage != .document.pages.count
        {
            return
        }

        let first           = not .document.cache
        let header          = .document.columns.isEmpty() or .document.firstRecordIsHeader
        let previousRecords = .document.records
        let previousWidth   = .document.columns.count
        if first
        {
            .seedWindowFromPreview()
            .document           = {}
            .document.source    = .load.fileName
            .document.version   = batch.version
            .document.delimiter = batch.delimiter
            .document.cache     = Memory.new!{RecordCache}()
            .document.headings  = #move batch.headings
        }

        .document.pages.add(batch.pages.toSlice())
        .document.records      = batch.records
        .document.headerLayout = #move batch.headerLayout
        .document.dataLayout   = #move batch.dataLayout
        if first
        {
            .document.firstRecordIsHeader = header
        }

        let addedFrom = .document.columns.count
        .document.columns.resize(batch.width)
        for index in addedFrom until batch.width
        {
            .document.setColumnName(index)
        }

        if first or previousRecords <= LayoutRows or batch.width > previousWidth
        {
            .refreshColumns()
        }

        .showIndexedRows()
        if first
        {
            .services.loadingChanged(me)
        }
    }

    // Rebuilds the projection and keeps the same focused source record when it is still data.
    internal mtd setFirstRecordAsHeader(enabled: bool)
    {
        let focused = .focusedRow()
        let record  = focused < .document.rowCount() ? focused + cast(u64, .document.firstRecordIsHeader) : Swag.U64.Max
        if not .document.setFirstRecordAsHeader(enabled)
        {
            return
        }

        .clearSearch()
        .rebuildColumns()

        let first = cast(u64, enabled)
        if record != Swag.U64.Max and record >= first
        {
            .revealSourceRow(record - first)
        }

        .services.informationChanged(me)
        .services.searchChanged(me)
    }

    // Keeps the table as wide as its columns, its hairlines ending with its last column. It starts
    // on the left edge of the pane, its first words held off it by the cell's own padding.
    mtd fitWidth()
    {
        if .list.header.items.isEmpty()
        {
            return
        }

        .strip.fit(Math.max(.clientRect().width, 0))
        .applyLayout()

        // The row viewport excludes the list frame, padding and any vertical scrollbar.
        // Measure those insets again if fitting the columns changes the scrollbar state.
        let room    = .clientRect().width - .padding.x - .padding.z - .list.margin.x
        let columns = .list.header.contentWidth()
        for _ in 2
        {
            let inset = .list.position.width - .list.listView.position.width
            let rest  = Math.max(room - columns - inset, 0)
            if .list.margin.z == rest
            {
                break
            }

            .list.margin.z = rest
            .applyLayout()
        }

        // Widening can retire the horizontal bar while it still has an offset.
        let scroll   = .list.scrollWnd
        let position = scroll.scrollPosition()
        let limit    = Math.max(columns - .list.listView.position.width, 0)
        if position.x > limit
        {
            scroll.setScrollPos(limit, position.y)
        }

        let x = scroll.scrollPosition().x
        if .list.header.scrollPos.x != x
        {
            .list.header.scrollPos.x = x
            .list.header.invalidate()
        }
    }

    // Returns the column whose values the foot sums: the one the table is sorted on when it holds
    // quantities, the first one holding them otherwise.
    mtd sumColumn()->u64
    {
        if .sortColumn < .numeric.count and .numeric[.sortColumn]
        {
            return .sortColumn
        }

        for numeric, column in .numeric where numeric and not .layout.hidden[column]
        {
            return column
        }

        return Swag.U64.Max
    }

    mtd sumText(column: u64)->String
    {
        return .document.displaySum(column).text(.kinds[column] == .Decimal)
    }

    // Returns the selected rows, or the focused one, as tab-separated text in the order on screen,
    // after the column names with `withNames`. A value holding a tab, a line break or a quote is
    // quoted, its quotes doubled, as spreadsheets read tab-separated text back.
    internal mtd selectionText(withNames = false)->String
    {
        // The columns are the ones shown. A short record keeps its own length in the file's order.
        let columns = .layout.shown()
        let natural = .layout.isNatural()
        var result: #returntype
        if withNames
        {
            for column, place in columns
            {
                if place
                {
                    result += "\t"
                }

                appendField(ref result, .document.columns[column], '\t')
            }

            result += "\n"
        }

        let anySelected = .list.selectedLineCount() != 0
        for line in .lineCount()
        {
            let selected = anySelected ? .list.isLineSelected(cast(u32, line)) : line == .list.focusIndex
            if not selected
            {
                continue
            }

            let row = .document.row(.documentRow(line))
            for column, place in columns where not natural or column < row.count
            {
                if place
                {
                    result += "\t"
                }

                appendField(ref result, .document.cell(row, column), '\t')
            }

            result += "\n"
        }

        return result
    }

    // Returns the document row shown at line `index`.
    internal mtd const documentRow(index: u64)->u64 => .indexed ? .order[index] : index

    // Returns the values of `column`, one per line in the order shown, an empty cell as an empty line.
    internal mtd columnText(column: u64)->String
    {
        var result: String
        for line in .lineCount()
        {
            if line
            {
                result += "\n"
            }

            result += .document.cell(.document.row(.documentRow(line)), column)
        }

        return result
    }

    // Returns the line document row `row` is shown at, or `Swag.U32.Max` when a filter leaves it out.
    internal mtd const lineOfRow(row: u64)->u32 => .indexed ? .rowLines[row] : cast(u32, row)

    mtd resetRowWindow()
    {
        .windowGeneration += 1
        .window = {}
        if .windowLoad.isPending()
        {
            .windowLoad.task.cancel()
        }
    }

    // Keep the already decoded opening rows visible during the first indexed read.
    mtd seedWindowFromPreview()
    {
        let first = .list.firstVisibleLineIndex()
        if first == Swag.U32.Max
        {
            return
        }

        let end = Math.min(cast(u64, .list.lastVisibleLineIndex()) + 1, .document.rowCount())
        .window.range = {.windowGeneration, first, end}
        .window.rows.resize(end - first)
        for line in cast(u64, first) until end
        {
            let column = line == .searchRow ? .searchColumn : Swag.U64.Max
            .window.append(line, ref .document, .document.row(line), column, .searchOffset)
        }
    }

    mtd requestVisibleRows()
    {
        if not .document.cache or
           not .list.isVirtual or
           .windowLoad.retiring or
           .failure.kind != .None or
           .document.sourceError().count
        {
            return
        }

        let first = .list.firstVisibleLineIndex()
        if first == Swag.U32.Max
        {
            return
        }

        let end    = Math.min(cast(u64, .list.lastVisibleLineIndex()) + 1, .lineCount())
        let wanted = RowWindowRange{.windowGeneration, first, end}
        if .windowLoad.isPending()
        {
            if not .windowRequest.range.covers(wanted)
            {
                .windowLoad.task.cancel()
            }

            return
        }

        if .window.range.covers(wanted)
        {
            return
        }

        // Fetch a few adjacent rows so ordinary wheel and keyboard movement often stays warm.
        const Overscan = 12_u64
        let start = Math.max(cast(u64, first), Overscan) - Overscan
        let limit = Math.min(end + Overscan, .lineCount())
        .windowRequest.range       = {.windowGeneration, start, limit}
        .windowRequest.fileName    = .document.source
        .windowRequest.version     = .document.version
        .windowRequest.delimiter   = .document.delimiter
        .windowRequest.matchLine   = .searchRow < .document.rowCount() ? cast(u64, .lineOfRow(.searchRow)) : Swag.U64.Max
        .windowRequest.matchColumn = .searchColumn
        .windowRequest.matchOffset = .searchOffset
        .windowRequest.records.clear()
        let header = cast(u64, .document.firstRecordIsHeader)
        for line in start until limit
        {
            let record = .documentRow(line) + header
            .windowRequest.records.add({.document.pages[.document.pageOf(record)], line, record})
        }

        .windowRequest.records.sort(func(a, b)->s32 => a.page.start <=> b.page.start)
        let view = me
        .windowLoad.start(func|view|()->RowWindow fail => try readRowWindow(ref view.windowRequest), me)
    }

    mtd finishRowWindow()
    {
        let cancelled = .windowLoad.task.isCancelled()
        var ready: RowWindow
        let failure   = .windowLoad.finishDiagnostic(ref ready)
        if not cancelled and .windowRequest.range.generation == .windowGeneration
        {
            if failure.kind != .None
            {
                .document.cache!.error = failure.text()
                .window = {}
            }
            else
            {
                .window = #move ready
            }

            .list.invalidate()
            .refreshDetails()
            .alignSearchMatch()
        }

        .requestVisibleRows()
    }

    mtd const visibleCell(line, column: u64)->DisplayCell
    {
        if .document.cache
        {
            if .window.range.has(line, .windowGeneration)
            {
                return .window.cell(line, column)
            }

            return {}
        }

        let rowIndex = .documentRow(line)
        let focus    = rowIndex == .searchRow and column == .searchColumn ? .searchOffset : Swag.U64.Max
        return displayCell(.document.cell(.document.row(rowIndex), column), focus)
    }

    // Reports structure, selected row and numeric summary together on the host's reading line.
    mtd refreshDetails()
    {
        let strings = texts()
        var rows    = countText(.document.rowCount(), strings.ui_Row, strings.ui_Rows)
        if .appliedQuery.filters.count
        {
            rows = Format.toString(strings.ui_RowsOf, .lineCount(), rows)
        }

        if .load.isPending()
        {
            rows = Format.toString(strings.ui_IndexingRows, rows)
        }
        else if .orderLoad.isPending()
        {
            rows = Format.toString(strings.ui_ArrangingRows, rows)
        }

        let columns = countText(.document.columns.count, strings.ui_OneColumn, strings.ui_Columns)
        var foot    = Format.toString("% · % · % · UTF-8", rows, columns, delimiterKind(.document.delimiter))
        if .list.focusIndex < .lineCount()
        {
            // The line counts what is shown. Its row in the file is named as soon as they can differ.
            foot = Format.toString("% · %", foot, Format.toString(strings.ui_RowAt, .list.focusIndex + 1))
            if .indexed
            {
                foot = Format.toString("% · %", foot, Format.toString(strings.ui_SourceRowAt, .focusedRow() + 1))
            }

            let named  = .slotOf(.currentColumn) != Swag.U32.Max
            let column = named ? .currentColumn : .firstShownColumn()
            let cell   = .visibleCell(.list.focusIndex, column).text
            if named
            {
                foot = Format.toString("% · % %", foot, .document.columns[column], cell)
            }
            else if cell.count
            {
                foot = Format.toString("% · %", foot, cell)
            }
        }

        if .exportLoad.isPending()
        {
            foot = Format.toString("% · %", foot, strings.ui_Exporting)
        }

        let column = .sumColumn()
        if not .document.sourceError().count and
           not .load.isPending() and
           not .orderLoad.isPending() and
           column < .document.columns.count
        {
            if .footSumColumn != column
            {
                // The index adds up the rows it keeps, and a large file is only read by a worker.
                if .appliedQuery.filters.count or (.document.isIndexed() and not .document.hasOpeningSum(column))
                {
                    .requestOrder()
                    return
                }

                .footSum       = .sumText(column)
                .footSumColumn = column
            }

            if not .document.sourceError().count
            {
                let sum = Format.toString("Σ % %", .document.columns[column].toString(), .footSum)
                foot = Format.toString("% · %", foot, sum)
            }
        }

        if let error = .document.sourceError() where error.count
        {
            foot = Format.toString("% · %", foot, error)
        }

        .services.showDetails(me, foot)
    }

    // Returns the column of the file under the first heading that stands for one.
    mtd const firstShownColumn()->u32
    {
        for column in .slots where column != RowNumberSlot
        {
            return column
        }

        return 0
    }

    internal mtd retire()->bool
    {
        let opening   = .load.retire()
        let rows      = .windowLoad.retire()
        let order     = .orderLoad.retire()
        let exporting = .exportLoad.retire()
        let profiling = .profileLoad.retire()
        return opening and rows and order and exporting and profiling
    }

    // The workers borrow requests the panel owns.
    mtd opDrop()
    {
        .windowLoad.task.cancel()
        .orderLoad.task.cancel()
        .exportLoad.task.cancel()
        .profileLoad.task.cancel()
        .windowLoad.task.wait()
        .orderLoad.task.wait()
        .exportLoad.task.wait()
        .profileLoad.task.wait()
    }

    // Fills list line `index` with previews of the row's cells. The cell holding the current search
    // hit is highlighted, with the match in bold and the preview window moved to show it.
    internal mtd fillLine(line: *ListLine, index: u32)
    {
        if index >= .lineCount()
        {
            return
        }

        if .document.cache and not .window.range.has(index, .windowGeneration)
        {
            .requestVisibleRows()
            return
        }

        let rowIndex = .documentRow(index)
        for column, slot in .slots
        {
            if column == RowNumberSlot
            {
                let number = line.setItem(cast(u32, slot), Format.toString("%", rowIndex + 1))
                number.horzAlign = .Right
                number.mono      = true
                number.colorFg   = .themeColors().faintText
                continue
            }

            let cell = .visibleCell(index, column)
            let item = line.setItem(cast(u32, slot), cell.text)
            // A filled line is reused: every override is set again.
            item.colorBk  = {}
            item.colorFg  = {}
            item.markCell = column == .currentColumn and index == .list.focusIndex
            if item.markCell
            {
                // A selected line already has the selection ground: the cell shows the page's there.
                item.colorBk = .list.isLineSelected(index) ? .themeColors().view_Bk : .themeColors().selection
            }

            if column < .numeric.count and .numeric[column]
            {
                item.horzAlign = .Right
                item.mono      = true
            }

            if rowIndex == .searchRow and column == .searchColumn
            {
                item.colorBk = .themeColors().edit_SelectedBk
                item.colorFg = .themeColors().label_Text
                if .searchLength and Viewer.isByteRangeInBounds(cell.size, .searchOffset, .searchLength)
                {
                    let markedStart = Math.max(.searchOffset, cell.start)
                    let markedEnd   = Math.min(.searchOffset + .searchLength, cell.start + cell.text.count)
                    if markedStart < markedEnd
                    {
                        // The cell is data, set literally; the match is its bold run.
                        with item.name
                        {
                            .clear()
                            if cell.start
                            {
                                .append("\u2026")
                            }

                            .append(cell.text[until markedStart - cell.start])
                            .append(cell.text[markedStart - cell.start until markedEnd - cell.start], {bold: true})
                            .append(cell.text[markedEnd - cell.start to])
                            if cell.start + cell.text.count < cell.size
                            {
                                .append("\u2026")
                            }
                        }
                    }
                }
            }
        }
    }

    // Builds the panel both table entry points share: a virtual multi-column list whose lines are
    // filled on demand from the document.
    func createBase(parent: *Wnd)->*Panel
    {
        registerTexts(parent.app())
        let result = Wnd.create!{Panel}(parent, "scope.table")
        result.backgroundStyle = .View
        result.padding         = Math.Vector4{0, 24, 0, 0}

        result.strip = ViewStrip.create(result)
        with result.list = ListCtrl.createMultiColumns(result)
        {
            .dockStyle = .Center
            .setSelectionMode(.Multi)
            .setFirstColumnIconMargin(false)
            .updateFlags(.HotTrack | .HorizontalLines | .Ellipsis)
            .header.form       = .Transparent
            .onFillVirtualLine = ref fillVirtualLine

            // The name of a column is the text ink in bold over its kind in faint mono.
            .header.style.setFont(result.theme().createDefaultFont(result.themeMetrics().defaultFontSize, .Bold), .Regular)
            .header.style.addStyleSheetColors("headerItem_Text $label_Text")
            .header.updateFlags(.Movable)
            .header.sigColumnClicked += func|result|(_, slot)
            {
                // Shift keeps the order in force and sorts what it leaves equal.
                let column = result.slots[slot]
                if result.list.header.clickModifiers.has(.Shift)
                {
                    result.sendCommand!{ColumnOptions}("scope.table.thenByColumn", {column: cast(u64, column) + 1, descending: result.isSortedUp(column)})
                    return
                }

                result.sendCommand!{Viewer.SortOptions}("scope.table.sortColumn", {column: cast(u64, column) + 1})
            }

            .header.sigColumnMoved += func|result|(_, slot, place)
            {
                if result.slots[slot] == RowNumberSlot
                {
                    return
                }

                let position = place + 1 - Math.min(place, result.rowNumbers ? 1_u32 : 0_u32)
                result.sendCommand!{ColumnOptions}("scope.table.moveColumn", {column: cast(u64, result.slots[slot]) + 1, position: position})
            }

            .header.sigColumnRightClicked += func|result|(_, slot)
            {
                if result.slots[slot] != RowNumberSlot
                {
                    result.sendCommand!{ColumnOptions}("scope.table.columnOptions", {column: cast(u64, result.slots[slot]) + 1})
                }
            }

            .header.sigLayoutChanged += func|result|(_)
            {
                result.keepColumnWidths()
            }

            // Left and Right have no branch to walk here: they move the current cell.
            .sigKeyPressed += func|result|(_, key)
            {
                if key.modifiers == .None and (key.key == .Left or key.key == .Right)
                {
                    key.accepted = true
                    result.sendCommand!{CellMove}(MoveCellCommand, {direction: key.key == .Left ? CellDirection.Left : CellDirection.Right})
                }
            }

            .sigRightClicked += func|result|(_, position)
            {
                let at = result.list.listView.localToSurface(position)
                result.openColumnSheet(result.list.header.columnAt(at), at, result.focusedRow())
            }

            .sigSelectionChanged += func|result|(_)
            {
                result.refreshDetails()
            }

            .scrollWnd.sigScrollPositionChanged += func|result|(_, previous, current)
            {
                if previous.y != current.y
                {
                    result.requestVisibleRows()
                }
            }
        }

        result.hookOnChildEvent = func|result|(_, event)->bool
        {
            if event is MouseEvent as mouse
            {
                if mouse.kind == .Pressed and mouse.button == .Left
                {
                    result.pressCell(mouse.surfacePos)
                }
            }

            return false
        }

        result.built = true
        result.applyLayout()
        return result
    }
}

// These operations let another format supply an already parsed table while preserving the same
// virtual rows, matching, and highlighted result behavior as CSV and TSV files.
impl Panel
{
    // Collects every match at once.
    mtd collectMatches(text: string, options: Viewer.SearchOptions, result: *Array!{Viewer.SearchMatch})
        where ends result
    {
        var line: u64
        while not .collectNextMatches(text, options, ref line, result) {}
    }

    // Collects the matches of the lines from `line`, for as many as one turn of the interface
    // thread may read, and moves `line` past them. Reports whether the last line was read.
    mtd collectNextMatches(text: string, options: Viewer.SearchOptions, line: *u64, result: *Array!{Viewer.SearchMatch})->bool
        where ends result
    {
        const CellsPerPass = 32 * 1024_u64
        const BytesPerPass = 512 * 1024_u64

        .searchRunning = false
        var matcher = catch Viewer.createNameMatcher(text, options) { return true }
        let count   = .lineCount()
        var cells: u64
        var bytes: u64
        while deref line < count
        {
            if cells >= CellsPerPass or bytes >= BytesPerPass
            {
                .searchRunning = true
                return false
            }

            let rowIndex = .documentRow(deref line)
            let row      = .document.row(rowIndex)
            for column in .slots where column < row.count
            {
                let cell = .document.cell(row, column)
                Viewer.collectTextMatches(cell, ref matcher, rowIndex, column, 0, result)
                bytes += cell.count
            }

            cells      += .slots.count
            deref line += 1
        }

        return true
    }

    mtd revealMatch(match: Viewer.SearchMatch, _: string)->bool
    {
        if match.major >= .document.rowCount() or
           match.minor >= .document.columns.count or
           (not .document.cache and match.minor >= .document.row(match.major).count) or
           .lineOfRow(match.major) == Swag.U32.Max or
           .slotOf(cast(u32, match.minor)) == Swag.U32.Max
        {
            return false
        }

        .searchRow          = match.major
        .searchColumn       = match.minor
        .searchOffset       = match.offset
        .searchLength       = match.length
        .revealSearchBounds = true
        .resetRowWindow()
        .list.unselectAll()
        let line = .lineOfRow(match.major)
        .list.setFocusedIndex(line, ensureVisible: false)
        .list.ensureVisibleLine(line)
        .requestVisibleRows()
        .alignSearchMatch()
        .list.invalidate()
        return true
    }

    private mtd alignSearchMatch()
    {
        var bounds: Math.Rectangle
        if .revealSearchBounds and .searchBounds(ref bounds)
        {
            .revealSearchBounds = false
            if not .list.header.isColumnFrozen(.slotOf(cast(u32, .searchColumn)))
            {
                Viewer.revealListSearchBounds(.list, bounds, leading: .list.header.frozenExtent())
            }
        }
    }

    // A cell shows a window of its value, with an ellipsis on each side it had to cut, so the
    // mark is placed in the text the reader can actually see rather than in the stored value.
    mtd searchBounds(result: *Math.Rectangle)->bool
    {
        if .searchRow >= .document.rowCount() or .searchColumn >= .document.columns.count
        {
            return false
        }

        let line = .lineOfRow(.searchRow)
        let slot = .slotOf(cast(u32, .searchColumn))
        if line == Swag.U32.Max or slot == Swag.U32.Max
        {
            return false
        }

        let cell = .visibleCell(line, .searchColumn)
        if not Viewer.isByteRangeInBounds(cell.size, .searchOffset, .searchLength)
        {
            return false
        }

        let markedStart = Math.max(.searchOffset, cell.start)
        let markedEnd   = Math.min(.searchOffset + .searchLength, cell.start + cell.text.count)
        if markedEnd <= markedStart
        {
            return false
        }

        var shown: String
        if cell.start
        {
            shown += "\u2026"
        }

        let lead = shown.length
        shown += cell.text
        return Viewer.listCellMatchBounds(.list, line, slot, shown, lead + markedStart - cell.start, markedEnd - markedStart, result)
    }

    // Moves the keyboard focus to row `line` as the table shows it, the one the row readout names,
    // and brings it into view.
    internal mtd revealLine(line: u32)
    {
        if line >= .lineCount()
        {
            return
        }

        .list.unselectAll()
        .list.setFocusedIndex(line)
        .requestVisibleRows()
        .refreshDetails()
    }

    // Moves the focus to a row of the file, unless a filter leaves it out.
    internal mtd revealSourceRow(row: u64)
    {
        if row < .document.rowCount()
        {
            .revealLine(.lineOfRow(row))
        }
    }

    // Reports whether `column` is a sort key in force, in ascending order.
    internal mtd const isSortedUp(column: u32)->bool
    {
        for sort in .thenBy where sort.column == column
        {
            return not sort.descending
        }

        return .sortColumn == column and not .descending
    }

    // Answers `:` and an address in the lens with that place of the table, see [[Panel.describeAddresses]].
    // Any other query is answered with the commands.
    mtd describeLens(entries: *Viewer.LensEntries)
        where entries.invoke keeps me
        where entries.positionInvoke keeps me
    {
        entries.addPositionCommand("scope.table.goToRow",
                                   appStrings().cmd_GoToLine,
                                   .GoTo,
                                   func|view = me|(position)
                                   {
                                       if not position.count
                                       {
                                           view.sendCommandEvent(ViewerCommands.GoToLine)
                                           return
                                       }

                                       view.goToAddress(position, source: false)
                                   },
                                   disabled: not .document.rowCount())

        entries.addArgumentCommand("scope.table.sortColumn",
                                   appStrings().cmd_SortAscending,
                                   .Sort,
                                   func|view = me|(args)
                                   {
                                       let count = view.document.columns.count
                                       let sort  = Viewer.sortColumnArguments(args, count, view.sortColumn, view.descending)
                                       if sort.column < count
                                       {
                                           view.applySort(sort.column, sort.descending)
                                       }
                                   },
                                   list: false,
                                   argumentHelp: "Use column: with a one-based column number. Use descending: true or descending: false to specify the direction.",
                                   argumentType: Viewer.SortOptions)

        .describeViewCommands(entries)

        if entries.prefix != .Line
        {
            if entries.query.count or entries.prefix == .Action
            {
                for column, index in .document.columns
                {
                    Viewer.describeColumnSort(entries, "scope.table.sortColumn", column.toString(), index, .sortColumn == index, .descending)
                }
            }

            let empty   = not .document.rowCount()
            let heading = not .document.firstRecordIsHeader
            let command = heading ? texts().ui_FirstRecordAsHeader : texts().ui_FirstRecordAsData
            entries.add(command,
                        .Options,
                        func|view = me, heading|() { view.setFirstRecordAsHeader(heading) },
                        disabled: .document.columns.isEmpty(),
                        bindId: "scope.table.firstRecord")
            entries.add(texts().ui_ColumnFrequencies, .Histogram, func|view = me|() { view.showFrequencySheet() }, disabled: empty, bindId: "scope.table.columnFrequencies")
            entries.add(texts().ui_CopyRows, .Copy, func|view = me|() { Clipboard.setString(view.selectionText()) }, disabled: empty, defaultKey: {modifiers: .Control, key: .C}, bindId: "scope.table.copyRows")
            entries.add(texts().ui_CopyRowsNames, .Copy, func|view = me|() { Clipboard.setString(view.selectionText(withNames: true)) }, disabled: empty, bindId: "scope.table.copyRowsNames")

            // The column the table is sorted on, its values one per line in the order shown.
            if not .load.isPending() and .sortColumn < .document.columns.count
            {
                entries.add(Format.toString(texts().ui_CopyColumn, .document.columns[.sortColumn]), .Copy, func|view = me|() { Clipboard.setString(view.columnText(view.sortColumn)) }, bindId: "scope.table.copyColumn")
            }

            return
        }

        .describeAddresses(entries)
    }

    mtd clearSearch()
    {
        if .searchRow != Swag.U64.Max
        {
            .resetRowWindow()
        }

        .searchRow          = Swag.U64.Max
        .searchColumn       = 0
        .searchOffset       = 0
        .searchLength       = 0
        .revealSearchBounds = false
        .list.unselectAll()
        .list.invalidate()
    }

    func create(parent: *Wnd, fileName: string, services: Viewer.HostServices)->*Panel
        where result from nothing
    {
        with let result = Panel.createBase(parent)
        {
            .services      = services
            .load.fileName = fileName
            .hookOnEvent   = func|result|(_, event)->bool
            {
                if event is TablePreviewReadyEvent as ready
                {
                    if result.load.isPending() and not result.load.retiring
                    {
                        result.document = #move ready.document
                        result.publishDocument()
                        result.services.loadingChanged(result)
                    }

                    return true
                }

                if event is TableIndexReadyEvent as batch
                {
                    if result.load.isPending() and not result.load.retiring
                    {
                        result.acceptIndex(batch)
                    }

                    return true
                }

                return false
            }

            let app = .app()
            .load.start(func|result, app|()->Document fail
            {
                let publish = func|result, app|(preview: *Document)
                {
                    if not Swag.isCancelled()
                    {
                        let event = Event.create!{TablePreviewReadyEvent}()
                        event.target   = ref result.wnd
                        event.document = #move deref preview
                        app.postEvent(event)
                    }
                }

                let progress = func|result, app|(batch: *TableIndexReadyEvent)
                {
                    batch.target = ref result.wnd
                    app.postEvent(batch)
                }

                return try loadDocument(result.load.fileName, publish, progress)
            },
                        result)
        }

        return result
    }

    // Hosts a table decoded by another reader without introducing a temporary CSV file.
    func createDocument(parent: *Wnd, document: #move Document)->*Panel
    {
        with let result = Panel.createBase(parent)
        {
            .document = #move document
            .publishDocument()
        }

        return result
    }
}

private func fillVirtualLine(list: *ListCtrl, line: maybe *ListLine, index: u32)
{
    if line == null
    {
        return
    }

    assume cast(*Panel, list.parent).fillLine(line, index)
}

// What a profile counts, copied so that a worker reads nothing the panel can change.
private struct ProfileRequest
{
    columns: u64
    numeric: Array!{bool}
    kinds:   Array!{ColumnKind}
}

impl Document
{
    // Counts what the profiled columns hold, with one pass over the records. A cancelled task gets
    // an empty answer.
    private mtd const profileColumns(request: *const ProfileRequest)->Array!{ColumnProfile}
    {
        var result: #returntype
        result.resize(request.columns)
        for index in .rowCount()
        {
            if index % 1024 == 0 and Swag.isCancelled()
            {
                return {}
            }

            let row = .row(index)
            for column in request.columns
            {
                let profile = ref result[column]
                let text    = Latin1.trim(.cell(row, column))
                if not text.count
                {
                    profile.empty += 1
                    continue
                }

                var value:  f64
                let parsed = quantityOf(text, ref value)
                if column < request.kinds.count
                {
                    let kind = request.kinds[column]
                    if (kind == .Integer and
                        (not parsed or
                         Utf8.contains(text, ".") or
                         (Utf8.contains(text, ",") and not isThousands(text)))) or
                       (kind == .Decimal and not parsed) or
                       (kind == .Date and not isDateCell(text))
                    {
                        profile.inconsistent += 1
                    }
                }

                if column < request.numeric.count and request.numeric[column] and parsed
                {
                    let quantity = Quantity.from(text, value)
                    if not profile.quantities or quantity.compare(profile.minimum) < 0
                    {
                        profile.minimum = quantity
                    }

                    if not profile.quantities or quantity.compare(profile.maximum) > 0
                    {
                        profile.maximum = quantity
                    }

                    profile.sum.add(text, value)
                    profile.quantities += 1
                }
            }
        }

        return result
    }
}

// What the information sheet says of a table and of each of its columns.
impl Panel
{
    // Describes the table in the information sheet: its rows and columns, then how they are
    // separated and encoded.
    mtd describeInformation(sheet: *InfoSheet)
        where ends sheet
    {
        var data: MediaInfoData
        data.addFigure(.Custom, countText(.document.rowCount(), texts().ui_Row, texts().ui_Rows))
        data.addFigure(.Custom, countText(.document.columns.count, texts().ui_OneColumn, texts().ui_Columns))
        data.add(.Table, group: true)
        data.add(.Separator, delimiterKind(.document.delimiter))
        data.add(.Encoding, "UTF-8")

        // Each column under its name: its kind, the range and mean of its quantities, its empty cells.
        let shown = Math.min(.document.columns.count, ProfiledColumnLimit)
        if shown and .kinds.count >= shown
        {
            // An indexed table is read from its file, which only a worker does.
            if .document.isIndexed() and .profiles.count != shown
            {
                .requestProfiles()
            }
            else
            {
                .profileColumns()
            }

            data.add(.Columns, group: true)
            if .profiles.count != shown
            {
                data.addText("…", .profileFailed ? texts().ui_ProfileFailed : texts().ui_Profiling)
            }
            else
            {
                for column in shown
                {
                    data.addText(.document.columns[column], .profileText(column))
                }

                if .document.columns.count > shown
                {
                    data.addText("…", Format.toString(texts().ui_MoreColumns, .document.columns.count - shown))
                }
            }
        }

        data.describe(sheet)
    }

    // Counts what each profiled column holds, once, on the calling thread.
    mtd profileColumns()
    {
        if .profiles.count == .profiledColumns()
        {
            return
        }

        let request = .profileRequest()
        .profiles   = .document.profileColumns(ref request)
    }

    mtd const profiledColumns()->u64 => Math.min(.document.columns.count, ProfiledColumnLimit)

    private mtd const profileRequest()->ProfileRequest
    {
        var result: #returntype
        result.columns = .profiledColumns()
        result.numeric = .numeric
        result.kinds   = .kinds
        return result
    }

    // Starts the worker that profiles an indexed table, whose records it has to read from the file.
    private mtd requestProfiles()
    {
        // A load in progress or a retiring worker reports the change itself, and the sheet asks again.
        if .load.isPending() or .profileLoad.isPending() or .profileFailed
        {
            return
        }

        .profileStale = false
        .profileQuery = .profileRequest()
        .profileSource = .document
        let view = me
        .profileLoad.start(func|view|()->Array!{ColumnProfile} fail => view.profileSource.profileColumns(ref view.profileQuery), me)
    }

    private mtd finishProfiles()
    {
        let cancelled = .profileLoad.task.isCancelled()
        var answer: Array!{ColumnProfile}
        let failure   = .profileLoad.finishDiagnostic(ref answer)
        .profileSource = {}
        if not .profileStale and not cancelled
        {
            if failure.kind == .None
            {
                .profiles = #move answer
            }
            else
            {
                .profileFailed = true
            }
        }

        .services.informationChanged(me)
    }

    // Forgets the profiles of a table that changed, and stops the worker still counting them.
    private mtd dropProfiles()
    {
        .profiles.clear()
        .profileFailed = false
        if .profileLoad.isPending()
        {
            .profileStale = true
            .profileLoad.task.cancel()
        }
    }

    // Describes one profiled column: its kind, then the range and the mean of its quantities, then
    // its empty cells.
    mtd profileText(column: u64)->String
    {
        let profile = ref .profiles[column]
        var result  = String.from(kindName(.kinds[column]))
        if profile.quantities
        {
            let decimal = .kinds[column] == .Decimal
            result += Format.toString(" · %", Format.toString(texts().ui_Range, profile.minimum.text(decimal), profile.maximum.text(decimal)))
            result += Format.toString(" · %", Format.toString(texts().ui_Mean, approximateText(profile.sum.value / cast(f64, profile.quantities), true)))
        }

        if profile.empty
        {
            result += Format.toString(" · %", Format.toString(texts().ui_Empty, profile.empty))
        }

        if profile.inconsistent
        {
            result += Format.toString(" · %", Format.toString(texts().ui_Inconsistent, profile.inconsistent))
        }

        return result
    }
}

func createViewer(host: Viewer.Host)
{
    let services = host.services()
    let view     = Panel.create(host.contentParent(), host.fileName(), services)
    host.attachView(view)

    var search = Viewer.searchApi(view)
    search.collectMatches = func|view|(query, options, progress, matches) => view.collectNextMatches(query, options, progress, matches)
    host.setSearch(search)
    host.setInformation(func|view|(sheet) { view.describeInformation(sheet) })
    host.setLensSource(func|view|(entries) { view.describeLens(entries) })

    var lifecycle = Viewer.loadLifecycle(view)
    lifecycle.needsLoadingOverlay = func|view|()->bool => view.load.isPending() and view.document.columns.isEmpty()
    host.setLifecycle(lifecycle)
}
