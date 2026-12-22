#global private

using Core, Gui, Viewers

const Stock = "name,size,note\nBolt,3,plain\nAnchor,40,\"a \"\"b\"\", c\"\nClamp,5,\"two\nlines\"\nHook,7,\n"

func openStock(host: *Testing.HeadlessHost)->*Table.Panel
{
    host.setup(820, 420)
    Table.registerTexts(ref g_App)
    var document = expect Table.parseDocument(Stock, ',')
    return Table.Panel.createDocument(ref host.root, #move document)
}

func exported(host: *Testing.HeadlessHost, view: *Table.Panel, extension: string)->String
{
    let file = Testing.tempFilePath("scope-table-export-", extension)
    defer discard catch File.delete(file)
    view.sendCommandEvent("scope.table.exportRows", ["--path", file.toString()])
    completeViewerBackgroundLoad(host, ref view.exportLoad)
    return expect File.readAllText(file)
}

// An export holds the rows and the columns shown, in their order, in the format its extension names.
#test
{
    var host: Testing.HeadlessHost
    let view = openStock(ref host)
    Swag.require(exported(ref host, view, ".csv") == Stock)

    Swag.require(view.addFilter(1, "<40"))
    view.applySort(1, true)
    view.moveColumn(2, 0)
    view.setColumnShown(0, false)
    Swag.require(exported(ref host, view, ".tsv") == "note\tsize\n\t7\n\"two\nlines\"\t5\nplain\t3\n")

    view.clearFilters()
    view.resetColumns()
    view.clearSort()
    let lines = exported(ref host, view, ".jsonl")
    Swag.require(Utf8.startsWith(lines, #raw """{"name":"Bolt","size":"3","note":"plain"}"""), lines)
    Swag.require(Utf8.contains(lines, #raw """"note":"a \"b\", c"}"""), lines)
    Swag.require(Utf8.contains(lines, #raw """"note":"two\nlines"}"""), lines)
}

// The file being read is never the destination, whatever its name, and it stays as it was.
#test
{
    let file = Testing.tempFilePath("scope-table-source-", ".csv")
    defer discard catch File.delete(file)
    discard expect File.writeAllText(file, Stock)

    var host: Testing.HeadlessHost
    host.setup(820, 420)
    let session = openTestViewer(Table.viewerPlugin(), ref host.root, file, commandParent: ref host.root)
    let view    = assume cast(*Table.Panel, session.view)
    completeViewerBackgroundLoad(ref host, ref view.load)
    Swag.require(view.addFilter(0, "Bolt"))

    var request: Table.ExportRequest
    request.path     = file
    request.fileName = file
    request.document = view.document
    var refused: Swag.Error
    discard catch Table.exportRows(ref request) into refused
    Swag.require(refused.value() != null)

    view.sendCommandEvent("scope.table.exportRows", ["--path", file.toString()])
    completeViewerBackgroundLoad(ref host, ref view.exportLoad)
    let kept = expect File.readAllText(file)
    Swag.require(kept == Stock)
}
