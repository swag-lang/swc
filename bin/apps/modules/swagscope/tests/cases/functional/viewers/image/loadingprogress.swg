#global private

using Core, Gui, Pixel, Viewers

func postPicturePreview(host: *Testing.HeadlessHost, view: *Picture.Panel, width: s32)
{
    let event = Event.create!{Picture.EarlyPictureReadyEvent}()
    event.target = ref view.wnd
    event.image  = Image.create(width, 2, .RGBA8)
    event.image.fill(Argb.Red)
    host.app.postEvent(event)
    host.pump()
}

// A normal decode reports work without suggesting a known completion percentage.
#test
{
    var host: Testing.HeadlessHost
    host.setup(720, 520)
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.openFile(scopeTestFixturePath("png/title.png"), remember: false)
    completeQueuedViewerFile(ref host, window)

    Swag.require(window.currentView is Picture.Panel)
    let view     = assume cast(*Picture.Panel, window.currentView)
    let session  = ref window.instances[window.activeChoiceIndex]
    let read     = unwrap session.readLoadingProgress
    let progress = read()
    Swag.require(progress.phase == .DecodingImage and progress.percent == -1)
    Swag.require(view.imageView.hasPicture() and not window.loadingOverlay.isLocallyVisible())
}

// A preview hides the wait while decoding continues. Replacing the document retires its worker
// and prevents its late preview from displacing the one already presented.
#test
{
    if Swag.workerCount() < 2
    {
        return
    }

    var host: Testing.HeadlessHost
    host.setup(720, 520)
    registerAppStrings(ref host.app.resources)
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.openFile(scopeTestFixturePath("heif/heif-j2k.heif"), remember: false)
    completeQueuedViewerFile(ref host, window)
    Swag.require(window.currentView is Picture.Panel)
    let view    = assume cast(*Picture.Panel, window.currentView)
    let session = ref window.instances[window.activeChoiceIndex]
    let read    = unwrap session.readLoadingProgress
    Swag.require(read().phase == .DecodingImage and read().percent == -1)

    var entered = Sync.Event.create()
    var release = Sync.Event.create()
    var cancelled: u32
    view.waitingForPicture = true
    view.load.start(func|view, ref entered, ref release, ref cancelled|()->Picture.ViewerContent fail
    {
        Atomic.set(ref view.loadPhase, cast(u32, Viewer.LoadingPhase.ReadingImagePreview))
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
    let overlay = window.loadingOverlay
    Swag.require(overlay.isLocallyVisible() and overlay.progress.percent == -1)
    var previewMessage = appStrings().ui_ReadingImagePreview
    if Utf8.endsWith(previewMessage, "…")
    {
        previewMessage = previewMessage[0 until previewMessage.count - "…".count]
    }
    else if Utf8.endsWith(previewMessage, "...")
    {
        previewMessage = previewMessage[0 until previewMessage.count - "...".count]
    }

    Swag.require(overlay.detail.text() == previewMessage)
    expect window.appearanceButton.setAppearanceLanguage("fr", notify: true)
    previewMessage = appStrings().ui_ReadingImagePreview
    if Utf8.endsWith(previewMessage, "…")
    {
        previewMessage = previewMessage[0 until previewMessage.count - "…".count]
    }
    else if Utf8.endsWith(previewMessage, "...")
    {
        previewMessage = previewMessage[0 until previewMessage.count - "...".count]
    }

    Swag.require(overlay.detail.text() == previewMessage, overlay.detail.text())
    expect window.appearanceButton.setAppearanceLanguage(ReferenceLanguage, notify: true)

    postPicturePreview(ref host, view, 4)
    expireViewerLoadingLinger(window)
    Swag.require(view.load.isPending() and not view.waitingForPicture and not overlay.isLocallyVisible())
    Swag.require((unwrap view.imageView.picture()).width == 4)
    view.imageView.setZoom(2)
    Swag.require(not view.imageView.isFitted and view.imageView.zoom == 2)

    window.openFile(scopeTestFixturePath("md/sample.md"), remember: false)
    host.fireTimer(window.startupTimer)
    window.choiceLoad.task.wait()
    host.pump()
    Swag.require(window.awaitingRetirement and view.load.task.isCancelled() and view.load.task.isPending())
    Swag.require(overlay.progress.phase == .Opening and overlay.progress.percent == -1)
    postPicturePreview(ref host, view, 8)
    Swag.require((unwrap view.imageView.picture()).width == 4)

    release.signal()
    completeQueuedViewerFile(ref host, window)
    Swag.require(Atomic.get(ref cancelled) == 1 and not overlay.isLocallyVisible())
    Swag.require(window.choices[window.activeChoiceIndex].key == "markdown" and not (window.currentView is ViewerErrorView))
}
