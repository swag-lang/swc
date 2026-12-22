#global private

using Core, Gui, Viewers

func indexOf(source: string)->PlainText.LogIndex
{
    var index: #returntype
    let slice = PlainText.LogSlice.scan(index.cursor, source, last: true)
    index.append(ref slice)
    return index
}

func instant(text: string)->u64 => PlainText.logTime(PlainText.LogPrefix.parse(text).date)

// Runs a viewer command the way a menu, the lens or automation does.
func runTimeCommand(window: *ViewerWindow, id: string, argument: string = "")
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

// Every placed event is counted once in the period that holds it, and empty periods stay in place.
#test
{
    const Source = """2024-05-01 10:00:00,250 INFO ready
                      2024-05-01 10:00:00,900 WARN slow
                      2024-05-01 10:00:01,000 ERROR failed
                      DEBUG untimed
                      2024-05-01 10:00:09,000 FATAL stopped
                      2024-05-01 10:00:09,999 no level
                      Nov 23 08:15:30 another calendar"""
    let index    = indexOf(Source)
    let events   = index.events.toSlice()
    let timeline = PlainText.LogTimeline.build(events, .All, {})
    Swag.require(events.count == 7 and timeline.unplaced == 2)
    Swag.require(timeline.width == 200 and timeline.start == instant("2024-05-01 10:00:00.200"))
    Swag.require(timeline.buckets.count == 49 and timeline.maximum == 1)
    var total = 0_u64
    for bucket in timeline.buckets
    {
        total += bucket.total()
    }

    Swag.require(total == 5)
    Swag.require(timeline.buckets[0].others == 1 and
                 timeline.buckets[3].warnings == 1 and
                 timeline.buckets[4].errors == 1)
    Swag.require(timeline.occupiedFrom(4, forward: true) == timeline.indexAt(instant("2024-05-01 10:00:09")))
    Swag.require(timeline.occupiedFrom(4, forward: false) == 3 and timeline.occupiedFrom(0, forward: false) == Swag.U64.Max)
    Swag.require(timeline.occupiedFrom(Swag.U64.Max, forward: false) == 48 and timeline.occupiedFrom(Swag.U64.Max, forward: true) == 0)
    Swag.require(timeline.indexAt(timeline.start - 1) == Swag.U64.Max and timeline.indexAt(instant("2024-05-01 10:00:10")) == Swag.U64.Max)

    let errors = PlainText.LogTimeline.build(events, .Errors, {})
    Swag.require(errors.unplaced == 0 and errors.buckets[0].errors == 1 and errors.buckets.back().errors == 1)
    let details = PlainText.LogTimeline.build(events, .Details, {})
    Swag.require(details.buckets.isEmpty() and details.width == 0 and details.unplaced == 1)

    // A narrowed range divides itself further, and no span needs more than the limit.
    let second = timeline.rangeOf(4)
    let zoomed = PlainText.LogTimeline.build(events, .All, second)
    Swag.require(zoomed.width == 5 and zoomed.start == second.start and zoomed.buckets.count == 40)
    for text in ["2024-05-01 10:00:00.250", "2024-05-01 10:03:00", "2024-05-03 00:00:00", "2031-01-01 00:00:00", "9999-12-31 23:59:59"]
    {
        let wide = PlainText.LogTimeline.build(events, .All, {events[0].time, instant(text) + 1})
        Swag.require(wide.buckets.count > 0 and wide.buckets.count <= PlainText.LogTimeline.MaxBuckets, text)
        Swag.require(wide.rangeOf(wide.buckets.count - 1).contains(instant(text)), text)
    }
}

// Dates without a year keep their order across the turn of the year.
#test
{
    let index = indexOf("Dec 31 23:59:58 INFO one\nJan  1 00:00:01 INFO two\nDec 31 23:59:59 INFO late\nJan  1 00:00:02 INFO three\n2024-01-01 00:00:00 INFO dated")
    let times = ref index.events
    Swag.require(times[1].time == times[0].time + 3000)
    Swag.require(times[2].time == times[0].time + 1000)
    Swag.require(times[3].time == times[0].time + 4000)
    Swag.require(times[4].time == PlainText.NoLogTime)
}

// Choosing a bar selects the first source event of its period; zooming lists that period alone.
#test
{
    var source: String
    for minute in 60_u64
    {
        source += Format.toString("2024-05-01 10:%{02}:00 INFO tick\n", minute)
    }

    source += "2024-05-01 10:30:10 ERROR failed\n2024-05-01 10:30:20 WARN slow\nINFO untimed\n2024-05-01 12:00:00 INFO last"
    let fileName = Testing.tempFilePath("scope-log-time-", ".log")
    defer discard catch File.delete(fileName)
    expect File.writeAllText(fileName, source)
    var host: Testing.HeadlessHost
    host.setup(1000, 640)
    defer host.shutdown()
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.queueFile(fileName, remember: false)
    completeQueuedViewerFile(ref host, window)
    let view = assume cast(*PlainText.Panel, window.currentView)
    completeTextReads(ref host, view)
    Swag.require(not window.sendComputeCommandStateEvent("scope.text.log.zoomTime").accepted or
                 window.sendComputeCommandStateEvent("scope.text.log.zoomTime").disabled)
    runTimeCommand(window, "scope.text.log.show")
    let log = ref view.logNavigation
    log.load.task.wait()
    host.pump()
    discard host.render(ref host.surfaceWnd)

    let events    = unwrap log.events
    let histogram = events.histogram
    Swag.require(view.isLogIndexed() and events.rows.count == 64)
    Swag.require(histogram.isVisible() and
                 histogram.timeline.width == 2 * 60 * 1000 and
                 histogram.timeline.unplaced == 1)
    let overall = events.period.text()
    let untimed = Format.toString(PlainText.texts().ui_LogUnplaced, 1)
    Swag.require(Utf8.contains(overall, "2 min") and Utf8.contains(overall, untimed.toString()))

    // The pointer reads a bar and a press chooses it.
    let bar   = histogram.barRect(histogram.plotRect(), 15)
    let point = histogram.localToSurface(Math.Point{bar.horzCenter(), bar.vertCenter()})
    host.moveMouse(point)
    Swag.require(histogram.hovered == 15 and Utf8.startsWith(events.period.text(), "10:30:00"))
    host.click(point)
    host.pumpPostedEvents()
    completeTextReads(ref host, view)
    Swag.require(view.editor.selectedText() == "2024-05-01 10:30:00 INFO tick")
    Swag.require(histogram.selected == histogram.timeline.rangeOf(15) and events.list.focusIndex == 30)

    // The next occupied period skips the empty hour, and an empty one says so.
    runTimeCommand(window, "scope.text.log.goToTime", "--time=2024-05-01 10:58:00")
    histogram.setFocus()
    host.keyPress(.Right)
    host.pumpPostedEvents()
    completeTextReads(ref host, view)
    Swag.require(view.editor.selectedText() == "2024-05-01 12:00:00 INFO last")
    let count = view.lensHistory.count
    runTimeCommand(window, "scope.text.log.goToTime", "--time=2024-05-01 11:30:00")
    Swag.require(view.lensHistory.count == count and log.notice)
    runTimeCommand(window, "scope.text.log.goToTime", "--time=2025-01-01 00:00:00")
    Swag.require(view.lensHistory.count == count)
    runTimeCommand(window, "scope.text.log.goToTime", "--time=noon")
    Swag.require(view.lensHistory.count == count)

    runTimeCommand(window, "scope.text.log.goToTime", "--time=2024-05-01 10:30:00")
    runTimeCommand(window, "scope.text.log.zoomTime")
    Swag.require(events.rows.count == 4 and events.counts == [4_u64, 1, 1, 2, 0, 0])
    Swag.require(histogram.timeline.width == 2000 and
                 histogram.timeline.buckets.count == 60 and
                 events.allTimes.isLocallyVisible())
    runTimeCommand(window, "scope.text.log.show", "--severity=Errors")
    Swag.require(events.rows.count == 1 and
                 histogram.timeline.buckets[5].errors == 1 and
                 histogram.timeline.maximum == 1)
    runTimeCommand(window, "scope.text.log.allTimes")
    Swag.require(events.range.isEmpty() and events.rows.count == 1 and not events.allTimes.isLocallyVisible())

    // A double press narrows the list to its bar, down to periods nothing can divide.
    runTimeCommand(window, "scope.text.log.show", "--severity=All")
    discard host.render(ref host.surfaceWnd)
    let again   = histogram.barRect(histogram.plotRect(), 15)
    let pressed = histogram.localToSurface(Math.Point{again.horzCenter(), again.vertCenter()})
    host.click(pressed)
    host.doubleClick(pressed)
    host.pumpPostedEvents()
    completeTextReads(ref host, view)
    Swag.require(events.rows.count == 4 and events.range.end - events.range.start == 2 * 60 * 1000)
    for 8 where events.canZoom() or histogram.selected.isEmpty()
    {
        let start = PlainText.logTimeText(events.view.logNavigation.index.events[events.rows[0]].time)
        let time  = Format.toString("--time=%", start)
        runTimeCommand(window, "scope.text.log.goToTime", time)
        runTimeCommand(window, "scope.text.log.zoomTime")
    }

    Swag.require(events.rows.count == 1 and
                 histogram.timeline.width == 1 and
                 histogram.timeline.buckets.count <= PlainText.LogTimeline.MaxBuckets)
}
