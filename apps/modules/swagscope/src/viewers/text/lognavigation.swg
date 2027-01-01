#global internal
#global namespace Viewers.PlainText

using Core, Gui

// The first slice answers a jump near the start of a file at once; the next ones keep the number
// of handovers low in a large one.
private const LogFirstSliceSize = 256 * 1024_u64
private const LogSliceSize      = 4 * 1024 * 1024_u64

// A file whose beginning holds no recognized record is not read further for one.
private const LogProbeSize = LogSliceSize

// Events kept for one file, 32 bytes each.
func logEventLimit()->u64 => Hardware.itemShare(1024 * 1024_u64, 32)

const LogEventsCommand = "scope.text.log.show"
const LogEventCommand  = "scope.text.log.goToEvent"

const LogTimeCommand     = "scope.text.log.goToTime"
const LogZoomCommand     = "scope.text.log.zoomTime"
const LogAllTimesCommand = "scope.text.log.allTimes"

struct LogEventsOptions
{
    #[CommandLine.ArgParams(help: "Kind of events to list. Without it, every event is listed.")]
    severity: LogGroup
}

struct LogEventOptions
{
    #[CommandLine.ArgParams(help: "Position of the event in the file, in bytes.")]
    offset: u64
}

struct LogTimeOptions
{
    #[CommandLine.ArgParams(help: "Date and time, as the log writes them.")]
    time: String
}

private struct LogJump
{
    offset:  u64
    forward: bool
    group:   LogGroup
}

// The events of the log in view, read slice by slice only while something asks for them.
struct LogNavigation
{
    load:       Viewer.BackgroundLoad!{LogSlice}
    scanFrom:   LogCursor     // Where the slice being read starts; the worker borrows it.
    index:      LogIndex
    start:      u64     // First byte of the text the index was built from.
    eventLimit: u64
    failure:    Viewer.FailureDiagnostic
    request:    LogJump
    jumping:    bool     // Whether `request` still waits for events that are not read yet.
    notice:     maybe *Toast
    events:     maybe *LogEvents     // Event list beside the text; only a log has one.
}

// Reads the slice of a log that starts at `cursor`, in the exact version the text viewer opened.
private func readLogSlice(fileName, identity: string, cursor: LogCursor, start, size, eventLimit: u64)->LogSlice fail
{
    // Length of `bytes` without a character its end cuts in two.
    func wholeCharacters(bytes: [..] const u8)->u64
    {
        const LongestTail = 3_u64
        for back in 1 to Math.min(LongestTail, bytes.count)
        {
            let lead = bytes[bytes.count - back]
            if lead & 0xC0 == 0x80
            {
                continue
            }

            let width = lead >= 0xF0 ? 4_u64 : lead >= 0xE0 ? 3_u64 : lead >= 0xC0 ? 2_u64 : 1_u64
            return width > back ? bytes.count - back : bytes.count
        }

        return bytes.count
    }

    var file    = try File.openReadRegular(fileName)
    let version = try file.version()
    if version.size() != size or viewerFileIdentity(version) != identity
    {
        fail Errors.InvalidFormatError{texts().ui_LogChanged}
    }

    let sliceSize = cursor.offset == start ? LogFirstSliceSize : LogSliceSize
    let last      = size - cursor.offset <= sliceSize

    var bytes: Array!{u8}
    bytes.resize(Math.min(size - cursor.offset, sliceSize))
    if not try file.readExactAt(cursor.offset, bytes.toSlice()) or not version.sameVersion(try file.version())
    {
        fail Errors.InvalidFormatError{texts().ui_LogChanged}
    }

    let content = bytes.toSlice()[until last ? bytes.count : wholeCharacters(bytes.toSlice())]
    if not Utf8.isValid(content)
    {
        fail Errors.InvalidFormatError{texts().ui_LogEncoding}
    }

    return LogSlice.scan(cursor, cast(string, content), last, eventLimit)
}

impl Panel
{
    internal mtd const isLog()->bool => Path.hasExtension(.fileName, ".log")

    internal mtd const canFollowLog()->bool => .isLog() and
                                               .encoding == .Utf8 and
                                               .fileSize <= ViewerFileWatch.AppendVerificationLimit and
                                               not .fileIdentity.isEmpty()

    internal mtd followsLogTail()->bool
    {
        return .followLog and
               .residentEnd == .fileSize and
               not .pendingSeek and
               .editor.isSelectionEmpty() and
               .editor.scrollPosition().y + .editor.paddedClientRect().height >= .editor.scrollableClientRect().height - 1
    }

    private mtd toggleLogFollow()
    {
        if .canFollowLog()
        {
            .followLog = not .followLog
            if .followLog
            {
                .seekFileEnd()
            }
        }
    }

    internal mtd logAvailability()->string
    {
        if .encoding != .Utf8
        {
            return texts().ui_LogEncoding
        }

        if .fileSize <= .contentStart or .fileIdentity.isEmpty()
        {
            return texts().ui_LogUnavailable
        }

        return ""
    }

    // Reports whether every event this view will index is known.
    internal mtd isLogIndexed()->bool
    {
        let log  = ref .logNavigation
        let read = log.index.cursor.offset
        return log.failure.kind != .None or
               log.index.limited or
               read >= .fileSize or
               (log.index.events.isEmpty() and read >= .contentStart + LogProbeSize)
    }

    // Reads the next slice of the log while a jump or the open event list needs more events.
    internal mtd readLogEvents()
    {
        let log = ref .logNavigation
        if .retiring or log.load.isPending() or .logAvailability().count
        {
            return
        }

        // Another encoding moves the first byte of the text past a byte-order mark, or back to it.
        if log.start != .contentStart or not log.index.cursor.offset
        {
            log.start   = .contentStart
            log.failure = {}
            log.index   = {}
            log.index.cursor.offset = .contentStart
            log.events?.restart()
        }

        let wanted = log.jumping or (log.events?.toggle.isChecked orelse false)
        if not wanted or .isLogIndexed()
        {
            return
        }

        log.scanFrom = log.index.cursor
        let size  = .fileSize
        let limit = log.eventLimit - log.index.events.count
        log.load.start(func|view = me, size, limit|()->LogSlice fail
        {
            let navigation = ref view.logNavigation
            return try readLogSlice(view.fileName, view.fileIdentity, navigation.scanFrom, navigation.start, size, limit)
        },
                       me)
    }

    internal mtd describeLogLens(entries: *Viewer.LensEntries)
        where entries.invoke keeps me
    {
        if not .isLog()
        {
            return
        }

        struct Command
        {
            title, id: string
            forward:   bool
            group:     LogGroup
        }

        let text        = texts()
        let unavailable = .logAvailability()
        let follows     = .canFollowLog()
        if let row = entries.add(text.ui_FollowLog,
                                 .GoTo,
                                 func|view = me|() { view.toggleLogFollow() },
                                 checked: .followLog and follows,
                                 disabled: not follows,
                                 bindId: "scope.text.log.follow")
        {
            row.detail     = follows ? text.ui_LogFollowHint : text.ui_LogFollowLimit
            row.monoDetail = false
        }

        entries.add(text.ui_LogAtEnd,
                    .GoTo,
                    func() { setOpensLogsAtEnd(not opensLogsAtEnd()) },
                    checked: opensLogsAtEnd(),
                    bindId: "scope.text.log.openAtEnd")

        let commands: [6] Command = [{text.ui_NextLogEvent, "scope.text.log.nextEvent", true, .All},
                                     {text.ui_PreviousLogEvent, "scope.text.log.previousEvent", false, .All},
                                     {text.ui_NextLogError, "scope.text.log.nextError", true, .Errors},
                                     {text.ui_PreviousLogError, "scope.text.log.previousError", false, .Errors},
                                     {text.ui_NextLogWarning, "scope.text.log.nextWarning", true, .Warnings},
                                     {text.ui_PreviousLogWarning, "scope.text.log.previousWarning", false, .Warnings}]
        for command in commands
        {
            let forward = command.forward
            let group   = command.group
            let icon    = forward ? ThemeIcons.ChevronRight : ThemeIcons.ChevronLeft
            if let row = entries.add(command.title, icon, func|view = me, forward, group|() { view.navigateLog(forward, group) }, disabled: unavailable.count != 0, bindId: command.id)
            {
                row.detail     = unavailable
                row.monoDetail = false
            }
        }

        .describeLogEventCommands(entries)
    }

    private mtd describeLogEventCommands(entries: *Viewer.LensEntries)
    {
        if not .logNavigation.events
        {
            return
        }

        let list: *LogEvents = .logNavigation.events
        let text             = texts()
        let unavailable      = .logAvailability().count != 0
        entries.addArgumentCommand(LogEventsCommand,
                                   text.ui_ShowLogEvents,
                                   .Filter,
                                   func|list|(arguments)
                                   {
                                       var options: LogEventsOptions
                                       discard catch Commands.parse(ref options, arguments)
                                       {
                                           return
                                       }
                                       list.open(options.severity)
                                   },
                                   disabled: unavailable,
                                   argumentHelp: "Use severity: with All, Errors, Warnings, Information, Details or Unlabelled. Without it every event is listed.",
                                   argumentType: LogEventsOptions)
        entries.addArgumentCommand(LogEventCommand,
                                   text.ui_GoToLogEvent,
                                   .GoTo,
                                   func|view = me|(arguments)
                                   {
                                       var options: LogEventOptions
                                       let parsed = catch Commands.parse(ref options, arguments)
                                       {
                                           return
                                       }
                                       if parsed.isSet(ref options.offset)
                                       {
                                           view.goToLogEvent(options.offset)
                                       }
                                   },
                                   disabled: unavailable or .logNavigation.index.events.isEmpty(),
                                   list: false,
                                   argumentHelp: "Use offset: with the byte offset of an event read by the Log Events list.",
                                   argumentType: LogEventOptions)
        entries.addArgumentCommand(LogTimeCommand,
                                   text.ui_GoToLogTime,
                                   .GoTo,
                                   func|view = me|(arguments)
                                   {
                                       var options: LogTimeOptions
                                       discard catch Commands.parse(ref options, arguments)
                                       {
                                           return
                                       }
                                       view.goToLogTime(options.time)
                                   },
                                   disabled: unavailable or list.histogram.timeline.buckets.isEmpty(),
                                   list: false,
                                   argumentHelp: "Use time: with a date and time as the log writes them, such as 2024-05-01 10:00:00, inside the times listed by Log Events.",
                                   argumentType: LogTimeOptions)
        entries.add(text.ui_LogZoomTime,
                    .ZoomIn,
                    func|list|() { list.zoomTime() },
                    disabled: not list.canZoom(),
                    bindId: LogZoomCommand)
        entries.add(text.ui_LogAllTimes,
                    .ZoomOut,
                    func|list|() { list.setRange({}) },
                    disabled: list.range.isEmpty(),
                    bindId: LogAllTimesCommand)
        for group in LogGroup
        {
            let option = Viewer.enumOption("severity", group)
            entries.addInvocation(LogEventsCommand,
                                  [option.toString()],
                                  Format.toString("% · %", text.ui_LogEvents, logGroupName(group)),
                                  .Filter,
                                  checked: list.toggle.isChecked and list.group == group,
                                  disabled: unavailable)
        }
    }

    // Reports whether the file is still the version the index describes, and says so when it is not.
    private mtd verifyLogSource()->bool
    {
        if viewerFileIdentity(.fileName) == .fileIdentity
        {
            return true
        }

        .logNavigation.jumping = false
        .showLogNotice(texts().ui_LogChanged, .Failure)
        return false
    }

    private mtd navigateLog(forward: bool, group: LogGroup)
    {
        let unavailable = .logAvailability()
        if unavailable.count
        {
            .showLogNotice(unavailable, .Failure)
            return
        }

        if not .verifyLogSource()
        {
            return
        }

        let current = .currentByteOffset()
        .logNavigation.request = {offset: current == Swag.U64.Max ? .residentStart : current, forward: forward, group: group}
        .logNavigation.jumping = true
        .readLogEvents()
        .resolveLogJump()
    }

    // Selects one event of the list in its source.
    internal mtd goToLogEvent(offset: u64)
        where ends .children
    {
        let index = ref .logNavigation.index
        let found = index.lastStartingAt(offset)
        if found != Swag.U64.Max and index.events[found].startOffset == offset and .verifyLogSource()
        {
            .revealLogEvent(ref index.events[found])
        }
    }

    // Chooses a period of the timeline and selects its first listed event in the source.
    private mtd goToLogTime(argument: string)
    {
        let list = unwrap .logNavigation.events
        let time = list.parseTime(argument)
        if time == NoLogTime or not list.goToTime(time)
        {
            .showLogNotice(texts().ui_LogNoTime, .None)
        }
    }

    internal mtd finishLogNavigation(evt: *TaskEvent)->bool
    {
        let log = ref .logNavigation
        if not log.load.claim(evt)
        {
            return false
        }

        var slice: LogSlice
        log.failure = log.load.finishDiagnostic(ref slice)
        if log.failure.kind == .None and log.start == .contentStart
        {
            log.index.append(ref slice)
        }

        .resolveLogJump()
        .readLogEvents()
        log.events?.refresh()
        return true
    }

    // Answers the waiting jump as soon as the events read so far decide it.
    private mtd resolveLogJump()
    {
        let log = ref .logNavigation
        if not log.jumping
        {
            return
        }

        let {offset, forward, group} = log.request
        let decided = forward or log.index.cursor.offset > offset or .isLogIndexed()
        let event   = decided ? log.index.eventInDirection(offset, forward, group) : null
        if event
        {
            log.jumping = false
            if .verifyLogSource()
            {
                log.notice?.hide()
                .revealLogEvent(event)
            }

            return
        }

        if not .isLogIndexed()
        {
            if log.index.cursor.offset > log.start
            {
                .showLogNotice(texts().ui_LogReading, .None)
            }

            return
        }

        log.jumping = false
        if log.failure.kind != .None
        {
            .showLogNotice(.logFailureText(), .Failure)
        }
        else
        {
            .showLogNotice(texts().ui_LogNoMatch, .None)
        }
    }

    internal mtd logFailureText()->String
    {
        let detail = ref .logNavigation.failure.detail
        return detail.isEmpty() ? String.from(texts().ui_LogUnavailable) : deref detail
    }

    private mtd revealLogEvent(event: *const LogEvent)
    {
        discard .revealLensDestination(event.startOffset, estimatedLine: event.line, matchLength: event.heading)
        .logNavigation.events?.mark(event.startOffset)
    }

    private mtd showLogNotice(message: string, tone: ToastTone)
    {
        if not .logNavigation.notice
        {
            .logNavigation.notice = Toast.create(me, "scope.text.log.notice")
        }

        .logNavigation.notice.show(message, tone: tone)
    }
}
