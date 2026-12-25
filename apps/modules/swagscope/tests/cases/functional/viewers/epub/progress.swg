#global private

using Core, Gui, Viewers

func narratedBook(path: string, audio: [..] const u8)
{
    const Container = """<container><rootfiles><rootfile full-path="book.opf"/></rootfiles></container>"""
    const Package   = """
        <package><metadata/><manifest>
        <item id="chapter" href="Text/chapter.xhtml" media-type="application/xhtml+xml" media-overlay="overlay"/>
        <item id="overlay" href="Narration/chapter.smil" media-type="application/smil+xml"/>
        <item id="voice" href="Narration/voice.wav" media-type="audio/wav"/>
        <item id="style" href="style.css" media-type="text/css"/>
        </manifest><spine><itemref idref="chapter"/></spine></package>
        """
    const Chapter   = """
        <html><head><link rel="stylesheet" href="../style.css"/></head>
        <body><p id="phrase">Narrated passage</p></body></html>
        """
    const Overlay   = """
        <smil><body><seq><par><text src="../Text/chapter.xhtml#phrase"/>
        <audio src="voice.wav" clipBegin="125ms" clipEnd="1s"/></par></seq></body></smil>
        """
    let bytes = storedZipBytes([
        {name: "mimetype",               bytes: cast([..] const u8, "application/epub+zip")},
        {name: "META-INF/container.xml", bytes: cast([..] const u8, Container)},
        {name: "book.opf",               bytes: cast([..] const u8, Package)},
        {name: "Text/chapter.xhtml",     bytes: cast([..] const u8, Chapter)},
        {name: "style.css",              bytes: cast([..] const u8, "p { color: green }")},
        {name: "Narration/chapter.smil", bytes: cast([..] const u8, Overlay)},
        {name: "Narration/voice.wav",    bytes: audio}])
    discard expect File.writeAllBytes(path, bytes.toSlice())
}

// The chapter opens without narration. The playback cache belongs to the opened package revision.
#test
{
    var host: Testing.HeadlessHost
    let window = createFramedViewerWindow(ref host, true)
    let path   = Testing.tempFilePath("scope-epub-narration-", ".epub")
    defer discard catch File.delete(path)
    let audio = expect File.readAllBytes(scopeTestFixturePath("wav/sample.wav"))
    narratedBook(path, audio.toSlice())

    window.openFile(path, remember: false)
    completeQueuedViewerFile(ref host, window)
    window.stopTimer(ref window.fileWatchTimer)
    let view  = expect cast(*Epub.Panel, window.currentView)
    let book  = ref view.book
    let cue   = ref book.chapters[0].mediaOverlay.cues[0]
    let local = book.audioFile(cue.audioPath)
    Swag.require(cue.audioPath == "Narration/voice.wav" and
                 cue.fragment == "phrase" and
                 cue.clipBegin == 0.125 and
                 cue.clipEnd == 1)
    Swag.require(view.view != null and File.exists(Path.combine(book.root, book.chapters[0].path)))
    Swag.require(File.exists(Path.combine(book.root, "style.css")))
    Swag.require(not Directory.exists(book.root))
    Swag.require(not File.exists(local))
    Swag.require(book.needsAudio(cue.audioPath))
    expect book.materializeAudio(path, cue.audioPath)
    let extracted = expect File.readAllBytes(local)
    Swag.require(extracted.count == audio.count and
                 Memory.compare(extracted.storage(), audio.storage(), audio.count) == 0)
    Swag.require(not book.needsAudio(cue.audioPath))
    expect book.materializeAudio(path, cue.audioPath)

    // Force a cache miss, then change the source behind the open reader.
    expect book.resources.remove(local.toString()[book.root.count + 1 to])
    discard expect File.writeAllText(path, "replacement")
    view.sendCommandEvent("scope.epub.readAloud")
    Swag.require(view.overlayLoad.isPending())
    completeViewerBackgroundLoad(ref host, ref view.overlayLoad)
    Swag.require(view.overlayToast != null and view.view != null)
    Swag.require(not view.overlayPlaying and not File.exists(local))
}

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
                release.wait()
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
    entered.wait()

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
