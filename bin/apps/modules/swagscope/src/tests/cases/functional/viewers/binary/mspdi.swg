#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Viewers

func projectGroup(report: *const Binary.Report, name: string)->maybe *const Binary.Row
{
    for ref row in report.rows where row.kind == .Group and row.label == name
    {
        return row
    }

    return null
}

// Scope shows the authored hierarchy, saved dates and predecessor without recalculating dates.
#test
{
    let path = scopeTestFixturePath("qualification/xml/north-basin-project.xml")
    var doc: Binary.Document
    Swag.require(doc.open(path) and doc.report.formatName == "Microsoft Project XML")
    let field   = unwrap projectGroup(ref doc.report, "Field survey")
    let collect = unwrap projectGroup(ref doc.report, "Collect samples")
    let review  = unwrap projectGroup(ref doc.report, "Review samples")
    let done    = unwrap projectGroup(ref doc.report, "Survey complete")
    Swag.require(field.level + 1 == collect.level and collect.level == done.level)
    Swag.require(field.offset < collect.offset and collect.offset < review.offset and review.offset < done.offset)

    let bytes    = doc.image.bytes
    let start    = Utf8.indexOf(bytes, "<Start>2025-06-04T08:00:00")
    let link     = Utf8.indexOf(bytes, "<PredecessorUID>2")
    let mark     = Utf8.indexOf(bytes, "<Milestone>1")
    let startRow = ref doc.report.rows[doc.report.rowAt(start)]
    let linkRow  = ref doc.report.rows[doc.report.rowAt(link)]
    let markRow  = ref doc.report.rows[doc.report.rowAt(mark)]
    Swag.require(startRow.offset == start and
                 startRow.label == "Start" and
                 startRow.value == "2025-06-04T08:00:00")
    Swag.require(linkRow.offset == link and linkRow.label == "PredecessorUID" and linkRow.value == "2")
    Swag.require(markRow.offset == mark and markRow.label == "Milestone" and markRow.value == "1")

    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, path, false)
    defer host.shutdown()
    Swag.require(window.choices[window.activeChoiceIndex].key == "code")
}

// A foreign root cannot claim the project report through a namespace declaration in a child.
#test
{
    const Source = "<Project xmlns='urn:unrelated'><Tasks xmlns='http://schemas.microsoft.com/project'><Task/></Tasks></Project>"
    let path = Testing.tempFilePath("scope-project-namespace-", ".xml")
    defer discard catch File.delete(path)
    discard expect File.writeAllText(path, Source)
    var doc: Binary.Document
    Swag.require(doc.open(path) and doc.report.formatName != "Microsoft Project XML")
}
