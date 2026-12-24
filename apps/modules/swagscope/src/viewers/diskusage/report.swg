#global internal
#global namespace Viewers.DiskUsage

using Core

struct ReportEntry
{
    path:                   String
    directory:              bool
    logicalBytes:           u64
    allocatedBytes:         u64
    filesWithoutAllocation: u64
    error:                  String
}

struct Report
{
    locations: Array!{String}
    partial:   bool
    entries:   Array!{ReportEntry}
}

func createReport(model: *const Model, paths: [..] const String, partial: bool)->Report
{
    var result: #returntype
    result.locations.add(paths)
    result.partial = partial or model.failures != 0
    for entry in model.entries.toSlice()[1 to] where not entry.removed
    {
        result.entries.add({path: entry.path,
                            directory: entry.directory,
                            logicalBytes: entry.bytes,
                            allocatedBytes: entry.allocated,
                            filesWithoutAllocation: entry.unknownAllocation,
                            error: entry.failure})
    }

    return result
}

func saveReport(report: *Report, path: string) fail
{
    var output: ConcatBuffer
    if Path.hasExtension(path, ".json")
    {
        var encoder: Serialization.Encoder!{Serialization.Write.Json}
        try encoder.writeAll(ref output, deref report)
    }
    else
    {
        writeCsv(ref output, report)
    }

    if Swag.isCancelled()
    {
        return
    }

    let temporary = Format.toString("%.swag-%.tmp", path, Guid128.random())
    defer discard catch File.delete(temporary)
    discard try File.writeAllBytes(temporary, #move output)
    if not Swag.isCancelled()
    {
        try File.move(path, temporary, replace: true)
    }
}

private func writeCsv(output: *ConcatBuffer, report: *Report)
{
    appendText(output, "path,directory,logical_bytes,allocated_bytes,files_without_allocation,error,partial\r\n")
    for row in report.entries
    {
        if Swag.isCancelled()
        {
            return
        }

        writeCsvField(output, row.path)
        let allocated = row.filesWithoutAllocation ? String{} : Format.toString("%", row.allocatedBytes)
        appendText(output, Format.toString(",%,%,%,%,", row.directory, row.logicalBytes, allocated, row.filesWithoutAllocation))
        writeCsvField(output, row.error)
        appendText(output, Format.toString(",%\r\n", report.partial))
    }
}

private func writeCsvField(output: *ConcatBuffer, value: string)
{
    appendText(output, "\"")
    var start = 0_u64
    for character, index in value where character == '"'
    {
        appendText(output, value[start until index])
        appendText(output, "\"\"")
        start = index + 1
    }

    appendText(output, value[start to])
    appendText(output, "\"")
}

private func appendText(output: *ConcatBuffer, text: string)
{
    output.addBytes(cast([..] const u8, text))
}
