#global internal
#global namespace Viewers.PlainText

using Core, Gui

// Names a severity group in the language of the application.
func logGroupName(group: LogGroup)->string
{
    let text = texts()
    switch group
    {
    case .All:         return text.ui_LogAll
    case .Errors:      return text.ui_LogErrors
    case .Warnings:    return text.ui_LogWarnings
    case .Information: return text.ui_LogInformation
    case .Details:     return text.ui_LogDetails
    case .Unlabelled:  return text.ui_LogUnlabelled
    }
}

// Where the first line of a listed event stands in the file.
private struct LogHeadingSpan
{
    offset: u64
    length: u64
}

// The words of a listed event, as its source spells them.
private struct LogHeading
{
    line:     String
    severity: String
    message:  String
}

// The recognized events of a log, listed beside its text and narrowed to one severity group, and
// to one period of their distribution over time.
//
// The list keeps the positions of its events, never their words: only the rows on screen read
// their first line, on a worker, from the exact version the index describes.
struct LogEvents
{
    using wnd: Wnd

    const Id = "scope.text.log.events"

    late
    {
        view:   *Panel
        toggle: *IconButton
        groups: *ComboBox
        status: *Label
        list:   *ListCtrl

        histogram: *LogHistogram
        period:    *Label          // What the histogram shows at the pointer, at the chosen period, or overall.
        allTimes:  *IconButton     // Leaves the narrowed time range; hidden without one.
    }

    group:   LogGroup
    range:   LogTimeRange     // Times listed, or empty for every event.
    counts:  [LogGroups.count] u64     // Events read so far in each group.
    rows:    Array!{u32}      // Index of each listed event.
    taken:   u64              // Events of the index already counted and filtered.
    marking: bool             // Whether the selection follows the text instead of moving it.

    headings:     Array!{LogHeading}
    headingFirst: u32     // Row of the first heading kept.
    load:         Viewer.BackgroundLoad!{Array!{LogHeading}}
    loadSpans:    Array!{LogHeadingSpan}     // Borrowed by the worker while `load` is pending.
    loadFirst:    u32
    loadStale:    bool     // Whether the rows changed under the pending load.
}

impl LogEvents
{
    private const PanelWidth    = 360.0_f32
    private const TimeWidth     = 72.0_f32
    private const SeverityWidth = 60.0_f32

    // Rows read ahead on each side of the ones on screen.
    private const HeadingMargin = 16_u32

    // Creates the closed event list of `view` in the outline lane of its document.
    func create(host: Viewer.Host, view: *Panel)->*LogEvents
    {
        let theme = host.contentParent().theme()
        let side  = host.createSidePanel(PanelWidth,
                                         theme.icon(.Outline, themeActionIconSize(ref theme.metrics)),
                                         texts().ui_LogEvents,
                                         ground: false,
                                         placement: .Left)
        side.toggle.id = OutlineToggleId

        with let result = Wnd.create!{LogEvents}(side.content, LogEvents.Id)
        {
            .dockStyle       = .Center
            .backgroundStyle = .Transparent
            .padding         = {0, 8, 8, 8}
            .view            = view
            .toggle          = side.toggle
        }

        result.toggle.sigCheckedChanged += func|panel = result|(button)
        {
            if button.isChecked
            {
                panel.view.readLogEvents()
                panel.refresh()
                panel.markReading()
            }
        }

        let height = themeCompactButtonSize(result.themeMetrics())
        with result.groups = ComboBox.create(result, {0, 0, 0, height}, "scope.text.log.groups")
        {
            .dockStyle  = .Top
            .sigChanged += func|panel = result|(_, index)
            {
                panel.view.sendCommand!{LogEventsOptions}(LogEventsCommand, {severity: LogGroups[index]})
            }
        }

        with result.status = Label.create(result, "", {}, "scope.text.log.status", .WordWrap | .AutoHeight | .SecondaryText)
        {
            .dockStyle = .Top
            .margin.y  = 8
        }

        result.createTimeline()
        result.createList()
        result.hookPointer()
        result.retranslate()
        return result
    }

    private mtd createTimeline()
    {
        with .histogram = LogHistogram.create(me)
        {
            .sigHovered += func|panel = me|(_)
            {
                panel.refreshPeriod()
            }

            .sigZoom += func|panel = me|(_)
            {
                panel.view.sendCommandEvent(LogZoomCommand)
            }

            .sigChoose += func|panel = me|(_, time)
            {
                panel.view.sendCommand!{LogTimeOptions}(LogTimeCommand, {time: logTimeText(time)})
            }
        }

        with .period = Label.create(me, "", {}, "scope.text.log.period", .WordWrap | .AutoHeight | .SecondaryText)
        {
            .dockStyle = .Top
            .margin.y  = 4
            .setTextAlignment(.Left, .Top)
            .hide()
        }

        with .allTimes = IconButton.createQuiet(me, "scope.text.log.leaveRange", menu: false)
        {
            .dockStyle  = .Top
            .margin.y   = 4
            .sigPressed += func|panel = me|(_) { panel.view.sendCommandEvent(LogAllTimesCommand) }
            .hide()
        }
    }

    private mtd createList()
    {
        with .list = ListCtrl.createMultiColumns(me, {}, "scope.text.log.list")
        {
            .dockStyle       = .Center
            .margin.y        = 8
            .backgroundStyle = .Transparent
            .listView.backgroundStyle = .Transparent
            .setFirstColumnIconMargin(false)
            .updateFlags(.HotTrack | .Ellipsis | .PreserveSelectionOnEmptyClick)
            .scrollWnd.updateFlags(.DisableHorizontal)
            .header.form = .Transparent
            .header.updateFlags(remove: .Clickable | .Separators)
            .addColumn("", TimeWidth)
            .addColumn("", SeverityWidth)
            .addColumn("")
            .onFillVirtualLine = func(list, line, index)
            {
                if line
                {
                    list.ancestorByType!{LogEvents}()!.fillRow(line, index)
                }
            }

            .scrollWnd.sigScrollPositionChanged += func|panel = me|(_, _, _)
            {
                panel.readHeadings()
            }

            .sigSelectionChanged += func|panel = me|(_)
            {
                panel.revealSelected()
            }

            .setVirtualCount(0)
        }
    }

    // Follows the width of the lane, and shows a whole first line over a row that shortens it.
    private mtd hookPointer()
    {
        .list.listView.hookOnEvent = func|panel = me|(_, evt)
        {
            if evt is ResizeEvent
            {
                panel.fitColumns()
                panel.readHeadings()
            }
            else if evt is MouseEvent as mouse where mouse.kind == .Move
            {
                let heading = panel.headingAt(panel.list.rowAt(mouse.surfacePos))
                panel.list.listView.toolTip = heading ? heading.line.toString() : ""
            }

            return false
        }
    }

    private mtd fitColumns()
    {
        // The header adds its own insets to the widths it is given, so the room they take is measured.
        let taken = .list.header.contentWidth() - .list.header.itemWidthForColumn(2)
        .list.setColumnWidth(2, Math.max(.list.listView.paddedClientRect().width - taken, SeverityWidth))
    }

    mtd retranslate()
        where ends any Header.items
    {
        let text = texts()
        .toggle.toolTip = text.ui_LogEvents
        .list.header.itemAt(0).name.set(text.ui_LogTime)
        .list.header.itemAt(1).name.set(text.ui_LogSeverity)
        .list.header.itemAt(2).name.set(text.ui_LogMessage)
        .list.header.invalidate()
        .allTimes.setQuietText(text.ui_LogAllTimes)
        .refresh()
        .refreshPeriod()
    }

    // Forgets every row: the index starts again.
    mtd restart()
    {
        .range = {}
        .histogram.select({})
        .rebuildRows()
    }

    // Opens the list on `group`.
    mtd open(group: LogGroup)
    {
        if .group != group
        {
            .group = group
            .rebuildRows()
        }

        if not .toggle.isChecked
        {
            .toggle.setChecked(true)
            .toggle.sigCheckedChanged.call(.toggle)
            return
        }

        .view.readLogEvents()
        .refresh()
        .markReading()
    }

    // Shows what the index gained, how far it goes, and why it stops.
    mtd refresh()
    {
        if .takeEvents()
        {
            .refreshTimeline()
        }

        .refreshGroups()
        let status = .statusText()
        .status.setText(status)
        .status.show(not status.isEmpty())
        .applyLayout()
        .readHeadings()
    }

    // Counts and lists the events read since the last call, and returns whether there were any.
    private mtd takeEvents()->bool
    {
        let events = .view.logNavigation.index.events.toSlice()
        if .taken == events.count
        {
            return false
        }

        for index in .taken until events.count where .range.isEmpty() or .range.contains(events[index].time)
        {
            let event = ref events[index]
            for group in LogGroup where event.isIn(group)
            {
                .counts[cast(u64, group)] += 1
            }

            if event.isIn(.group)
            {
                .rows.add(cast(u32, index))
            }
        }

        .taken = events.count
        .list.updateVirtualCount(cast(u32, .rows.count))
        return true
    }

    private mtd rebuildRows()
    {
        for ref count in .counts
        {
            deref count = 0
        }

        .taken = 0
        .rows.clear()
        .headings.clear()
        .loadStale = .load.isPending()
        .marking   = true
        defer .marking = false
        .list.setVirtualCount(0)
        if not .takeEvents()
        {
            .histogram.setTimeline({})
        }
        else
        {
            .refreshTimeline()
        }
    }

    // Counts the listed events over time. A period whose bounds moved is no longer the chosen one.
    private mtd refreshTimeline()
    {
        let log      = ref .view.logNavigation.index
        let timeline = LogTimeline.build(log.events.toSlice(), .group, .range, .shortestPeriod())
        let index    = timeline.indexAt(.histogram.selected.start)
        if index == Swag.U64.Max or timeline.rangeOf(index) != .histogram.selected
        {
            .histogram.select({})
        }

        .histogram.setTimeline(timeline)
        .refreshPeriod()
    }

    // Dates without a year come with whole seconds, which nothing shorter can divide.
    private mtd const shortestPeriod()->u64 => .view.logNavigation.index.cursor.calendar == .Yearless ? 1000_u64 : 1_u64

    // Says what the period under the pointer holds, else the chosen one, else what a bar stands for.
    private mtd refreshPeriod()
    {
        let text     = texts()
        let timeline = ref .histogram.timeline
        let placed   = not timeline.buckets.isEmpty()
        .histogram.show(placed)
        .period.show(placed or timeline.unplaced != 0)
        .allTimes.show(not .range.isEmpty())

        var parts: Array!{String}
        let index = .histogram.hovered < timeline.buckets.count ? .histogram.hovered : timeline.indexAt(.histogram.selected.start)
        if index < timeline.buckets.count
        {
            let bucket = timeline.buckets[index]
            parts.add(.periodStartText(timeline.rangeOf(index).start))
            if bucket.errors
            {
                parts.add(Format.toString("% %", text.ui_LogErrors, bucket.errors))
            }

            if bucket.warnings
            {
                parts.add(Format.toString("% %", text.ui_LogWarnings, bucket.warnings))
            }

            if bucket.others
            {
                parts.add(Format.toString("% %", text.ui_LogOthers, bucket.others))
            }

            if not bucket.total()
            {
                parts.add(text.ui_LogEmptyPeriod)
            }
        }
        else
        {
            if placed
            {
                parts.add(Format.toString(text.ui_LogPeriod, periodText(timeline.width)))
            }

            if timeline.unplaced
            {
                parts.add(Format.toString(text.ui_LogUnplaced, timeline.unplaced))
            }
        }

        var words: String
        for part, at in parts
        {
            if at
            {
                words += " · "
            }

            words += deref part
        }

        .period.setText(words)
        .applyLayout()
    }

    // Names the start of a period as precisely as its width and the length of the log call for.
    private mtd periodStartText(time: u64)->String
    {
        const Second = 1000_u64
        const Day    = 24 * 60 * 60 * Second
        let timeline = ref .histogram.timeline
        let date     = Time.Timestamp.fromTicks(time * Time.TicksPerMillisecond).toDateTime()
        if timeline.start / Day == (timeline.start + timeline.buckets.count * timeline.width - 1) / Day
        {
            return date.toString(timeline.width < Second ? .TimeIsoMs : .TimeIso)
        }

        let text      = date.toString(timeline.width < Day ? .DateTimeIsoHm : .DateIso)
        let yearStart = .view.logNavigation.index.cursor.calendar == .Yearless ? "2000-".count : 0_u64
        return String.from(cast(string, text.toSlice()[yearStart to]))
    }

    mtd const canZoom()->bool
    {
        return not .histogram.selected.isEmpty() and .histogram.timeline.width > .shortestPeriod()
    }

    // Lists only the events of the chosen period, and divides it into shorter ones.
    mtd zoomTime()
        where ends any ListCtrl
    {
        if .canZoom()
        {
            // setRange writes the selection of the histogram.
            let selected = .histogram.selected
            .setRange(selected)
        }
    }

    mtd setRange(range: LogTimeRange)
        where ends any ListCtrl
    {
        .range = range
        .histogram.select({})
        .rebuildRows()
        .refresh()
        .markReading()
    }

    // Chooses the period that holds `time` and goes to its first listed event from there on.
    // Returns false when that period has none.
    mtd goToTime(time: u64)->bool
        where ends any Panel.children
    {
        let timeline = ref .histogram.timeline
        let index    = timeline.indexAt(time)
        if index == Swag.U64.Max
        {
            return false
        }

        let period = timeline.rangeOf(index)
        .histogram.select(period)
        .refreshPeriod()
        for row in .rows
        {
            let event = ref .view.logNavigation.index.events[row]
            if event.time >= time and event.time < period.end
            {
                .view.goToLogEvent(event.startOffset)
                return true
            }
        }

        return false
    }

    // Reads a time as this log writes its own, or returns [[NoLogTime]].
    mtd parseTime(argument: string)->u64
    {
        let prefix = LogPrefix.parse(argument)
        if prefix.calendar == .None
        {
            return NoLogTime
        }

        var date = prefix.date
        if prefix.calendar == .Yearless
        {
            // The nominal year is the first one that reaches the listed times.
            let timeline = ref .histogram.timeline
            date.year = Time.Timestamp.fromTicks(timeline.start * Time.TicksPerMillisecond).toDateTime().year
            let time = logTime(date)
            if time != NoLogTime and time + timeline.width > timeline.start
            {
                return time
            }

            date.year += 1
        }

        return logTime(date)
    }

    private mtd refreshGroups()
    {
        func caption(group: LogGroup, count: u64)->String => Format.toString("% · %", logGroupName(group), count)

        if .groups.items.isEmpty()
        {
            for group in LogGroup
            {
                .groups.addItem(caption(group, .counts[cast(u64, group)]))
            }
        }

        for group in LogGroup
        {
            .groups.items[cast(u64, group)]!.name.set(caption(group, .counts[cast(u64, group)]))
        }

        .groups.setSelectedIndex(cast(u32, .group), notify: false)
        .groups.invalidate()
    }

    private mtd statusText()->String
    {
        let text        = texts()
        let log         = ref .view.logNavigation
        let unavailable = .view.logAvailability()
        if unavailable.count
        {
            return unavailable
        }

        if log.failure.kind != .None
        {
            return .view.logFailureText()
        }

        if not .view.isLogIndexed()
        {
            let size = .view.fileSize - log.start
            let read = log.index.cursor.offset - Math.min(log.index.cursor.offset, log.start)
            return Format.toString("% · % %%", text.ui_LogReading, read * 100 / size)
        }

        if log.index.limited
        {
            return Format.toString(text.ui_LogEventLimit, log.index.events.count)
        }

        if log.index.events.isEmpty()
        {
            return text.ui_LogNoEvents
        }

        return .rows.isEmpty() ? String.from(text.ui_LogNoneInGroup) : String{}
    }

    private mtd headingAt(row: u32)->maybe *const LogHeading
    {
        return row >= .headingFirst and row - .headingFirst < .headings.count ? ref .headings[row - .headingFirst] : null
    }

    private mtd fillRow(line: *ListLine, row: u32)
    {
        let colors    = .themeColors()
        let event     = ref .view.logNavigation.index.events[.rows[row]]
        let heading   = .headingAt(row)
        with let time = line.setItem(0, logClockText(event.time))
        {
            .mono    = true
            .colorFg = colors.faintText
        }

        with let severity = line.setItem(1, heading ? heading.severity.toString() : "…")
        {
            .mono    = true
            .colorFg = event.isIn(.Errors) ? colors.critical : event.isIn(.Warnings) ? colors.caution : colors.faintText
        }

        line.setItem(2, heading ? heading.message.toString() : "…")
    }

    // Marks the listed event the text stands in, without moving the text.
    mtd mark(offset: u64)
        where ends any ListCtrl
    {
        let current = .view.logNavigation.index.lastStartingAt(offset)
        if current == Swag.U64.Max or
           .rows.isEmpty() or
           .taken != .view.logNavigation.index.events.count
        {
            return
        }

        var low  = 0_u64
        var high = .rows.count
        while low < high
        {
            let middle = low + (high - low) / 2
            if .rows[middle] <= current
            {
                low = middle + 1
            }
            else
            {
                high = middle
            }
        }

        .marking = true
        defer .marking = false
        if not low
        {
            .list.unselectAll()
            return
        }

        .list.setFocusedIndex(cast(u32, low - 1))
        .list.selectLine(cast(u32, low - 1))
        .list.ensureVisibleLine(cast(u32, low - 1))
    }

    private mtd markReading()
    {
        let offset = .view.currentByteOffset()
        if offset != Swag.U64.Max
        {
            .mark(offset)
        }
    }

    private mtd revealSelected()
    {
        if not .marking and .list.selectedLineCount() == 1 and .list.focusIndex < .rows.count
        {
            let event = ref .view.logNavigation.index.events[.rows[.list.focusIndex]]
            .view.sendCommand!{LogEventOptions}(LogEventCommand, {offset: event.startOffset})
        }
    }

    // Reads the first lines of the rows on screen when they are not known yet.
    private mtd readHeadings()
    {
        let first = .list.firstVisibleLineIndex()
        if .load.isPending() or not .toggle.isChecked or first >= .rows.count or .view.retiring
        {
            return
        }

        let end = .list.lastVisibleLineIndex() + 1
        if first >= .headingFirst and end <= .headingFirst + .headings.count
        {
            return
        }

        .loadFirst = first - Math.min(first, HeadingMargin)
        .loadStale = false
        .loadSpans.clear()
        for row in .loadFirst until Math.min(end + HeadingMargin, cast(u32, .rows.count))
        {
            let event = ref .view.logNavigation.index.events[.rows[row]]
            .loadSpans.add({event.startOffset, event.heading})
        }

        .load.start(func|panel = me|()->Array!{LogHeading} fail
        {
            return try readLogHeadings(panel.view.fileName, panel.view.fileIdentity, panel.loadSpans.toSlice())
        },
                    me)
    }

    mtd retire()->bool => .load.retire()
}

// Spells a time for the command that goes to it.
func logTimeText(time: u64)->String
{
    return Time.Timestamp.fromTicks(time * Time.TicksPerMillisecond).toDateTime().toString(.DateTimeIsoMs)
}

// Names the duration of a period in its largest whole unit.
private func periodText(width: u64)->String
{
    const Second = 1000_u64
    const Minute = 60 * Second
    const Hour   = 60 * Minute
    const Day    = 24 * Hour
    return width >= Day ? Format.toString(texts().ui_LogDays, width / Day) :
           width >= Hour ? Format.toString("% h", width / Hour) :
           width >= Minute ? Format.toString("% min", width / Minute) :
           width >= Second ? Format.toString("% s", width / Second) :
           Format.toString("% ms", width)
}

// Returns the time of day of an event, or nothing when its record states none.
func logClockText(time: u64)->String
{
    if time == NoLogTime
    {
        return ""
    }

    let date = Time.Timestamp.fromTicks(time * Time.TicksPerMillisecond).toDateTime()
    return date.toString(.TimeIso)
}

private func readLogHeadings(fileName, identity: string, spans: [..] const LogHeadingSpan)->Array!{LogHeading} fail
{
    var file    = try File.openReadRegular(fileName)
    let version = try file.version()
    if viewerFileIdentity(version) != identity
    {
        fail Errors.InvalidFormatError{texts().ui_LogChanged}
    }

    var result: #returntype
    var bytes:  [LogSlice.HeadingLimit] u8
    for span in spans
    {
        let content = bytes[until span.length]
        if not (try file.readExactAt(span.offset, content))
        {
            fail Errors.InvalidFormatError{texts().ui_LogChanged}
        }

        let line   = cast(string, content)
        let prefix = LogPrefix.parse(line)
        result.add({line: safeMediaText(line),
                    severity: line[prefix.severityStart until prefix.severityEnd],
                    message: safeMediaText(line[prefix.messageStart until prefix.messageEnd])})
    }

    if not version.sameVersion(try file.version())
    {
        fail Errors.InvalidFormatError{texts().ui_LogChanged}
    }

    return result
}

impl IWnd for LogEvents
{
    mtd impl onTaskEvent(evt: *TaskEvent)
    {
        if not .load.claim(evt)
        {
            evt.accepted = false
            return
        }

        var headings: Array!{LogHeading}
        let failure = .load.finish(ref headings)
        if not failure.isEmpty()
        {
            // The rows keep their times and positions; choosing one reports that the file changed.
            return
        }

        if not .loadStale
        {
            .headings     = #move headings
            .headingFirst = .loadFirst
            .list.listView.invalidate()
        }

        .readHeadings()
    }

    mtd impl onNotifyEvent(evt: *NotifyEvent)
    {
        if evt.kind == .LanguageChanged
        {
            .retranslate()
        }

        .wnd.IWnd.onNotifyEvent(evt)
    }
}
