#global private

using Core, Gui, Viewers

func appendLog(fileName, text: string)
{
    var stream = expect File.open(fileName, .Open, .Write, .Read)
    expect stream.seek(.End, 0)
    Swag.require((expect stream.write(text)) == text.count)
}

func observeWatch(watch: *ViewerFileWatch, fileName: string)->ViewerFileWatch.Change
{
    Swag.require(watch.poll(fileName, verifyAppend: true) == .None)
    watch.load.task.wait()
    return watch.poll(fileName, verifyAppend: true)
}

// Growth of the same file is an append only when all the previous bytes survive.
#test
{
    let file = Testing.tempFilePath("scope-log-prefix-", ".log")
    defer discard catch File.delete(file)
    const Start = "INFO a source prefix\n"
    writeReloadFile(file, Start)
    var watch: ViewerFileWatch
    watch.reset(ViewerFileWatch.observe(file))
    Swag.require(observeWatch(ref watch, file) == .None)
    Swag.require(watch.current.prefixSize == Start.count)

    appendLog(file, "INFO an appended line\n")
    Swag.require(observeWatch(ref watch, file) == .None)
    Swag.require(observeWatch(ref watch, file) == .Appended)

    writeReloadFile(file, "INFO another source prefix was rewritten in place\n")
    Swag.require(observeWatch(ref watch, file) == .None)
    Swag.require(observeWatch(ref watch, file) == .Grew)

    let replacement = Testing.tempFilePath("scope-log-replaced-", ".log")
    defer discard catch File.delete(replacement)
    writeReloadFile(replacement, Format.toString("%INFO a different file contains the original prefix\n", Start))
    expect File.move(file, replacement)
    Swag.require(observeWatch(ref watch, file) == .None)
    Swag.require(observeWatch(ref watch, file) == .Replaced)
}

func pollUntilLogReload(host: *Testing.HeadlessHost, window: *ViewerWindow)
{
    for _ in 8 where window.pendingFile.isEmpty()
    {
        pollFileWatch(host, window)
    }

    Swag.require(not window.pendingFile.isEmpty())
    completeQueuedViewerFile(host, window)
    Threading.waitUntil("the followed log to restore its position", func|host, window|()->bool
    {
        if not window.readingState.restoring
        {
            return true
        }

        let view = assume cast(*PlainText.Panel, window.currentView)
        completeTextReads(host, view)
        host.fireTimer(window.fileWatchTimer)
        discard host.render(ref host.surfaceWnd)
        return not window.readingState.restoring
    })

    Swag.require(not window.readingState.restoring)
}

// The named action follows a verified append at the tail and respects a reader who scrolls away.
#test
{
    let file = Testing.tempFilePath("scope-log-follow-", ".log")
    defer discard catch File.delete(file)
    var original: String
    for _ in 180
    {
        original += "2025-06-02 08:00:00 INFO sample collected\n"
    }

    writeReloadFile(file, original)
    var host: Testing.HeadlessHost
    let window = createFramedViewerWindow(ref host, false)
    defer host.shutdown()
    window.openFile(file, remember: false)
    completeQueuedViewerFile(ref host, window)
    let initial = assume cast(*PlainText.Panel, window.currentView)
    Swag.require(initial.canFollowLog() and not initial.followLog)
    window.lens.open(PlainText.texts().ui_FollowLog)
    Swag.require(window.lens.chosenEntry()!.bindId == "scope.text.log.follow")
    window.lens.runChosen()
    completeTextReads(ref host, initial)
    discard host.render(ref host.surfaceWnd)
    Swag.require(initial.followsLogTail())
    for _ in 8 where window.fileWatch.current.prefixSize != original.count
    {
        pollFileWatch(ref host, window)
    }

    Swag.require(window.fileWatch.current.prefixSize == original.count)
    appendLog(file, "INFO new tail record\n")
    pollUntilLogReload(ref host, window)
    let updated = assume cast(*PlainText.Panel, window.currentView)
    Swag.require(updated != initial and updated.followsLogTail())
    Swag.require(updated.currentByteOffset() == updated.fileSize)
    Swag.require(Utf8.contains(updated.editor.text(), "new tail record"))

    updated.editor.keyPressed(.Home, .Control)
    updated.editor.setScrollPosition({0, 0})
    discard host.render(ref host.surfaceWnd)
    Swag.require(updated.followLog and not updated.followsLogTail())
    let currentSize = updated.fileSize
    for _ in 8 where window.fileWatch.current.prefixSize != currentSize
    {
        pollFileWatch(ref host, window)
    }

    appendLog(file, "INFO another record arrived\n")
    pollUntilLogReload(ref host, window)
    let refreshed = assume cast(*PlainText.Panel, window.currentView)
    Swag.require(refreshed.followLog and not refreshed.followsLogTail())
    Swag.require(refreshed.editor.scrollPosition().y == 0)
}

// Logs that open at their end still keep the place of a reader when their file changes.
#test
{
    let previous = PlainText.opensLogsAtEnd()
    defer PlainText.setOpensLogsAtEnd(previous)
    PlainText.setOpensLogsAtEnd(true)
    let file = Testing.tempFilePath("scope-log-reload-", ".log")
    defer discard catch File.delete(file)
    var original: String
    for _ in 4000
    {
        original += "2025-06-02 08:00:00 INFO sample collected\n"
    }

    writeReloadFile(file, original)
    var host: Testing.HeadlessHost
    let window = createFramedViewerWindow(ref host, false)
    defer host.shutdown()
    window.openFile(file, remember: false)
    completeQueuedViewerFile(ref host, window)
    let initial = assume cast(*PlainText.Panel, window.currentView)
    completeTextReads(ref host, initial)
    Swag.require(initial.residentStart > 0 and initial.editor.scrollPosition().y > 0)

    initial.goToPosition("1")
    completeTextReads(ref host, initial)
    discard host.render(ref host.surfaceWnd)
    Swag.require(initial.residentStart == 0 and initial.editor.scrollPosition().y == 0)
    for _ in 8 where window.fileWatch.current.prefixSize != original.count
    {
        pollFileWatch(ref host, window)
    }

    appendLog(file, "INFO another record arrived\n")
    pollUntilLogReload(ref host, window)
    let updated = assume cast(*PlainText.Panel, window.currentView)
    completeTextReads(ref host, updated)
    Swag.require(updated != initial and updated.residentStart == 0 and updated.editor.scrollPosition().y == 0)
}
