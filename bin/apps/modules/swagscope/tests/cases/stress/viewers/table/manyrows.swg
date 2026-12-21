#global private

using Core, Pixel, Gui, Viewers

// Replacing a request can leave its cancelled task ahead of the request for the new viewport.
func completeTableWindow(host: *Testing.HeadlessHost, view: *Table.Panel)
{
    for 8 where view.windowLoad.isPending()
    {
        view.windowLoad.task.wait()
        host.pump()
    }

    Swag.require(not view.windowLoad.isPending())
}

// A UTF-8 table above the old 32 MiB cap retains an escaped quote split across reads.
#[Swag.TestTag("stress")]
#test
{
    let file = Testing.tempFilePath("scope-streamed-table-", ".csv")
    defer discard catch File.delete(file)
    var stream = expect File.open(file, .CreateNew, .Write, .Delete)
    const Start = "\uFEFFid,note\r\n1,ready\r\n2,\""
    expect stream.writeAll(cast([..] const u8, Start))
    var block: Array!{u8}
    block.resize(256 * 1024 - Start.count - 1)
    Memory.set(block.storage(), 'x'_u8, block.count)
    expect stream.writeAll(block.toSlice())
    expect stream.writeAll(cast([..] const u8, "\"\"\r\nend\"\r\n"))
    for 130
    {
        expect stream.writeAll(cast([..] const u8, "3,"))
        expect stream.writeAll(block.toSlice())
        expect stream.writeAll(cast([..] const u8, "\n"))
    }

    expect stream.writeAll(cast([..] const u8, "4,café"))
    stream.close()

    var host: Testing.HeadlessHost
    host.setup(820, 520)
    let session = openTestViewer(Table.viewerPlugin(), ref host.root, file, commandParent: ref host.root)
    Swag.require(session.view != null)
    let view = assume cast(*Table.Panel, session.view)
    var handlePreview = unwrap view.hookOnEvent
    var sawOpeningRows = false
    var indexedRows = 0_u64
    view.hookOnEvent = func|ref handlePreview, view, ref sawOpeningRows, ref indexedRows|(wnd, event)->bool
    {
        let handled = handlePreview(wnd, event)
        if handled and view.load.isPending()
        {
            let rows = view.document.rowCount()
            Swag.require(rows == view.list.lineCount())
            if rows == 1
            {
                sawOpeningRows = view.document.cell(view.document.row(0), 1) == "ready"
            }
            else if rows < 133
            {
                Swag.require(rows > indexedRows)
                if not indexedRows
                {
                    view.revealLine(1)
                    view.list.selectLine(1)
                    Swag.require(Utf8.endsWith(view.document.cell(view.document.row(1), 1), "\"\nend"))
                }

                Swag.require(view.list.focusIndex == 1 and view.list.isLineSelected(1))
                indexedRows = rows
            }
        }

        return handled
    }

    completeViewerBackgroundLoad(ref host, ref view.load)
    view.hookOnEvent = handlePreview
    Swag.require(view.failure.kind == .None, view.failure.text())
    Swag.require(sawOpeningRows)
    Swag.require(indexedRows > 1 and view.list.focusIndex == 1 and view.list.isLineSelected(1))
    Swag.require(view.document.rowCount() == 133,
                 Format.toString("expected 133 rows, got %", view.document.rowCount()))
    Swag.require(view.document.columns[0] == "id" and view.document.displaySum(0) == 397)
    Swag.require(view.document.cell(view.document.row(0), 1) == "ready")
    Swag.require(Utf8.endsWith(view.document.cell(view.document.row(1), 1), "\"\nend"))
    Swag.require(view.document.cell(view.document.row(132), 1) == "café")

    let counts = view.document.columnFrequencies(0)
    Swag.require(counts.analyzedRows == 133 and counts.values[0].text == "3" and counts.values[0].count == 130)
    view.setFirstRecordAsHeader(false)
    Swag.require(view.document.rowCount() == 134 and view.document.cell(view.document.row(0), 0) == "id")
    view.setFirstRecordAsHeader(true)
    view.revealLine(0)
    completeTableWindow(ref host, view)
    Swag.require(view.document.cell(view.document.row(0), 1) == "ready")

    // A cold window must never read a replacement using the previous version's offsets.
    expect File.writeAllText(file, "id,note\n9,replacement\n")
    view.revealLine(132)
    Swag.require(view.windowLoad.isPending())
    completeTableWindow(ref host, view)
    var missing: ListLine
    view.fillLine(ref missing, 132)
    Swag.require(missing.items.isEmpty() and view.document.sourceError().count > 0)
}

// Open a table far larger than its viewport, sort it twice, and reveal its last row by search.
#[Swag.TestTag("stress")]
#test
{
    let file = Testing.tempFilePath("scope-many-rows-", ".tsv")
    defer discard catch File.delete(file)
    var stream = expect File.open(file, .CreateNew, .Write, .Delete)
    expect stream.writeAll(cast([..] const u8, "name\tquantity\tgroup\n"))
    var padding: Array!{u8}
    padding.resize(1792)
    Memory.set(padding.storage(), 'x'_u8, padding.count)
    for index in 20_000
    {
        let fields = Format.toString("row%\t%\tgroup%", index, index, index % 7)
        expect stream.writeAll(fields.toSlice())
        expect stream.writeAll(padding.toSlice())
        expect stream.writeAll(cast([..] const u8, "\n"))
    }

    expect stream.writeAll(cast([..] const u8, "target-final\t20000\tgroup0"))
    expect stream.writeAll(padding.toSlice())
    expect stream.writeAll(cast([..] const u8, "end-of-cell\n"))
    stream.close()

    var host: Testing.HeadlessHost
    host.setup(820, 520)
    var session = openTestViewer(Table.viewerPlugin(), ref host.root, file, commandParent: ref host.root)
    Swag.require(session.view != null and session.collectMatches != null and session.revealMatch != null)
    let view = assume cast(*Table.Panel, session.view)
    var handleProgress = unwrap view.hookOnEvent
    var sortRequested = false
    view.hookOnEvent = func|ref handleProgress, view, ref sortRequested|(wnd, event)->bool
    {
        let handled = handleProgress(wnd, event)
        if handled and view.load.isPending() and not sortRequested and view.document.rowCount() > 2_000
        {
            view.revealLine(2_000)
            view.sortBy(1)
            Swag.require(view.order.isEmpty() and view.list.focusIndex == 2_000)
            sortRequested = true
        }

        return handled
    }

    completeViewerBackgroundLoad(ref host, ref view.load)
    view.hookOnEvent = handleProgress
    completeTableWindow(ref host, view)
    Swag.require(sortRequested and view.list.focusIndex == 2_000)
    Swag.require(view.document.rowCount() == 20_001 and view.list.isVirtual)
    Swag.require(view.list.lineCount() == 20_001)

    Swag.require(view.order[0] == 0 and view.order[20_000] == 20_000)

    view.revealLine(18_000)
    var cold: ListLine
    view.fillLine(ref cold, 18_000)
    Swag.require(view.windowLoad.isPending() and cold.items.isEmpty())
    view.revealLine(40)
    Swag.require(view.windowLoad.task.isCancelled())
    completeTableWindow(ref host, view)
    var latest: ListLine
    view.fillLine(ref latest, 40)
    Swag.require(view.list.focusIndex == 40 and latest.itemAt(0).name.text == "row40")

    view.sortBy(1)
    Swag.require(view.descending and view.order[0] == 20_000)

    var matches: Array!{Viewer.SearchMatch}
    collectViewerMatches(session.collectMatches, "end-of-cell", ref matches)
    Swag.require(matches.count == 1 and session.revealMatch(matches[0], "end-of-cell"))
    completeTableWindow(ref host, view)
    Swag.require(view.searchRow == 20_000 and view.list.focusIndex == 0)
    var matched: ListLine
    view.fillLine(ref matched, 0)
    Swag.require(matched.itemAt(0).name.text == "target-final")
    Swag.require(Utf8.endsWith(matched.itemAt(2).name.text, "end-of-cell") and not matched.itemAt(2).name.isPlain())
    let copied = view.selectionText()
    Swag.require(Utf8.startsWith(copied, "target-final\t20000\tgroup0") and
                 Utf8.endsWith(copied, "end-of-cell\n") and copied.count > Table.CellPreviewBytes)
    var image = host.render(ref host.root)
    Swag.require(image.isValid())
}
