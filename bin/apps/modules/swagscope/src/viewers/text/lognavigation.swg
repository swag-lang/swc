#global internal
#global namespace Viewers.PlainText

using Core, Gui

private const LogByteLimit    = 1024 * 1024_u64
private const LogEventLimit   = 32 * 1024_u64
private const LogHeadingLimit = 256_u64

private struct LogJump
{
    offset:     u64
    forward:    bool
    errorsOnly: bool
}

struct LogNavigation
{
    load:     Viewer.BackgroundLoad!{LogDocument}
    document: LogDocument
    failure:  Viewer.FailureDiagnostic
    request:  LogJump
    notice:   maybe *Toast
    start:    u64
    loaded:   bool
}

// Builds one bounded index for the exact version already opened by the text viewer.
private func indexLog(fileName, identity: string, start, size: u64)->LogDocument fail
{
    if size > LogByteLimit or start >= size
    {
        fail Errors.UnsupportedFormatError{texts().ui_LogByteLimit}
    }

    var file    = try File.openReadRegular(fileName)
    let version = try file.version()
    if version.size() != size or viewerFileIdentity(version) != identity
    {
        fail Errors.InvalidFormatError{texts().ui_LogChanged}
    }

    var bytes: Array!{u8}
    bytes.resize(size - start)
    if not try file.readExactAt(start, bytes.toSlice()) or not version.sameVersion(try file.version())
    {
        fail Errors.InvalidFormatError{texts().ui_LogChanged}
    }

    if not Utf8.isValid(bytes.toSlice())
    {
        fail Errors.InvalidFormatError{texts().ui_LogEncoding}
    }

    let document = LogDocument.parse(cast(string, bytes.toSlice()), eventLimit: LogEventLimit)
    if document.truncated
    {
        fail Errors.UnsupportedFormatError{texts().ui_LogEventLimit}
    }

    return document
}

impl Panel
{
    internal mtd const canFollowLog()->bool => Path.hasExtension(.fileName, ".log") and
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

    private mtd logAvailability()->string
    {
        if .fileSize > LogByteLimit
        {
            return texts().ui_LogByteLimit
        }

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

    internal mtd describeLogLens(entries: *Viewer.LensEntries)
    {
        if not Path.hasExtension(.fileName, ".log")
        {
            return
        }

        struct Command
        {
            title, id:  string
            forward:    bool
            errorsOnly: bool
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

        let commands: [4] Command = [{text.ui_NextLogEvent, "scope.text.log.nextEvent", true, false},
                                     {text.ui_PreviousLogEvent, "scope.text.log.previousEvent", false, false},
                                     {text.ui_NextLogError, "scope.text.log.nextError", true, true},
                                     {text.ui_PreviousLogError, "scope.text.log.previousError", false, true}]
        for command in commands
        {
            let forward = command.forward
            let errors  = command.errorsOnly
            let icon    = forward ? ThemeIcons.ChevronRight : ThemeIcons.ChevronLeft
            if let row = entries.add(command.title, icon, func|view = me, forward, errors|() { view.navigateLog(forward, errors) }, disabled: unavailable.count != 0, bindId: command.id)
            {
                row.detail     = unavailable
                row.monoDetail = false
            }
        }
    }

    private mtd navigateLog(forward, errorsOnly: bool)
    {
        let unavailable = .logAvailability()
        if unavailable.count
        {
            .showLogNotice(unavailable, .Failure)
            return
        }

        if viewerFileIdentity(.fileName) != .fileIdentity
        {
            .showLogNotice(texts().ui_LogChanged, .Failure)
            return
        }

        let index   = ref .logNavigation
        let current = .currentByteOffset()
        let origin  = current == Swag.U64.Max ? .residentStart : current
        index.request = {offset: origin - Math.min(origin, .contentStart), forward: forward, errorsOnly: errorsOnly}
        if index.load.isPending()
        {
            return
        }

        if index.loaded and index.start == .contentStart
        {
            .jumpToLogEvent()
            return
        }

        let size = .fileSize
        let from = .contentStart
        index.start = from
        index.load.start(func|view = me, from, size|()->LogDocument fail => try indexLog(view.fileName, view.fileIdentity, from, size), me)
    }

    internal mtd finishLogNavigation(evt: *TaskEvent)->bool
    {
        let index = ref .logNavigation
        if not index.load.claim(evt)
        {
            return false
        }

        index.failure = index.load.finishDiagnostic(ref index.document)
        index.loaded  = true
        if .encoding == .Utf8 and index.start == .contentStart
        {
            if viewerFileIdentity(.fileName) == .fileIdentity
            {
                .jumpToLogEvent()
            }
            else
            {
                .showLogNotice(texts().ui_LogChanged, .Failure)
            }
        }

        return true
    }

    private mtd jumpToLogEvent()
    {
        let index = ref .logNavigation
        if index.failure.kind != .None
        {
            let reason = index.failure.detail.isEmpty() ? texts().ui_LogUnavailable : index.failure.detail.toString()
            .showLogNotice(reason, .Failure)
            return
        }

        let {offset, forward, errorsOnly} = index.request
        let event = index.document.eventInDirection(offset, forward, errorsOnly)
        if not event
        {
            .showLogNotice(texts().ui_LogNoMatch, .None)
            return
        }

        let raw = index.document.eventText(event)
        var end = Math.min(Math.min(Utf8.indexOf(raw, "\n"), raw.count), LogHeadingLimit)
        if end and raw[end - 1] == '\r'
        {
            end -= 1
        }

        while end and end < raw.count and (raw[end] & 0xC0) == 0x80
        {
            end -= 1
        }

        index.notice?.hide()
        discard .revealLensDestination(index.start + event.startOffset, raw[until end], estimatedLine: event.line)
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
