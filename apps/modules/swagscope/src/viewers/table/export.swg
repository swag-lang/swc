#global internal
#global namespace Viewers.Table

using Core, Core.Errors, Gui

// What an exported table is written as. The extension of the chosen file selects it.
enum ExportFormat
{
    Csv
    Tsv
    JsonLines
}

func exportFormatOf(path: string)->ExportFormat
{
    switch Path.lowercaseExtension(path).toString()
    {
    case ".tsv", ".tab": return .Tsv
    case ".jsonl", ".ndjson", ".json": return .JsonLines
    default: return .Csv
    }
}

// Adds `value` as one field of delimited text. A value holding the delimiter, a line break or a
// quote is quoted, its quotes doubled, so that spreadsheets read it back unchanged.
func appendField(result: *String, value: string, delimiter: u8)
{
    var needed = false
    for c in value where c == delimiter or c == '\n' or c == '\r' or c == '"'
    {
        needed = true
        break
    }

    if not needed
    {
        deref result += value
        return
    }

    var escaped = String.from(value)
    escaped.replace('"', "\"\"")
    deref result += "\""
    deref result += escaped
    deref result += "\""
}

// Adds `value` as a JSON string. The text was decoded as UTF-8, which JSON takes as it is.
private func appendJsonText(result: *String, value: string)
{
    deref result += "\""
    for c in value
    {
        switch c
        {
        case '"':
            deref result += "\\\""

        case '\\':
            deref result += "\\\\"

        case '\n':
            deref result += "\\n"

        case '\r':
            deref result += "\\r"

        case '\t':
            deref result += "\\t"

        default:
            if c < 0x20
            {
                deref result += Format.toString("\\u00%{X02}", cast(u32, c))
            }
            else
            {
                result.append(c)
            }
        }
    }

    deref result += "\""
}

// Everything the writing worker needs, owned apart from the table on screen.
struct ExportRequest
{
    path:     String
    format:   ExportFormat
    columns:  Array!{u32}     // Columns written, in order.
    rows:     Array!{u32}     // Source row of each line, when `indexed`.
    indexed:  bool
    document: Document
    fileName: String     // The file read, which an export never replaces.
}

// One serialized row waiting for its turn.
private struct StagedRow
{
    start, count: u64
}

private impl ExportRequest
{
    // Rows serialized before they are written, bounded in number and in typical size. A batch is
    // read in file order, so a sorted table does not decode one distant page for every row.
    const BatchRows  = 64 * 1024_u64
    const BatchBytes = 32 * 1024 * 1024_u64

    mtd const lineCount()->u64 => .indexed ? .rows.count : .document.rowCount()

    // Names the fields of a JSON object, telling a repeated heading by its column number.
    mtd const fieldNames()->Array!{String}
    {
        var result: #returntype
        for column in .columns
        {
            var name = String.from(.document.columns[column])
            while result.contains(name)
            {
                name += Format.toString(" (%)", column + 1)
            }

            result.add(name)
        }

        return result
    }

    mtd const appendRow(result: *String, row: Row, names: [..] const String)
    {
        if .format != .JsonLines
        {
            let delimiter = .format == .Tsv ? '\t'_u8 : ','_u8
            for column, place in .columns
            {
                if place
                {
                    deref result += cast(rune, delimiter)
                }

                appendField(result, .document.cell(row, column), delimiter)
            }

            deref result += "\n"
            return
        }

        for column, place in .columns
        {
            deref result += place ? "," : "{"
            appendJsonText(result, names[place])
            deref result += ":"
            appendJsonText(result, .document.cell(row, column))
        }

        deref result += "}\n"
    }

    mtd const appendHeadings(result: *String)
    {
        if .format == .JsonLines
        {
            return
        }

        let delimiter = .format == .Tsv ? '\t'_u8 : ','_u8
        for column, place in .columns
        {
            if place
            {
                deref result += cast(rune, delimiter)
            }

            appendField(result, .document.columns[column], delimiter)
        }

        deref result += "\n"
    }

    // Writes the rows from `first` up to `end` in the order shown.
    mtd const writeBatch(stream: *File.FileStream, first, end: u64, names: [..] const String) fail
    {
        var lines: Array!{u32}
        for line in first until end
        {
            lines.add(cast(u32, line - first))
        }

        if .indexed
        {
            let rows = .rows.toSlice()[first until end]
            lines.sort(func|rows|(a, b) => rows[a] <=> rows[b])
        }

        var staged: Array!{StagedRow}
        var text:   String
        staged.resize(lines.count)
        for line, at in lines
        {
            if at % 1024 == 0 and Swag.isCancelled()
            {
                return
            }

            let index = .indexed ? cast(u64, .rows[first + line]) : first + line
            let row   = .document.row(index)
            let start = text.count
            .appendRow(ref text, row, names)
            let error = .document.sourceError()
            if error.count
            {
                fail InvalidFormatError{Errors.mkString(error)}
            }

            staged[line] = {start, text.count - start}
        }

        try writeStaged(stream, staged.toSlice(), text)
    }
}

// Writes the serialized rows in the order of their lines, joining the ones that already follow.
private func writeStaged(stream: *File.FileStream, staged: [..] const StagedRow, text: string) fail
{
    var at = 0_u64
    while at < staged.count
    {
        let start = staged[at].start
        var end   = start
        while at < staged.count and staged[at].start == end
        {
            end += staged[at].count
            at  += 1
        }

        try stream.writeAll(cast([..] const u8, text[start until end]))
    }
}

// Streams the requested rows into a new file beside the destination, then puts it in place, so a
// failed or a stopped export leaves what was there. Returns the number of rows written.
func exportRows(request: *const ExportRequest)->u64 fail
{
    if File.exists(request.path) and File.exists(request.fileName)
    {
        let source      = try File.version(request.fileName)
        let destination = try File.version(request.path)
        if source.sameFile(destination)
        {
            fail BadParameterError{Errors.mkString(texts().err_ExportOverSource)}
        }
    }

    let folder    = Path.directoryName(request.path) orelse "."
    let temporary = Path.combine(folder, Format.toString(".swag-table-%.tmp", Guid128.random()))
    defer
    {
        if File.exists(temporary)
        {
            discard catch File.delete(temporary)
        }
    }

    let count = request.lineCount()
    scope
    {
        var stream = try File.open(temporary, .CreateNew, .Write, .Zero)
        var headings: String
        request.appendHeadings(ref headings)
        try stream.writeAll(headings.toSlice())

        // The typical size of a record bounds the batch for wide rows.
        let typical = Math.max(request.document.sourceBytes() / Math.max(request.document.rowCount(), 1), 1)
        let batch   = Math.clamp(ExportRequest.BatchBytes / typical, 1, ExportRequest.BatchRows)
        let names   = request.fieldNames()
        var first   = 0_u64
        while first < count and not Swag.isCancelled()
        {
            let end = Math.min(first + batch, count)
            try request.writeBatch(ref stream, first, end, names.toSlice())
            first = end
        }
    }

    if Swag.isCancelled()
    {
        return 0
    }

    try File.move(request.path, temporary)
    return count
}

impl Panel
{
    mtd const canExport()->bool => not .load.isPending() and not .exportLoad.isPending() and .document.columns.count != 0

    // Asks where to write the rows shown, unless the caller already says so.
    mtd promptExport(path: string)
    {
        if path.count
        {
            .startExport(path)
            return
        }

        let surface = .surface
        if not surface or not .canExport()
        {
            return
        }

        let source = .load.fileName.toString()
        let stem   = Path.fileNameWithoutExtension(source) orelse "table"
        let name   = Format.toString("%-rows", stem)
        with var options: FileDlgOptions
        {
            .mode          = .CreateFile
            .title         = texts().ui_ExportRows
            .initialFolder = Path.directoryName(source) orelse ""
            .initialName   = name
            .filters.add({"CSV", ".csv"})
            .filters.add({"TSV", ".tsv"})
            .filters.add({"JSON Lines", ".jsonl"})
        }

        let dialog = FileDlg.create(surface, options)
        if dialog.doModal() == Dialog.BtnOk
        {
            .startExport(dialog.selectedPath())
        }
    }

    // Writes the rows and the columns shown, as they stand now: what the reader does to the table
    // while the file is written changes nothing in it.
    private mtd startExport(path: string)
    {
        if not .canExport()
        {
            return
        }

        with .exportRequest
        {
            .path     = path
            .format   = exportFormatOf(path)
            .columns  = me.layout.shown()
            .rows     = me.order
            .indexed  = me.indexed
            .document = me.document
            .fileName = me.load.fileName
        }

        let view = me
        .exportLoad.start(func|view|()->u64 fail => try exportRows(ref view.exportRequest), me)
        .refreshDetails()
    }

    mtd finishExport()
    {
        let cancelled = .exportLoad.task.isCancelled()
        var count: u64
        let failure   = .exportLoad.finishDiagnostic(ref count)
        .exportRequest = {}
        if failure.kind != .None
        {
            Toast.create(me).show(texts().ui_ExportFailed, failure.text(), .Failure)
        }
        else if not cancelled
        {
            Toast.create(me).show(countText(count, texts().ui_ExportedRow, texts().ui_ExportedRows))
        }

        .refreshDetails()
    }
}
