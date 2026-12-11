#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Viewers

const ErrorLine = "2015-10-18 18:04:11,034 ERROR A worker reported that the container was absent when allocating capacity. This event is long enough to wrap across multiple visible lines in the ordinary text viewer."
const InfoLine  = "2015-10-18 18:04:12,400 INFO retry scheduled"
const FatalLine = "[2015-10-18 18:04:14.500][FATAL] The allocator stopped after failing to contact another worker. The message wraps across the display while the source records just one event and one authored line."

func sampleLog()->String
{
    return Format.toString("2015-10-18 18:01:47,978 INFO Le nœud est prêt\r\n2015-10-18 18:04:10,001 WARN slow\r\n%\r\n  at worker.run()\r\nplain context\r\n%\r\n%\r\nTRACE sampling", ErrorLine, InfoLine, FatalLine)
}

// Log labels belong to a timestamp/level prefix and continuations keep the original byte range.
#test
{
    let source   = sampleLog()
    let document = PlainText.LogDocument.parse(source)
    Swag.require(not document.truncated and document.events.count == 7)
    let events = ref document.events
    Swag.require(events[0].severity == .Info and events[1].severity == .Warning)
    Swag.require(events[2].startOffset == source.indexOf(ErrorLine) and events[2].line == 3)
    Swag.require(events[2].severity == .Error and events[2].timestamp == "2015-10-18 18:04:11,034")
    let errorEnd = source.indexOf("plain context") - 2
    Swag.require(events[2].endOffset == errorEnd, Format.toString("end %, expected %", events[2].endOffset, errorEnd))
    Swag.require(document.eventText(ref events[2]) == source[events[2].startOffset until errorEnd])
    Swag.require(not events[3].recognized and events[4].line == 6)
    Swag.require(events[5].severity == .Fatal and events[6].severity == .Trace)
    Swag.require(document.eventInDirection(events[2].endOffset, forward: true, errorsOnly: true) == ref events[5])
    Swag.require(document.eventInDirection(events[5].endOffset, forward: false, errorsOnly: true) == ref events[2])
    Swag.require(document.eventInDirection(events[2].startOffset, forward: true, errorsOnly: false) == ref events[4])
    let capped = PlainText.LogDocument.parse(source, eventLimit: 2)
    Swag.require(capped.truncated and capped.events.count == 2)
}

func runLogCommand(window: *ViewerWindow, title, id: string)
{
    window.lens.open(title)
    Swag.require(window.lens.chosenEntry()!.bindId == id)
    window.lens.runChosen()
}

// The first Lens command loads a fixed UTF-8 index. Later commands keep source spellings and
// coordinates, including BOM and CRLF, and stop using an index when its file version changes.
#test
{
    let sample  = sampleLog()
    let fatalAt = sample.indexOf(FatalLine)
    var filler: String
    for 1600
    {
        filler += "2015-10-18 18:01:46,123 INFO ordinary record between two seek targets\r\n"
    }

    var source = String.from(filler)
    source += sample[until fatalAt]
    source += filler
    source += sample[fatalAt to]
    let fileName = Testing.tempFilePath("scope-log-errors-", ".log")
    defer discard catch File.delete(fileName)
    discard expect File.writeAllText(fileName, source, .Utf8, includeBom: true)
    var host: Testing.HeadlessHost
    host.setup(920, 680)
    defer host.shutdown()
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.queueFile(fileName, remember: false)
    completeQueuedViewerFile(ref host, window)
    Swag.require(window.choices[window.activeChoiceIndex].key == PlainText.ViewerKey)
    let view  = assume cast(*PlainText.Panel, window.currentView)
    let index = ref view.logNavigation
    Swag.require(not index.load.started and not index.loaded)
    let firstOffset = source.indexOf(ErrorLine) + 3
    Swag.require(view.residentEnd < firstOffset)

    let text = PlainText.texts()
    runLogCommand(window, text.ui_NextLogError, "scope.text.log.nextError")
    index.load.task.wait()
    host.pump()
    completeTextReads(ref host, view)
    Swag.require(index.loaded and index.failure.kind == .None and index.start == 3)
    Swag.require(view.editor.selectedText() == ErrorLine)
    Swag.require(view.lensHistory.back() == firstOffset)
    Swag.require(view.currentByteOffset() == firstOffset + ErrorLine.count)

    runLogCommand(window, text.ui_NextLogError, "scope.text.log.nextError")
    completeTextReads(ref host, view)
    Swag.require(view.editor.selectedText() == FatalLine)
    runLogCommand(window, text.ui_PreviousLogError, "scope.text.log.previousError")
    completeTextReads(ref host, view)
    Swag.require(view.editor.selectedText() == ErrorLine)
    runLogCommand(window, text.ui_NextLogEvent, "scope.text.log.nextEvent")
    completeTextReads(ref host, view)
    Swag.require(view.editor.selectedText() == InfoLine)
    runLogCommand(window, text.ui_PreviousLogEvent, "scope.text.log.previousEvent")
    completeTextReads(ref host, view)
    Swag.require(view.editor.selectedText() == ErrorLine)

    let historyCount = view.lensHistory.count
    discard expect File.writeAllText(fileName, Format.toString("%\r\nINFO later", source), .Utf8, includeBom: true)
    runLogCommand(window, text.ui_NextLogError, "scope.text.log.nextError")
    Swag.require(index.notice and view.lensHistory.count == historyCount)
}

// Non-UTF-8 source keeps the normal text route and explains the unavailable jump commands.
#test
{
    let fileName = Testing.tempFilePath("scope-log-legacy-", ".log")
    defer discard catch File.delete(fileName)
    discard expect File.writeAllText(fileName, "INFO Anfang\nERROR Ende", .Utf16Le, includeBom: true)
    var host: Testing.HeadlessHost
    host.setup(720, 500)
    defer host.shutdown()
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.queueFile(fileName, remember: false)
    completeQueuedViewerFile(ref host, window)
    let view = assume cast(*PlainText.Panel, window.currentView)
    Swag.require(view.encoding == .Utf16Le and Utf8.contains(view.editor.text(), "ERROR Ende"))
    let text    = PlainText.texts()
    var results = Testing.lensResults(text.ui_NextLogError)
    var entries = Viewer.LensEntries.create(ref results, text.ui_Name, host.theme)
    view.describeLens(ref entries)
    var count = 0
    for section in results.sections where section
    {
        for row in section.entries where row.bindId == "scope.text.log.nextError"
        {
            Swag.require(row.disabled and row.detail == text.ui_LogEncoding)
            count += 1
        }
    }

    Swag.require(count == 1 and not view.logNavigation.load.started)
}
