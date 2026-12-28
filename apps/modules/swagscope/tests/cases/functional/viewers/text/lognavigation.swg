#global private

using Core, Gui, Viewers

const ErrorLine = "2015-10-18 18:04:11,034 ERROR A worker reported that the container was absent when allocating capacity. This event is long enough to wrap across multiple visible lines in the ordinary text viewer."
const InfoLine  = "2015-10-18 18:04:12,400 INFO retry scheduled"
const FatalLine = "[2015-10-18 18:04:14.500][FATAL] The allocator stopped after failing to contact another worker. The message wraps across the display while the source records just one event and one authored line."

func sampleLog()->String
{
    return Format.toString("2015-10-18 18:01:47,978 INFO Le nœud est prêt\r\n2015-10-18 18:04:10,001 WARN slow\r\n%\r\n  at worker.run()\r\nplain context\r\n%\r\n%\r\nTRACE sampling", ErrorLine, InfoLine, FatalLine)
}

func scanLog(source: string, base = 0_u64, eventLimit = Swag.U64.Max)->PlainText.LogIndex
{
    var index: #returntype
    index.cursor.offset = base
    let slice = PlainText.LogSlice.scan(index.cursor, source, last: true, eventLimit: eventLimit)
    index.append(ref slice)
    return index
}

// Log labels belong to a timestamp/level prefix and continuations keep the original byte range.
#test
{
    let source = sampleLog()
    let index  = scanLog(source)
    Swag.require(not index.limited and index.events.count == 6 and index.cursor.offset == source.count)
    let events = ref index.events
    Swag.require(events[0].severity == .Info and events[1].severity == .Warning)
    Swag.require(events[2].startOffset == source.indexOf(ErrorLine) and events[2].line == 3)
    Swag.require(events[2].severity == .Error and events[2].heading == ErrorLine.count)
    let errorEnd = source.indexOf("plain context") - 2
    Swag.require(events[2].endOffset() == errorEnd, Format.toString("end %, expected %", events[2].endOffset(), errorEnd))
    Swag.require(events[3].line == 6 and events[3].startOffset == source.indexOf(InfoLine))
    Swag.require(events[4].severity == .Fatal and events[5].severity == .Trace)
    Swag.require(index.eventInDirection(events[2].endOffset(), forward: true, group: .Errors) == ref events[4])
    Swag.require(index.eventInDirection(events[4].endOffset(), forward: false, group: .Errors) == ref events[2])
    Swag.require(index.eventInDirection(events[2].startOffset, forward: true, group: .All) == ref events[3])
    Swag.require(index.eventInDirection(source.count, forward: false, group: .Warnings) == ref events[1])
    Swag.require(index.eventInDirection(events[1].startOffset, forward: true, group: .Warnings) == null)
    Swag.require(index.lastStartingAt(events[3].startOffset - 1) == 2 and index.lastStartingAt(0) == 0)

    let capped = scanLog(source, eventLimit: 2)
    Swag.require(capped.limited and capped.events.count == 2 and capped.cursor.offset == events[2].startOffset)

    let prefix = PlainText.LogPrefix.parse(ErrorLine)
    Swag.require(ErrorLine[prefix.severityStart until prefix.severityEnd] == "ERROR")
    Swag.require(Utf8.startsWith(ErrorLine[prefix.messageStart to], "A worker reported"))
}

// Slices of any size leave the same events as one scan, including in lines longer than a slice.
#test
{
    let source   = sampleLog()
    let expected = scanLog(source, base: 3)
    for size in [1_u64, 7, 40, 64, 300]
    {
        var index: PlainText.LogIndex
        index.cursor.offset = 3
        while index.cursor.offset < source.count + 3
        {
            let at    = index.cursor.offset - 3
            let end   = Math.min(at + size, source.count)
            let slice = PlainText.LogSlice.scan(index.cursor, source[at until end], end == source.count)
            Swag.require(slice.cursor.offset > index.cursor.offset or end < source.count)
            index.append(ref slice)
        }

        // A cut inside a prefix can hide it, so only slices that hold every prefix agree.
        if size >= 40
        {
            Swag.require(index.events.count == expected.events.count, Format.toString("slices of %", size))
            for ref event, at in index.events
            {
                let other = ref expected.events[at]
                Swag.require(event.startOffset == other.startOffset and
                             event.endOffset() == other.endOffset() and
                             event.line == other.line and
                             event.time == other.time and
                             event.severity == other.severity,
                             Format.toString("event % in slices of %", at, size))
            }
        }
    }
}

// Each recognized format gives its severity and time; anything uncertain stays plain text.
#test
{
    func parse(line: string)->PlainText.LogPrefix => PlainText.LogPrefix.parse(line)

    const Alert   = "- 1117838570 2005.06.03 R02-M1-N0-C:J12-U11 2005-06-03-15.42.50.675872 R02-M1-N0-C:J12-U11 RAS KERNEL INFO cache parity error corrected"
    const Failure = "APPREAD 1117869872 2005.06.04 R04-M1-N4-I:J18-U11 2005-06-04-00.24.32.432192 R04-M1-N4-I:J18-U11 RAS APP FAILURE ciod: failed"
    let alert = parse(Alert)
    Swag.require(alert.severity == .Info and alert.calendar == .Dated)
    Swag.require(alert.date == Time.DateTime{2005, 6, 3, 15, 42, 50, 675})
    Swag.require(Alert[alert.messageStart to ] == "cache parity error corrected")
    Swag.require(parse(Failure).severity == .Error)

    let threaded = parse("2024-02-29T23:59:58.5Z [http nio-1] WARN  slow answer")
    Swag.require(threaded.severity == .Warning and threaded.date == Time.DateTime{2024, 2, 29, 23, 59, 58, 500})
    let syslog = parse("Nov  3 08:15:30 ERROR disk")
    Swag.require(syslog.severity == .Error and
                 syslog.calendar == .Yearless and
                 syslog.date.month == 11 and
                 syslog.date.day == 3)
    Swag.require(parse("2024-01-01 TRACE enter").severity == .Trace)

    // A date alone, or one that does not exist, places nothing in time.
    let dated = parse("2024-01-01")
    Swag.require(dated.isRecognized() and dated.calendar == .None)
    Swag.require(parse("2024-02-30 10:00:00 INFO x").calendar == .None)

    for line in ["", "Marching orders", "Failure to start", "errors were found", "2024-01-01 rotated", "2024-1-1 INFORMAL", "- 1117838570 2005.06.03 text",
                 "May be an error", "0x10 INFO", "[main] ERROR"]
    {
        Swag.require(not parse(line).isRecognized(), line)
    }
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
    for _ in 1600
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
    Swag.require(not index.load.started and index.index.events.isEmpty())
    let firstOffset = source.indexOf(ErrorLine) + 3
    Swag.require(view.residentEnd < firstOffset)

    let text = PlainText.texts()
    runLogCommand(window, text.ui_NextLogError, "scope.text.log.nextError")
    index.load.task.wait()
    host.pump()
    completeTextReads(ref host, view)
    Swag.require(view.isLogIndexed() and index.failure.kind == .None and index.start == 3)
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

    runLogCommand(window, text.ui_PreviousLogWarning, "scope.text.log.previousWarning")
    completeTextReads(ref host, view)
    Swag.require(view.editor.selectedText() == "2015-10-18 18:04:10,001 WARN slow")
    runLogCommand(window, text.ui_NextLogWarning, "scope.text.log.nextWarning")
    Swag.require(index.notice and view.editor.selectedText() == "2015-10-18 18:04:10,001 WARN slow")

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
