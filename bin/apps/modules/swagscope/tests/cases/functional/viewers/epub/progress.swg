#global private

using Core, Gui, Viewers

// Book opening reports monotonic work for local resources and finishes with a usable chapter.
#test
{
    var milestones: Array!{Viewer.LoadingProgress}
    let path = scopeTestFixturePath("epub/christmas-carol.epub")
    let book = expect Epub.Book.load(path, func|ref milestones|(progress) { milestones.add(progress) })
    Swag.require(book.chapters.count == 4 and milestones.count > 3)
    Swag.require(milestones[0].phase == .IndexingDocument and milestones[0].percent == -1)
    Swag.require(milestones[1].phase == .ExtractingResources and milestones[1].percent == 0)
    Swag.require(milestones[milestones.count - 1].percent == 100)
    for index in 2 until milestones.count
    {
        Swag.require(milestones[index].phase == .ExtractingResources)
        Swag.require(milestones[index].percent > milestones[index - 1].percent)
    }

    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, path, true)
    Swag.require(window.currentView is Epub.Panel)
    let read = unwrap window.instances[window.activeChoiceIndex].readLoadingProgress
    Swag.require(read().phase == .ExtractingResources and read().percent == 100)
    Swag.require(not window.loadingOverlay.isLocallyVisible())
}

// Replacing a book during extraction cancels its actual package reader and retires the wait.
#test
{
    if Swag.workerCount() < 2
    {
        return
    }

    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("epub/sample.epub"), true)
    Swag.require(window.currentView is Epub.Panel)
    let view = assume cast(*Epub.Panel, window.currentView)
    let path = scopeTestFixturePath("epub/christmas-carol.epub")
    let name = path.toString()

    var entered = Sync.Event.create()
    var release = Sync.Event.create()
    var stopped: u32
    view.load.start(func|view, name, ref entered, ref release, ref stopped|()->Epub.Book fail
    {
        let book = try Epub.Book.load(name, func|view, ref entered, ref release|(progress)
        {
            view.publishLoadingProgress(progress)
            if progress.phase == .ExtractingResources and
               progress.percent > 0 and
               progress.percent < 100
            {
                entered.signal()
                discard catch release.waitFor(5_s)
            }
        })

        if Swag.isCancelled() and book.root.isEmpty() and book.chapters.isEmpty()
        {
            Atomic.set(ref stopped, 1)
        }

        return book
    },
                    view)
    defer release.signal()
    Swag.require(expect entered.waitFor(5_s))

    window.updateLoadingIndicator()
    expireViewerLoadingDelay(window)
    let overlay = window.loadingOverlay
    Swag.require(overlay.isLocallyVisible() and overlay.progress.phase == .ExtractingResources)
    Swag.require(overlay.progress.percent > 0 and overlay.progress.percent < 100)
    var extracting = appStrings().ui_ExtractingResources
    if Utf8.endsWith(extracting, "…")
    {
        extracting = extracting[0 until extracting.count - "…".count]
    }
    else if Utf8.endsWith(extracting, "...")
    {
        extracting = extracting[0 until extracting.count - "...".count]
    }

    Swag.require(Utf8.startsWith(overlay.detail.text(), extracting))

    window.openFile(scopeTestFixturePath("md/sample.md"), remember: false)
    host.fireTimer(window.startupTimer)
    window.choiceLoad.task.wait()
    host.pump()
    Swag.require(window.awaitingRetirement and view.load.task.isCancelled())

    release.signal()
    completeQueuedViewerFile(ref host, window)
    Swag.require(Atomic.get(ref stopped) == 1 and not overlay.isLocallyVisible())
    Swag.require(window.choices[window.activeChoiceIndex].key == "markdown" and not (window.currentView is ViewerErrorView))
}
