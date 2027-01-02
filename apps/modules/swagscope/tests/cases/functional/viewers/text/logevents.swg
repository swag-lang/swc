#global private

using Core, Gui, Viewers

func openLog(host: *Testing.HeadlessHost, fileName: string)->*PlainText.Panel
{
    host.setup(1000, 640)
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.queueFile(fileName, remember: false)
    completeQueuedViewerFile(host, window)
    let view = assume cast(*PlainText.Panel, window.currentView)
    completeTextReads(host, view)
    return view
}

// Reads every slice the view asks for, then the rows its list shows.
func completeLogIndex(host: *Testing.HeadlessHost, view: *PlainText.Panel)
{
    let log = ref view.logNavigation
    for _ in 64 where log.load.isPending()
    {
        log.load.task.wait()
        host.pump()
    }

    Swag.require(not log.load.isPending())
    discard host.render(ref host.surfaceWnd)
    for _ in 8 where log.events!.load.isPending()
    {
        log.events.load.task.wait()
        host.pump()
    }
}

// Runs a viewer command the way a menu, the lens or automation does.
func runCommand(window: *ViewerWindow, id: string, argument: string = "")
{
    if argument.count
    {
        window.sendCommandEvent(id, [argument])
    }
    else
    {
        window.sendCommandEvent(id)
    }
}

func cellText(list: *ListCtrl, row, column: u32)->String
{
    var line: ListLine
    list.onFillVirtualLine!(list, ref line, row)
    return String.from(line.itemAt(column).name.text)
}

// The list names every event of the chosen severity, and choosing one selects its exact source.
#test
{
    const Source = "2024-05-01 10:00:00,000 INFO ready\r\nnot a record\r\n2024-05-01 10:00:01,000 WARN d\u00e9lai\r\n  detail\r\n2024-05-01 10:00:02,000 ERROR failed\r\n2024-05-01 10:00:03,000 FATAL stopped\r\n2024-05-01 10:00:04,000 no level\r\nDEBUG tail\r\n"
    let fileName = Testing.tempFilePath("scope-log-list-", ".log")
    defer discard catch File.delete(fileName)
    discard expect File.writeAllText(fileName, Source, .Utf8, includeBom: true)
    var host: Testing.HeadlessHost
    defer host.shutdown()
    let view   = openLog(ref host, fileName)
    let window = assume cast(*ViewerWindow, view.ancestorByType!{ViewerWindow}())
    let events = unwrap view.logNavigation.events

    // Nothing is read, and nothing stands on screen, before the reader asks.
    Swag.require(not events.isVisible() and not view.logNavigation.load.started)
    Swag.require(window.runCommand(ViewerCommands.Outline))
    completeLogIndex(ref host, view)
    Swag.require(events.isVisible() and
                 view.isLogIndexed() and
                 events.rows.count == 6 and
                 events.list.lineCount() == 6)
    Swag.require(events.counts == [6_u64, 2, 1, 1, 1, 1])
    Swag.require(cellText(events.list, 1, 0) == "10:00:01")
    Swag.require(cellText(events.list, 1, 1) == "WARN")
    Swag.require(cellText(events.list, 1, 2) == "d\u00e9lai")
    Swag.require(cellText(events.list, 5, 0).isEmpty() and cellText(events.list, 5, 2) == "tail")

    // The message column ends with the list, so a long one is shortened instead of cut.
    Swag.require(events.list.header.contentWidth() <= events.list.listView.clientRect().width + 0.5)
    Swag.require(view.editor.flags.has(.ShowFocusSel))

    events.list.setFocusedIndex(1)
    events.list.selectLine(1)
    host.pumpPostedEvents()
    completeTextReads(ref host, view)
    Swag.require(view.editor.selectedText() == "2024-05-01 10:00:01,000 WARN d\u00e9lai")

    // The selector and automation share one command, and the text does not move.
    events.groups.setSelectedIndex(cast(u32, PlainText.LogGroup.Errors))
    host.pumpPostedEvents()
    completeLogIndex(ref host, view)
    Swag.require(events.group == .Errors and events.rows.count == 2)
    Swag.require(cellText(events.list, 0, 2) == "failed" and cellText(events.list, 1, 1) == "FATAL")
    Swag.require(view.editor.selectedText() == "2024-05-01 10:00:01,000 WARN d\u00e9lai")
    runCommand(window, "scope.text.log.show", "severity: Warnings")
    Swag.require(events.group == .Warnings and events.rows.count == 1 and events.list.selectedLineCount() == 1)
    runCommand(window, "scope.text.log.show")
    Swag.require(events.group == .All and events.rows.count == 6)

    // A jump by severity marks the same event in the list.
    runCommand(window, "scope.text.log.nextError")
    completeTextReads(ref host, view)
    Swag.require(events.list.focusIndex == 2 and events.list.isLineSelected(2))

    let option = Format.toString("offset: %", 3 + Utf8.indexOf(Source, "DEBUG"))
    runCommand(window, "scope.text.log.goToEvent", option)
    completeTextReads(ref host, view)
    Swag.require(view.editor.selectedText() == "DEBUG tail")
    runCommand(window, "scope.text.log.goToEvent", "offset: 1")
    Swag.require(view.editor.selectedText() == "DEBUG tail")

    // A changed file is reported instead of being read through stale positions.
    let historyCount = view.lensHistory.count
    discard expect File.writeAllText(fileName, "INFO other")
    runCommand(window, "scope.text.log.goToEvent", option)
    Swag.require(view.logNavigation.notice and view.lensHistory.count == historyCount)
}

// Indexing goes past one slice, stops at its limit, and gives up on a file without records.
#test
{
    const Record = "2024-05-01 10:00:00,000 INFO an ordinary record that fills the slices of a large log\n"
    var source: String
    source.reserve(80 * 1024 * 85 + 200)
    for _ in 80 * 1024
    {
        source += Record
    }

    let errorAt = source.count
    source += "2024-05-01 11:00:00,000 ERROR the only one\n"
    let fileName = Testing.tempFilePath("scope-log-large-", ".log")
    defer discard catch File.delete(fileName)
    expect File.writeAllText(fileName, source)
    scope
    {
        var host: Testing.HeadlessHost
        defer host.shutdown()
        let view   = openLog(ref host, fileName)
        let window = assume cast(*ViewerWindow, view.ancestorByType!{ViewerWindow}())
        runCommand(window, "scope.text.log.nextError")
        completeLogIndex(ref host, view)
        completeTextReads(ref host, view)
        Swag.require(view.logNavigation.index.events.count == 80 * 1024 + 1)
        Swag.require(view.lensHistory.back() == errorAt)
        Swag.require(view.editor.selectedText() == "2024-05-01 11:00:00,000 ERROR the only one")
    }

    scope
    {
        var host: Testing.HeadlessHost
        defer host.shutdown()
        let view   = openLog(ref host, fileName)
        let window = assume cast(*ViewerWindow, view.ancestorByType!{ViewerWindow}())

        // A near event answers from the first slice and leaves the rest of the file unread.
        runCommand(window, "scope.text.log.nextEvent")
        completeLogIndex(ref host, view)
        Swag.require(not view.logNavigation.jumping and not view.isLogIndexed())
        view.logNavigation.eventLimit = 5000
        runCommand(window, "scope.text.log.show")
        completeLogIndex(ref host, view)
        let events = unwrap view.logNavigation.events
        Swag.require(view.logNavigation.index.limited and events.rows.count == 5000)
        Swag.require(events.status.text() == Format.toString(PlainText.texts().ui_LogEventLimit, 5000))
    }

    let plain = Testing.tempFilePath("scope-log-plain-", ".log")
    defer discard catch File.delete(plain)
    expect File.writeAllText(plain, "Compiling the sources\nLinking the program\n")
    var host: Testing.HeadlessHost
    defer host.shutdown()
    let view   = openLog(ref host, plain)
    let window = assume cast(*ViewerWindow, view.ancestorByType!{ViewerWindow}())
    runCommand(window, "scope.text.log.show")
    completeLogIndex(ref host, view)
    Swag.require(view.logNavigation.events!.status.text() == PlainText.texts().ui_LogNoEvents)
    Swag.require(Utf8.contains(view.editor.text(), "Linking the program"))
}

// Opening at the end shows the last lines of a log, survives a restart, and leaves other text alone.
#test
{
    let previous = PlainText.opensLogsAtEnd()
    defer PlainText.setOpensLogsAtEnd(previous)
    PlainText.setOpensLogsAtEnd(false)
    var source: String
    for index in 6000_u64
    {
        source += Format.toString("2024-05-01 10:00:00 INFO record %{04}\n", index)
    }

    source += "2024-05-01 10:00:09 ERROR last record"
    let fileName = Testing.tempFilePath("scope-log-tail-", ".log")
    defer discard catch File.delete(fileName)
    expect File.writeAllText(fileName, source)
    let other = Testing.tempFilePath("scope-log-tail-", ".txt")
    defer discard catch File.delete(other)
    expect File.writeAllText(other, source)
    var state: String
    scope
    {
        var host: Testing.HeadlessHost
        defer host.shutdown()
        let view   = openLog(ref host, fileName)
        let window = assume cast(*ViewerWindow, view.ancestorByType!{ViewerWindow}())
        Swag.require(view.residentStart == 0 and view.currentByteOffset() == 0)
        runCommand(window, "scope.text.log.openAtEnd")
        Swag.require(PlainText.opensLogsAtEnd())
        state = saveViewerState(window)
    }

    PlainText.setOpensLogsAtEnd(false)
    var host: Testing.HeadlessHost
    host.setup(1000, 640)
    defer host.shutdown()
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    loadViewerState(window, state.toSlice())
    Swag.require(PlainText.opensLogsAtEnd())
    window.queueFile(fileName, remember: false)
    completeQueuedViewerFile(ref host, window)
    let view = assume cast(*PlainText.Panel, window.currentView)
    completeTextReads(ref host, view)
    Swag.require(view.residentStart > 0 and view.currentByteOffset() == source.count)
    Swag.require(Utf8.contains(view.editor.text(), "last record"))
    runCommand(window, "scope.text.log.previousEvent")
    completeLogIndex(ref host, view)
    completeTextReads(ref host, view)
    Swag.require(view.editor.selectedText() == "2024-05-01 10:00:00 INFO record 5999", view.editor.selectedText())

    window.queueFile(other, remember: false)
    completeQueuedViewerFile(ref host, window)
    let text = assume cast(*PlainText.Panel, window.currentView)
    completeTextReads(ref host, text)
    Swag.require(text.residentStart == 0 and not text.logNavigation.events)
}

// A JSON record states its level, time and message in members, in any order.
#test
{
    const Source = "{\"level\":\"warn\",\"time\":\"2024-05-01T10:00:01.250Z\",\"msg\":\"slow \\\"disk\\\"\"}\n{\"ts\":1714557602,\"ctx\":{\"level\":\"debug\",\"tags\":[\"}\"]},\"severity\":\"ERROR\",\"message\":\"failed\"}\n{\"time\":1714557603500,\"level\":30,\"msg\":\"ready\"}\n{\"name\":\"no event\"}\n"
    let fileName = Testing.tempFilePath("scope-log-json-", ".log")
    defer discard catch File.delete(fileName)
    discard expect File.writeAllText(fileName, Source)

    var host: Testing.HeadlessHost
    let view = openLog(ref host, fileName)
    defer host.shutdown()
    let window = assume cast(*ViewerWindow, view.ancestorByType!{ViewerWindow}())
    Swag.require(window.runCommand(ViewerCommands.Outline))
    completeLogIndex(ref host, view)
    let list = view.logNavigation.events!.list
    Swag.require(list.lineCount() == 3)
    Swag.require(cellText(list, 0, 1) == "warn" and cellText(list, 1, 1) == "ERROR" and cellText(list, 2, 1) == "30")
    Swag.require(cellText(list, 0, 2) == "slow \\\"disk\\\"" and cellText(list, 2, 2) == "ready")
    Swag.require(Utf8.contains(cellText(list, 1, 0), "10:00:02") and Utf8.contains(cellText(list, 2, 0), "10:00:03"))
}
