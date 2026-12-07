#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Pixel, Viewers

// Exercise the history-to-player transition with native presentation, real playback time and
// repeated retirement. A loaded first frame alone does not cover later control invalidations.
#[Swag.TestTag("integration.application.journey")]
#test
{
    var library: MediaLibraryFixture
    expect library.create()
    let file = expect videoPreviewFileAt(Path.combine(library.root, "Recent film.y4m"), 40)
    var app: Application
    app.setAppIcon(expect Image.decode(".png", AppIcon))
    app.setStatePath(Path.combine(library.root, "recent-settings.scc"))
    registerAppStrings(ref app.resources)
    let surface = expect app.createSurface(40, 40, 1100, 790, surfaceId: "scope-recent-video")
    surface.setTitle(ProductName)
    let window = ViewerWindow.create(surface.wnd, createViewerPluginRegistry())
    window.onlineMovies = false
    window.onlineMusic  = false
    surface.show()
    window.recent.clear()
    window.recentOpened.clear()
    window.recent.add(file)
    window.recentOpened.add(Time.Timestamp.now().ticks)
    window.home.refresh()

    for 2
    {
        Swag.require(window.home.isLocallyVisible() and window.home.rows.count == 1)
        window.home.chosen = 0
        var activate   = KeyEvent{kind: .Pressed, key: .Return}
        let home: IWnd = window.home
        home.onKeyEvent(ref activate)

        let played = func|window|()->bool
        {
            if window.currentView == null or window.activeChoiceIndex >= window.instances.count
            {
                return false
            }

            let instance = ref window.instances[window.activeChoiceIndex]
            Swag.require(instance.failureReason.isEmpty())
            Swag.require(window.choices[window.activeChoiceIndex].key == "video")
            let view = assume cast(*Film.Panel, instance.view)
            Swag.require(not view.hasFailure)
            return view.hasFrame and view.playing and view.frameIndex >= 18
        }

        expect library.waitFor(window, "play recent film beyond the first frame", played)
        window.closeFile()
        let closed = func|window|()->bool { return window.home.isLocallyVisible() and window.currentView == null }
        expect library.waitFor(window, "return to history", closed)
    }
}

// The home resumes a saved position in playback even if the reader paused before closing.
#[Swag.TestTag("integration.application.journey")]
#test
{
    var journey: ScopeJourney
    journey.setup(withWorkspace: true)
    let file   = journey.copyData("viewer.ten-second.mp4", "Paused film.mp4")
    let window = journey.window
    window.openFile(file)
    journey.waitForFile(file)
    let video = assume cast(*Film.Panel, window.currentView)
    if video.playing
    {
        video.requestPlaybackToggle()
    }

    video.seekSeconds(3)
    journey.waitFor("park the video before closing", func|video|()->bool
    {
        return video.hasFrame and
               not video.awaitingFrame and
               not video.playing and
               video.frameSeconds(video.frameIndex) >= 2.9
    })

    let savedFrame = video.frameIndex
    window.closeFile()
    journey.waitFor("return to the home with a saved position", func|window|()->bool
    {
        return window.home.isLocallyVisible() and
               window.currentView == null and
               window.home.rows.count == 1
    })

    let point  = unwrap window.resumePoint(file)
    let resume = window.home.resumeButton
    Swag.require(not point.reading.playing and point.seconds >= 2.9)
    Swag.require(resume.isVisible() and resume.text() == point.positionText())
    resume.sigPressed.call(cast(*Button, resume))

    journey.waitForFile(file)
    let resumed = assume cast(*Film.Panel, window.currentView)
    journey.waitFor("restore the saved frame", func|window, resumed|()->bool
    {
        return not window.readingState.restoring and resumed.hasFrame and not resumed.awaitingFrame
    })

    Swag.require(resumed.playing, "Resume at left the video paused")
    Swag.require(resumed.frameIndex >= savedFrame, "Resume at returned to the start")
    journey.waitFor("play past the saved frame", func|resumed, savedFrame|()->bool
    {
        Swag.require(not resumed.hasFailure)
        return resumed.playing and resumed.frameIndex >= savedFrame + 4
    })

    resumed.playButton.sigPressed.call(resumed.playButton)
    Swag.require(not resumed.playing)
    let pausedFrame = resumed.frameIndex
    resumed.playButton.sigPressed.call(resumed.playButton)
    Swag.require(resumed.playing and resumed.frameIndex >= pausedFrame, "Play returned to the start")
    journey.waitFor("Play continues from the paused frame", func|resumed, pausedFrame|()->bool
    {
        Swag.require(not resumed.hasFailure)
        return resumed.playing and resumed.frameIndex > pausedFrame
    })
}
