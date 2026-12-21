#global private

using Core, Gui, Viewers

// The first slide is usable before the worker reads the next one.
#test
{
    let path = scopeTestFixturePath("pptx/slides.pptx")
    let name = path.toString()
    var task: Swag.Task!{bool}
    let self = ref task
    task.submit(func|self, name|()->bool
    {
        var first: String
        let publish = func|self, ref first|(page: *const Pptx.SlidePage, size: Math.Point)
        {
            if size.x > 0 and size.y > 0
            {
                first = page.readingHtml()
            }

            self.cancel()
        }

        let deck = catch Pptx.Presentation.load(name, publishFirst: publish) { return false }
        return Utf8.contains(first, "Opens first") and deck.slides.isEmpty()
    })

    Swag.require(expect task.take())
}

// Each package reader retires a cancelled load without publishing a new deck or an error.
#test
{
    let fixtures: [4] {path: string, load: func(string)->Pptx.Presentation fail} = [
        {"pptx/sample.pptx", ref Pptx.loadPresentationFile},
        {"odp/sample.odp",   ref Odp.load},
        {"odg/sample.odg",   ref Odg.load},
        {"fodg/sample.fodg", ref Odg.load}]
    for fixture in fixtures
    {
        let file         = scopeTestFixturePath(fixture.path)
        let path: string = file
        let load         = fixture.load
        var task: Swag.Task!{bool}
        let self         = ref task
        task.submit(func|self, path, load|()->bool
        {
            self.cancel()
            let presentation = catch load(path) { return false }
            return presentation.slides.isEmpty()
        })

        Swag.require(expect task.take(), fixture.path)
    }
}

// The shared host names package indexing and releases the overlay when another viewer replaces it.
#test
{
    if Swag.workerCount() < 2
    {
        return
    }

    var host: Testing.HeadlessHost
    let window  = framedViewerWindow(ref host, scopeTestFixturePath("pptx/sample.pptx"), false)
    let view    = assume cast(*Pptx.Panel, window.currentView)
    let session = ref window.instances[window.activeChoiceIndex]
    let report  = unwrap session.readLoadingProgress
    let overlay = unwrap session.needsLoadingOverlay
    defer host.shutdown()
    Swag.require(not overlay())

    var entered = Sync.Event.create()
    var release = Sync.Event.create()
    var cancelled: u32
    view.load.start(func|ref entered, ref release, ref cancelled|()->Pptx.Presentation fail
    {
        entered.signal()
        discard try release.waitFor(5_s)
        if Swag.isCancelled()
        {
            Atomic.set(ref cancelled, 1)
        }

        return {}
    },
                    view)
    defer release.signal()
    Swag.require(expect entered.waitFor(5_s))
    window.updateLoadingIndicator()
    expireViewerLoadingDelay(window)
    Swag.require(overlay() and report().phase == .IndexingDocument and report().percent == -1)
    Swag.require(window.loadingOverlay.detail.text() == "Reading document structure")

    window.openFile(scopeTestFixturePath("md/sample.md"), remember: false)
    host.fireTimer(window.startupTimer)
    window.choiceLoad.task.wait()
    host.pump()
    Swag.require(window.awaitingRetirement and view.load.task.isCancelled())
    release.signal()
    completeQueuedViewerFile(ref host, window)
    Swag.require(Atomic.get(ref cancelled) == 1 and not window.loadingOverlay.isLocallyVisible())
    Swag.require(window.choices[window.activeChoiceIndex].key == "markdown")
}
