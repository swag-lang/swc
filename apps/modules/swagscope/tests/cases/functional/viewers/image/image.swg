#global private

using Core, Pixel, Gui, Viewers

func countImageNavigation(wnd: *Wnd, delta: s32)
{
    let count = cast(*s32, unwrap wnd.userData)
    deref count += delta
}

// What an image viewer reported to the host about the end of what it shows.
struct ImageReports
{
    shown:    s32     // Still pictures reported on screen.
    finished: s32     // Animation cycles reported complete.
    answer:   Viewer.Continuation = .Next
}

func requireImageNavigationLensMatchesButtons(view: *Picture.Panel, theme: *Theme)
{
    var results = Testing.lensResults("Image")
    var entries = Viewer.LensEntries.create(ref results, "Image", theme)
    view.describeLens(ref entries)
    var foundPrevious = false
    var foundNext     = false
    for ref entry in results.sections[0]!.entries
    {
        if entry.title == Picture.texts().ui_TipPrevious
        {
            Swag.require(entry.disabled == not view.previousButton.isEnabled())
            foundPrevious = true
        }
        else if entry.title == Picture.texts().ui_TipNext
        {
            Swag.require(entry.disabled == not view.nextButton.isEnabled())
            foundNext = true
        }
    }

    Swag.require(foundPrevious and foundNext)
}

func countImageShown(wnd: *Wnd)
{
    let reports = cast(*ImageReports, unwrap wnd.userData)
    reports.shown += 1
}

func answerImageCycle(wnd: *Wnd)->Viewer.Continuation
{
    let reports = cast(*ImageReports, unwrap wnd.userData)
    reports.finished += 1
    return reports.answer
}

func completeImageViewerWindow(host: *Testing.HeadlessHost, window: *ViewerWindow)
{
    completeViewerWindowClassification(host, window)

    Threading.waitUntil("the picture to load", func|host, window|()->bool
    {
        if window.activeChoiceIndex >= window.instances.count
        {
            return true
        }

        let instance = ref window.instances[window.activeChoiceIndex]
        if not instance.view or not instance.isLoading or not instance.isLoading()
        {
            return true
        }

        host.fireTimers()
        return false
    })

    expireViewerLoadingLinger(window)
}

#test
{
    let fileName = scopeTestFixturePath("svg/sample.svg")

    let image = expect Picture.loadViewerImage(fileName)
    Swag.require(image.width == 128 and image.height == 64)
}

// Real raster content opens through the viewer even after its recognized extension is removed.
#test
{
    var host: Testing.HeadlessHost
    host.setup(640, 420)
    defer host.shutdown()
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    var source = Image.create(6, 4, .RGBA8)
    source.fill(Argb.Red)
    for extension in [".jpg", ".png"]
    {
        let path  = Testing.tempFilePath("scope-image-signature-", ".dat")
        let bytes = expect source.encode(Format.toString("picture%", extension))
        discard expect File.writeAllBytes(path, bytes)
        defer discard catch File.delete(path)

        let choices = window.index.choices(path)
        Swag.require(not choices.isEmpty() and choices[0].key == "image")
        window.openFile(path, remember: false)
        completeImageViewerWindow(ref host, window)
        Swag.require(window.activeChoiceIndex < window.instances.count)
        Swag.require(window.choices[window.activeChoiceIndex].key == "image")
        let view = assume cast(*Picture.Panel, window.instances[window.activeChoiceIndex].view)
        Swag.require(view.failure.kind == .None and view.facts.width == "6" and view.facts.height == "4")
        let picture = unwrap view.imageView.picture()
        let color   = picture.pixelColor(0, 0)
        Swag.require(color.r > 240 and color.g < 16 and color.b < 16)
        let format = String.toUpper(extension[1 to])
        Swag.require(view.information.rows[1].field == .Format and view.information.rows[1].value == format)
        window.closeFile()
        host.pump()
    }
}

// Scope displays the OpenEXR canvas and retains transparency outside the stored data.
#test
{
    var source = Image.create(2, 2, .RGBAF16)
    source.fill(Argb.Red)
    var encoded = expect source.encode("image.exr")
    var bytes   = encoded.moveToArray()
    let tag     = "displayWindow"
    let offset  = Utf8.indexOf(cast(string, bytes.toSlice()), tag)
    Swag.require(offset + tag.count + 1 + "box2i".count + 1 + 4 + 16 <= bytes.count)
    let bounds = bytes.storage() + offset + tag.count + 1 + "box2i".count + 1 + 4
    let corner: [2] u32 = [Math.nativeToLittleEndian(2_u32), Math.nativeToLittleEndian(2_u32)]
    Memory.copy(bounds + 8, corner.buffer, 8)

    let path = Testing.tempFilePath("scope-exr-window-", ".exr")
    defer discard catch File.delete(path)
    discard expect File.writeAllBytes(path, bytes.toSlice())
    var host: Testing.HeadlessHost
    host.setup(640, 420)
    defer host.shutdown()
    var session = openTestViewer(Picture.viewerPlugin(), ref host.root, path)
    let view    = assume cast(*Picture.Panel, session.view)
    completeViewerBackgroundLoad(ref host, ref view.load)
    Swag.require(view.failure.kind == .None and view.facts.width == "3" and view.facts.height == "3")
    let picture = unwrap view.imageView.picture()
    Swag.require(picture.pixelColor(1, 1) == Argb.Red and picture.pixelColor(2, 2).a == 0)

    let raster = expect Picture.loadViewerImage(path)
    Swag.require(raster.width == 3 and raster.height == 3 and raster.pixelColor(2, 0).a == 0)
}

// The FITS display uses a linear stretch and reports the physical endpoints.
#test
{
    const Stored: [4] f32 = [100, 200, 300, 400]
    var source = Image.create(2, 2, .GrayF32)
    Memory.copy(source.pixels.storage(), Stored.buffer, source.byteCount)
    let encoded = expect source.encode("range.fits")
    let path    = Testing.tempFilePath("scope-fits-range-", ".fits")
    defer discard catch File.delete(path)
    discard expect File.writeAllBytes(path, encoded)

    var host: Testing.HeadlessHost
    host.setup(640, 420)
    defer host.shutdown()
    var session = openTestViewer(Picture.viewerPlugin(), ref host.root, path)
    let view    = assume cast(*Picture.Panel, session.view)
    completeViewerBackgroundLoad(ref host, ref view.load)
    Swag.require(view.failure.kind == .None)
    let picture   = unwrap view.imageView.picture()
    let raster    = expect Picture.loadViewerImage(path)
    let thumbnail = expect Picture.loadThumbnail(path, maxSide: 2)
    Swag.require(Slice.equals(picture.pixels.toSlice(), raster.pixels.toSlice()))
    Swag.require(Slice.equals(picture.pixels.toSlice(), thumbnail.pixels.toSlice()))
    Swag.require(picture.pixelColor(0, 1).r == 0 and picture.pixelColor(1, 0).r == 255)

    var low, high: f32
    Swag.require(readDisplayRange(picture.metadata.toSlice(), ref low, ref high))
    Swag.require(low == 100 and high == 400)
    var found = false
    for ref row in view.information.rows
    {
        Swag.require(row.name != "DisplayRange")
        if row.name == mediaInfoStrings().displayRange
        {
            Swag.require(row.value == Format.toString("% – %", low, high))
            found = true
        }
    }

    Swag.require(found)
    let raw = expect Image.load(path)
    Swag.require(Memory.compare(raw.pixels.storage(), Stored.buffer, raw.byteCount) == 0)
}

// Brief image-like prefixes do not offer the picture viewer for ordinary text.
#test
{
    let path = Testing.tempFilePath("scope-image-text-prefix-", ".dat")
    defer discard catch File.delete(path)
    let index = createViewerPluginRegistry()
    for note in ["BM was the original label.", "P3 is the parking level."]
    {
        discard expect File.writeAllText(path, note)
        let choices = index.choices(path)
        Swag.require(not choices.isEmpty() and choices[0].key == PlainText.ViewerKey)
        for choice in choices
        {
            Swag.require(choice.key != "image")
        }
    }
}

// SVGZ opens as vectors and yields the same pixels as the equivalent uncompressed document.
#test
{
    let svg  = scopeTestFixturePath("svg/sample.svg")
    let svgz = scopeTestFixturePath("svgz/sample.svgz")

    let plain = expect Picture.loadViewerImage(svg)
    let image = expect Picture.loadViewerImage(svgz)
    Swag.require(image.width == 128 and image.height == 64)
    Swag.require(image.pixels.count == plain.pixels.count and
                 Memory.compare(image.pixels.storage(), plain.pixels.storage(), image.pixels.count) == 0)

    let plainThumbnail = expect Picture.loadThumbnail(svg, 32)
    let thumbnail      = expect Picture.loadThumbnail(svgz, 32)
    Swag.require(thumbnail.width == 32 and thumbnail.height == 16)
    Swag.require(thumbnail.pixels.count == plainThumbnail.pixels.count and
                 Memory.compare(thumbnail.pixels.storage(), plainThumbnail.pixels.storage(), thumbnail.pixels.count) == 0)

    var host: Testing.HeadlessHost
    host.setup(640, 420)
    var index  = createViewerPluginRegistry()
    let window = ViewerWindow.create(ref host.surfaceWnd, #move index)
    window.resize(640, 420)
    window.openFile(svgz)
    completeImageViewerWindow(ref host, window)

    Swag.require(window.activeChoiceIndex < window.instances.count)
    Swag.require(window.choices[window.activeChoiceIndex].key == "image")
    let view = assume cast(*Picture.Panel, window.instances[window.activeChoiceIndex].view)
    Swag.require(view.failure.kind == .None and view.facts.vector)
    Swag.require(view.facts.width == "128" and view.facts.height == "64")
}

// A gzip stream with valid SVG data but an invalid trailer must fail before parsing.
#test
{
    var bytes = expect File.readAllBytes(scopeTestFixturePath("svgz/sample.svgz"))
    bytes[bytes.count - 8] ^= 1_u8
    let fileName = Testing.tempFilePath("scope-image-damaged-svg-", ".svgz")
    defer discard catch File.delete(fileName)
    discard expect File.writeAllBytes(fileName, bytes.toSlice())

    var error: Swag.Error
    discard catch Picture.loadViewerDrawing(fileName) into error
    Swag.require(error.value() is Errors.InvalidFormatError)
}

// A generated watershed map renders its gradient paper, blue river and orange sampling sites.
#test
{
    let image = expect Picture.loadViewerImage(scopeTestFixturePath("svg/watershed-map.svg"))
    Swag.require(image.width == 480 and image.height == 320)

    let paper = image.pixelColor(230, 20)
    let river = image.pixelColor(20, 213)
    let site  = image.pixelColor(128, 82)
    Swag.require(paper.r > 220 and paper.g > 220 and paper.b > 200)
    Swag.require(river.b > river.g and river.g > river.r)
    Swag.require(site.r > site.g and site.g > site.b)
}

// A picture a camera stored on its side opens standing up, in the viewer and in its thumbnail.
func checkImageOrientation(stored: *const Image, extension: string, orientation: u32)
{
    let fileName = Gui.Testing.tempFilePath("scope-image-orientation-", extension)
    defer discard catch File.delete(fileName)

    expect stored.save(fileName)

    let image      = expect Picture.loadViewerImage(fileName)
    let swapsSides = orientation >= 5
    Swag.require(image.width == (swapsSides ? 20 : 40) and image.height == (swapsSides ? 40 : 20))
    let thumbnail = expect Picture.loadThumbnail(fileName, 16)
    Swag.require(thumbnail.width == (swapsSides ? 8 : 16) and thumbnail.height == (swapsSides ? 16 : 8))

    var host: Testing.HeadlessHost
    host.setup(640, 420)
    var result = openTestViewer(Picture.viewerPlugin(), ref host.root, fileName, commandParent: ref host.root, actionParent: ref host.root, infoParent: ref host.root)
    let view   = assume cast(*Picture.Panel, result.view)
    completeViewerBackgroundLoad(ref host, ref view.load)
    Swag.require(view.facts.width == Format.toString("%", image.width) and
                 view.facts.height == Format.toString("%", image.height) and
                 view.facts.frames == 1)
    var recordedOrientation: String
    for ref row in view.information.rows where row.name == "Orientation"
    {
        recordedOrientation = row.value
    }

    Swag.require(recordedOrientation == Format.toString("%", orientation))

    // Ctrl+C copies this upright picture.
    let picture = unwrap view.imageView.picture()
    Swag.require(picture.width == image.width and picture.height == image.height)
    Swag.require(Exif.orientationOf(picture.metadata.toSlice()) == 1)
    view.rotateClockwise()
    view.mirrorHorizontally()
    view.resetTransform()
    Swag.require(view.imageView.rotationQuarterTurns == 0 and not view.imageView.isMirrored)
    let resetPicture = unwrap view.imageView.picture()
    Swag.require(resetPicture.width == image.width and resetPicture.height == image.height)
    for ref row in view.information.rows where row.name == "Orientation"
    {
        Swag.require(row.value == Format.toString("%", orientation))
    }
}

func orientedExifFixture(orientation: u32)->Image
{
    // A little-endian TIFF header with one directory holding the requested Orientation value.
    var tiff = [0x49_u8, 0x49_u8, 0x2A_u8, 0x00_u8, 0x08_u8, 0x00_u8, 0x00_u8, 0x00_u8,
                0x01_u8, 0x00_u8,
                0x12_u8, 0x01_u8, 0x03_u8, 0x00_u8, 0x01_u8, 0x00_u8, 0x00_u8, 0x00_u8, 0x00_u8, 0x00_u8, 0x00_u8, 0x00_u8,
                0x00_u8, 0x00_u8, 0x00_u8, 0x00_u8]
    tiff[18] = cast(u8, orientation)
    var stored = Image.create(40, 20, .RGB8)
    var record: ImageMetadata
    record.signature = 1
    record.tag       = "Exif"
    for byte in tiff
    {
        record.value.add(byte)
    }

    stored.metadata.add(#move record)
    return stored
}

#test
{
    // Exercise every EXIF transform through a real encoded PNG decode and thumbnail path.
    for orientation in 1 to 8
    {
        var stored   = orientedExifFixture(orientation)
        let fileName = Gui.Testing.tempFilePath("scope-image-orientation-all-", ".png")
        defer discard catch File.delete(fileName)
        expect stored.save(fileName)
        let image      = expect Picture.loadViewerImage(fileName)
        let swapsSides = orientation >= 5
        Swag.require(image.width == (swapsSides ? 20 : 40) and image.height == (swapsSides ? 40 : 20))
        Swag.require(Exif.orientationOf(image.metadata.toSlice()) == 1)
        let thumbnail = expect Picture.loadThumbnail(fileName, 16)
        Swag.require(thumbnail.width == (swapsSides ? 8 : 16) and thumbnail.height == (swapsSides ? 16 : 8))
        if orientation == 6
        {
            checkImageOrientation(ref stored, ".png", orientation)
        }
    }

    var stored = orientedExifFixture(6)
    checkImageOrientation(ref stored, ".jpeg", 6)
}

// Changing language refreshes image facts and commands without changing the displayed frame.
#test
{
    for name in ["svg/sample.svg", "gif/imageset-animation.gif"]
    {
        var host: Testing.HeadlessHost
        host.setup(720, 440)
        defer discard catch host.app.setLanguage(ReferenceLanguage)

        let fileName = scopeTestFixturePath(name)
        var session  = openTestViewer(Picture.viewerPlugin(), ref host.root, fileName)
        Swag.require(session.view != null)
        let view = assume cast(*Picture.Panel, session.view)
        completeViewerBackgroundLoad(ref host, ref view.load)
        Swag.require(not view.previousButton.isEnabled() and not view.nextButton.isEnabled())
        requireImageNavigationLensMatchesButtons(view, host.theme)
        view.imageView.setPaused(true)
        if view.imageView.movie.frameCount > 1
        {
            view.imageView.setFrameIndex(1)
        }

        view.imageView.setZoom(1.5)
        view.mirrorHorizontally()
        let oldTip     = String.from(view.transformButton.toolTip)
        let oldDetails = String.from(view.details)
        let frameIndex = view.imageView.movie.frameIndex
        expect host.app.setLanguage("fr")
        host.notify(.LanguageChanged)
        Swag.require(Utf8.startsWith(view.transformButton.toolTip, Picture.texts().ui_TipTransform) and view.transformButton.toolTip != oldTip)
        Swag.require(view.zoomLabel.toolTip == Picture.texts().ui_ZoomMenu and view.playButton.toolTip == Picture.texts().ui_TipPlay)
        Swag.require(Utf8.contains(view.transformButton.toolTip, Picture.texts().word_Mirrored))
        Swag.require(view.details != oldDetails)
        Swag.require(view.imageView.zoom == 1.5 and
                     view.imageView.isMirrored and
                     view.imageView.movie.frameIndex == frameIndex)
        if view.imageView.movie.frameCount > 1
        {
            Swag.require(view.imageView.movie.isPaused)
        }

        expect host.app.setLanguage(ReferenceLanguage)
        host.notify(.LanguageChanged)
        Swag.require(view.transformButton.toolTip == oldTip and view.details == oldDetails)
    }
}

// Pins the still-image tools beside a real vector document: zoom, fit, native size, and rotate
// read as one icon family while the numeric zoom remains a value rather than an action.
#test
{
    let fileName = scopeTestFixturePath("svg/sample.svg")

    var host: Gui.Testing.HeadlessHost
    host.setup(720, 440)

    let foot   = createTestViewerFoot(ref host.root)
    var result = openTestViewer(Picture.viewerPlugin(), ref host.root, fileName, commandParent: foot.commands, actionParent: ref host.root, infoParent: foot.readings, services: {navigateFile: ref countImageNavigation})
    Swag.require(result.view != null and
                 result.actions == null and
                 result.info != null and
                 result.commands != null)

    let view = assume cast(*Picture.Panel, result.view)
    completeViewerBackgroundLoad(ref host, ref view.load)
    host.root.applyLayout()
    standTestCommands(foot, view.actions)
    Swag.require(result.info.parent == cast(*Wnd, foot.readings) and result.info.position.width > 0)
    var navigation: s32
    view.userData = ref navigation
    Swag.require(view.previousButton.isEnabled() and view.nextButton.isEnabled())
    requireImageNavigationLensMatchesButtons(view, host.theme)
    Swag.require(view.previousButton.icon.isValid() and view.nextButton.icon.isValid())
    Swag.require(view.transformButton.arrowPosition == .None)
    Swag.require(view.playModeButton.parent == view.actions and view.playModeButton.arrowPosition == .None)
    Swag.require(not view.playModeButton.isEnabled())
    Swag.require(view.transformButton.position.right() <= view.actions.clientRect().right())
    let transformMenu = view.createTransformMenu()
    defer transformMenu.destroy()
    Swag.require(transformMenu.itemAt(0).name.text == Picture.texts().ui_RotateCounterClockwise)
    Swag.require(transformMenu.itemAt(0).shortcut == "Shift R")
    Swag.require(transformMenu.itemAt(1).shortcut == "R")
    Swag.require(transformMenu.itemAt(3).shortcut == "H")
    Swag.require(transformMenu.itemAt(4).shortcut == "V")
    Swag.require(transformMenu.itemAt(6).shortcut == "Ctrl R")
    Swag.require(not Utf8.contains(transformMenu.itemAt(0).name.text, "("))
    view.navigate(-1)
    view.navigate(1)
    Swag.require(navigation == 0)
    view.rotateCounterClockwise()
    Swag.require(view.imageView.rotationQuarterTurns == 3 and Utf8.contains(view.transformButton.toolTip, "270"))
    view.mirrorHorizontally()
    Swag.require(view.imageView.isMirrored and Utf8.contains(view.transformButton.toolTip, Picture.texts().word_Mirrored))
    view.resetTransform()
    Swag.require(view.imageView.rotationQuarterTurns == 0 and not view.imageView.isMirrored)
    var rotate = KeyEvent{kind: .Pressed, key: .R}
    view.sendEvent(ref rotate)
    Swag.require(view.imageView.rotationQuarterTurns == 1)
    var mirror = KeyEvent{kind: .Pressed, key: .V}
    view.sendEvent(ref mirror)
    Swag.require(view.imageView.isMirrored)
    var reset = KeyEvent{kind: .Pressed, key: .R, modifiers: .Control}
    view.sendEvent(ref reset)
    Swag.require(view.imageView.rotationQuarterTurns == 0 and not view.imageView.isMirrored)

    // The actual size takes Ctrl alone, as the zoom steps and the other viewers do.
    view.imageView.zoomToFit()
    var shiftedActual = KeyEvent{kind: .Pressed, key: .D0, modifiers: .Control | .Shift}
    view.sendEvent(ref shiftedActual)
    Swag.require(view.imageView.isFitted)
    var actualKey = KeyEvent{kind: .Pressed, key: .D0, modifiers: .Control}
    view.sendEvent(ref actualKey)
    Swag.require(not view.imageView.isFitted and view.imageView.zoom == 1)
    view.imageView.zoomToFit()
    view.dockStyle = .Center
    host.root.applyLayout()
    standTestCommands(foot, view.actions)
    host.settleAnimations(ref host.root, 4)
    Testing.assertContentFits(ref host.root)
    Swag.require(view.playModeButton.position.right() <= view.actions.clientRect().right())

    // The lens reads the zoom in force: the fit first, then the actual size chosen from its row.
    func zoomRow(view: *Picture.Panel, host: *Gui.Testing.HeadlessHost, title: string, results: *Lens.Results)->maybe *Lens.Entry
    {
        var entries = Viewer.LensEntries.create(results, "Image", host.theme)
        view.describeLens(ref entries)
        for ref entry in results.sections[0]!.entries where entry.title == title
        {
            return entry
        }

        Swag.require(false, title)
        return null
    }

    var fitted: Lens.Results
    Swag.require((unwrap zoomRow(view, ref host, Picture.texts().ui_TipFit, ref fitted)).checked)
    var actualSize: Lens.Results
    (unwrap zoomRow(view, ref host, appStrings().cmd_ZoomReset, ref actualSize)).run!()
    var actual: Lens.Results
    Swag.require((unwrap zoomRow(view, ref host, appStrings().cmd_ZoomReset, ref actual)).checked)
    var unfitted: Lens.Results
    Swag.require(not (unwrap zoomRow(view, ref host, Picture.texts().ui_TipFit, ref unfitted)).checked)

    // At the picture view's limits, the step that cannot be taken reads as unavailable.
    var enlargeable: Lens.Results
    Swag.require(not (unwrap zoomRow(view, ref host, appStrings().cmd_ZoomIn, ref enlargeable)).disabled)
    view.imageView.setZoom(ImageView.MaxZoom)
    var largest: Lens.Results
    Swag.require((unwrap zoomRow(view, ref host, appStrings().cmd_ZoomIn, ref largest)).disabled)
    var shrinkable: Lens.Results
    Swag.require(not (unwrap zoomRow(view, ref host, appStrings().cmd_ZoomOut, ref shrinkable)).disabled)
    view.imageView.setZoom(ImageView.MinZoom)
    var smallest: Lens.Results
    Swag.require((unwrap zoomRow(view, ref host, appStrings().cmd_ZoomOut, ref smallest)).disabled)
}

private struct ImageFailureCapture
{
    kind:   Viewer.FailureKind
    detail: String
}

private func captureImageFailureDiagnostic(wnd: *Wnd, diagnostic: *const Viewer.FailureDiagnostic)
{
    let captured = cast(*ImageFailureCapture, unwrap wnd.userData)
    captured.kind   = diagnostic.kind
    captured.detail = diagnostic.detail
}

// A decoder refusal crosses the viewer boundary as data; the viewer creates no competing error UI.
#test
{
    let fileName = Gui.Testing.tempFilePath("scope-image-", ".png")
    defer discard catch File.delete(fileName)
    expect File.writeAllBytes(fileName, "not a PNG")

    var host: Gui.Testing.HeadlessHost
    host.setup(640, 420)

    var result = openTestViewer(Picture.viewerPlugin(),
                                ref host.root,
                                fileName,
                                commandParent: ref host.root,
                                actionParent: ref host.root,
                                infoParent: ref host.root,
                                services: {reportFailureDiagnostic: ref captureImageFailureDiagnostic})
    Swag.require(result.view != null and
                 result.actions == null and
                 result.info != null and
                 result.commands != null)
    let view = assume cast(*Picture.Panel, result.view)
    var failure: ImageFailureCapture
    view.userData = ref failure
    completeViewerBackgroundLoad(ref host, ref view.load)
    Swag.require(view.failure.kind == .InvalidContent)
    Swag.require(not view.failure.detail.isEmpty(), view.failure.detail)
    Swag.require(failure.kind == view.failure.kind)
    Swag.require(failure.detail == view.failure.detail and not failure.detail.isEmpty())
}

// The application floats image navigation over the foot of the document and writes the zoom on
// the line of readings, with nothing on screen until the pointer moves.
#test
{
    var host: Gui.Testing.HeadlessHost
    host.setup(960, 680)

    var index  = createViewerPluginRegistry()
    let window = ViewerWindow.create(ref host.surfaceWnd, #move index)
    window.resize(960, 680)
    let fileName = scopeTestFixturePath("svg/sample.svg")
    window.openFile(fileName)
    completeImageViewerWindow(ref host, window)

    Swag.require(window.currentActions == null)
    Swag.require(window.currentInfo != null and window.currentInfo.parent == window.readingLine)
    Swag.require(window.currentSidePanelButton == null)
    Swag.require(window.currentInfo.themeColors().label_TextLight == window.themeColors().label_TextFaint)
    Swag.require(Math.abs(window.readingLine.details.position.right() + ViewerReadingLine.GroupSpacing - window.currentInfo.position.x) < 0.01)
    let infoRight    = window.currentInfo.position.right()
    let lineRight    = window.readingLine.clientRect().right()
    let contentRight = window.readingLine.fileSteps.isLocallyVisible() ? window.readingLine.fileSteps.position.x : lineRight
    Swag.require(infoRight <= contentRight and infoRight <= lineRight)
    Swag.require(window.currentCommands != null and window.currentCommands.parent == window.viewerBar)

    // The transport floats over the picture: the document keeps its whole area, the pointer
    // brings the controls back, and they leave once it rests, in every playback mode.
    Swag.require(window.playMode == .Once and window.concealsViewerBar())
    Swag.require(window.documentPanel.margin.w == 0)
    window.notePointer(window.pointerPosition + Math.Point{1, 0})
    Swag.require(window.viewerBar.isLocallyVisible() and window.viewerBar.position.height == ViewerWindow.BarHeight)
    Swag.require(window.documentArea().contains(window.viewerBar.position))
    window.concealViewerBar()
    Swag.require(not window.viewerBar.isLocallyVisible() and not window.app().isCursorHidden())
    window.setPlayMode(.Folder)
    window.revealViewerBar()
    Swag.require(window.viewerBar.isLocallyVisible())
    Swag.require(not window.searchBar.isLocallyVisible())
    Swag.require(Math.abs(window.currentCommands.position.horzCenter() - window.viewerBar.paddedClientRect().horzCenter()) < 0.01)
    Swag.require(Math.abs(window.viewerBar.position.horzCenter() - window.documentArea().horzCenter()) <= 1)
    window.concealViewerBar()
    Swag.require(not window.viewerBar.isLocallyVisible() and not window.app().isCursorHidden())
    window.notePointer(window.pointerPosition + Math.Point{1, 0})
    Swag.require(window.viewerBar.isLocallyVisible() and not window.app().isCursorHidden())
}

// A picture opened in a window of its own names itself on the strip's chip, with the cross that
// closes it right after the name, and that cross closes the file.
#test
{
    var host: Gui.Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("svg/sample.svg"), false)
    defer host.shutdown()
    completeImageViewerWindow(ref host, window)

    let caption = window.cellCaption
    Swag.require(window.workspace == null and caption.isVisible() and caption.close.isVisible())
    Swag.require(caption.framed and not window.showsCaptionTitle())
    let strip = host.surfaceWnd.captionContentRect()
    let cross = caption.close.surfaceRect()
    Swag.require(cross.x >= caption.title.surfaceRect().x)
    Swag.require(Math.abs(cross.vertCenter() - host.surfaceWnd.localToSurface(strip.center()).y) <= 1)

    host.clickWnd(caption.close)
    Swag.require(window.currentFile.isEmpty() and not caption.isVisible())
}

// A still picture reports that it is on screen, once, so the host can time a slideshow on it;
// it has no end to report.
#test
{
    var host: Testing.HeadlessHost
    host.setup(720, 440)

    let fileName = scopeTestFixturePath("svg/sample.svg")
    var session  = openTestViewer(Picture.viewerPlugin(), ref host.root, fileName, services: {reportFinished: ref answerImageCycle, reportShown: ref countImageShown})
    Swag.require(session.view != null)
    let view = assume cast(*Picture.Panel, session.view)
    var reports: ImageReports
    view.userData = ref reports
    completeViewerBackgroundLoad(ref host, ref view.load)
    Swag.require(reports.shown == 1 and reports.finished == 0)
}

// Seeking never finishes a cycle. Playing through its final delay obeys the host's stop,
// replay, or next-file answer, including an animation with an encoded finite loop count.
#test
{
    for answer in [Viewer.Continuation.Stop, .Replay, .Next]
    {
        for name in ["gif/imageset-animation.gif", "apng/imageset-animation.apng", "webp/imageset-animation.webp"]
        {
            var host: Testing.HeadlessHost
            host.setup(720, 440)

            let fileName = scopeTestFixturePath(name)
            var session  = openTestViewer(Picture.viewerPlugin(), ref host.root, fileName, services: {reportFinished: ref answerImageCycle, reportShown: ref countImageShown})
            Swag.require(session.view != null)
            let view    = assume cast(*Picture.Panel, session.view)
            var reports = ImageReports{answer: answer}
            view.userData = ref reports
            completeViewerBackgroundLoad(ref host, ref view.load)
            let lastFrame = view.imageView.movie.frameCount - 1
            Swag.require(lastFrame > 0 and not view.imageView.movie.isPaused)
            Swag.require(reports.shown == 0 and reports.finished == 0)

            // A seek within the animation is not a cycle.
            view.imageView.setFrameIndex(lastFrame)
            view.imageView.setFrameIndex(1)
            Swag.require(reports.finished == 0)

            view.imageView.setFrameIndex(lastFrame)
            view.imageView.setFrameIndex(0)
            Swag.require(reports.finished == 0)

            view.imageView.setFrameIndex(lastFrame)
            view.resize(720, 440)
            view.applyLayout()
            Threading.waitUntil("the animation to end its cycle", func|host = ref host, ref reports|()->bool
            {
                if reports.finished
                {
                    return true
                }

                host.fireTimers()
                discard host.render()
                return reports.finished != 0
            })

            view.refreshFrame()
            Swag.require(reports.finished == 1)
            Swag.require(view.handedOff == (answer == .Next))
            Swag.require(view.imageView.movie.isPaused == (answer != .Replay))
            Swag.require(view.imageView.movie.frameIndex == (answer == .Replay ? 0 : lastFrame))

            // Repainting or refreshing the same terminal frame does not report another cycle.
            view.refreshFrame()
            Swag.require(reports.finished == 1)
        }
    }
}

// Where the line of readings has no room for the summary whole beside the pointer's slot, the
// slot gives way rather than cut the summary, and the pointer still moves nothing on the line.
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("png/sample.png"), false, 400, 600)
    let view   = assume cast(*Picture.Panel, window.instances[window.activeChoiceIndex].view)
    let center = view.imageView.surfaceRect().center()
    Swag.require(view.imageView.pixelAt(view.imageView.surfaceToLocal(center)).inside)

    host.moveMouse(Math.Point{2, 2})
    let readings = window.readingLine
    let details  = readings.details.surfaceRect()
    let zoom     = view.zoomLabel.surfaceRect()
    Swag.require(view.probeLabel.preferredSize.x > 0 and not view.probeLabel.isLocallyVisible())
    Swag.require(details.width >= Math.ceil(readings.details.itf.measureContent({}).x) or
                 details.width + view.probeLabel.preferredSize.x > readings.clientRect().width)

    host.moveMouse(center)
    host.finishAnimations()
    Swag.require(not view.probeLabel.isLocallyVisible())
    Swag.require(readings.details.surfaceRect() == details and view.zoomLabel.surfaceRect() == zoom)
}

// Times the image sheet was described while the pointer probed the picture.
var g_ImageDescriptions: u32

// The pointer over a picture reads the pixel it stands on, and its color, in a slot of its own
// beside the zoom. The slot is reserved while the picture is shown, so nothing else on the line
// of readings moves as the pointer comes and goes: only the reading appears and fades.
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("png/sample.png"), true)
    let view   = assume cast(*Picture.Panel, window.instances[window.activeChoiceIndex].view)
    let center = view.imageView.surfaceRect().center()
    let pixel  = view.imageView.pixelAt(view.imageView.surfaceToLocal(center))
    Swag.require(pixel.inside)

    host.moveMouse(Math.Point{2, 2})
    host.finishAnimations()
    let readings = window.readingLine
    let slot     = view.probeLabel
    let line     = String.from(readings.details.text())
    let details  = readings.details.surfaceRect()
    let info     = view.info.surfaceRect()
    let zoom     = view.zoomLabel.surfaceRect()
    let reserved = slot.surfaceRect()
    Swag.require(slot.isVisible() and slot.text().count == 0 and reserved.width > 0)
    Swag.require(reserved.right() <= zoom.x and details.right() <= info.x)

    host.moveMouse(center)
    host.finishAnimations()
    let probe  = String.from(slot.text())
    let color  = unwrap view.imageView.picture()
    let stored = color.pixelColor(pixel.x, pixel.y)
    Swag.require(Utf8.startsWith(probe.toSlice(), Format.toString(Picture.texts().ui_ProbePixel, pixel.x, pixel.y).toString()), probe)
    Swag.require(Utf8.contains(probe.toSlice(), Format.toString("#%{X02}%{X02}%{X02}", stored.r, stored.g, stored.b).toString()), probe)
    Swag.require(slot.presentationOpacity == 1 and Math.ceil(slot.itf.measureContent({}).x) <= reserved.width)
    Swag.require(readings.details.text() == line and window.instances[window.activeChoiceIndex].details == view.details)
    Swag.require(readings.details.surfaceRect() == details and view.info.surfaceRect() == info)
    Swag.require(view.zoomLabel.surfaceRect() == zoom and slot.surfaceRect() == reserved)

    // Leaving the picture fades the reading out of the slot, which keeps its place.
    host.moveMouse(Math.Point{2, 2})
    host.finishAnimations()
    Swag.require(slot.text().count == 0 and slot.presentationOpacity == 0)
    Swag.require(readings.details.surfaceRect() == details and view.info.surfaceRect() == info)
    Swag.require(view.zoomLabel.surfaceRect() == zoom and slot.surfaceRect() == reserved)

    // The pixel read last stays offered in the lens, its color copied as a code.
    var code = Format.toString("#%{X02}%{X02}%{X02}", stored.r, stored.g, stored.b)
    if stored.a != 255
    {
        code += Format.toString("%{X02}", stored.a)
    }

    Swag.require(view.probedColorText() == code, view.probedColorText())
    var results = Testing.lensResults("color")
    var entries = Viewer.LensEntries.create(ref results, "Image", host.theme)
    view.describeLens(ref entries)
    let title = Format.toString(Picture.texts().ui_CopyColor, code, Format.toString(Picture.texts().ui_ProbePixel, pixel.x, pixel.y))
    var found = false
    for ref entry in results.sections[0]!.entries where entry.title == title
    {
        entry.run!()
        found = true
    }

    Swag.require(found)
    if Clipboard.isFake()
    {
        Swag.require(Clipboard.getString() == code, Clipboard.getString())
    }

    // The pointer over the picture or beside it tells the host nothing new, so the open sheet
    // stays as it was described.
    window.toggleInformation()
    Swag.require(window.infoSheet.isLocallyVisible())
    g_ImageDescriptions = 0
    window.instances[window.activeChoiceIndex].describeInformation = func||(_) { g_ImageDescriptions += 1 }
    let corner = view.imageView.surfaceRect()
    let first  = Math.Point{corner.x + 1, corner.y + 1}
    let second = Math.Point{corner.x + 3, corner.y + 2}
    Swag.require(not view.imageView.pixelAt(view.imageView.surfaceToLocal(first)).inside)
    Swag.require(not view.imageView.pixelAt(view.imageView.surfaceToLocal(second)).inside)
    host.moveMouse(corner.center())
    host.moveMouse(first)
    host.moveMouse(second)
    Swag.require(g_ImageDescriptions == 0, Format.toString("%", g_ImageDescriptions))
}

// The slot belongs to the line of readings, so its fade can end after the picture is closed.
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("png/sample.png"), true)
    let view   = assume cast(*Picture.Panel, window.instances[window.activeChoiceIndex].view)
    let slot   = view.probeLabel
    host.moveMouse(view.imageView.surfaceRect().center())
    host.finishAnimations()
    Swag.require(slot.text().count != 0)

    // The viewer is freed while the reading still fades.
    host.setReducedMotion(false)
    host.moveMouse(Math.Point{2, 2})
    Swag.require(slot.text().count != 0 and host.app.animator.activeCount() != 0)
    view.destroy()
    host.pump()
    Swag.require(not slot.isPendingDestroy)
    host.finishAnimations()
    Swag.require(slot.text().count == 0)
}

// The information sheet says how much of a picture its alpha hides: wholly transparent pixels,
// pixels that let the ground show through, or none at all.
#test
{
    let mixed: [16] u8 = [0, 0, 0, 0, 9, 9, 9, 255, 9, 9, 9, 128, 9, 9, 9, 255]
    let picture        = Image.create(4, 1, .RGBA8, mixed)
    Swag.require(Picture.shareText(128, 255) == "50%" and Picture.shareText(1, 400) == "<1%")
    Swag.require(Picture.transparencyText(ref picture) == "25% transparent · 25% translucent", Picture.transparencyText(ref picture))
    let opaque: [8] u8 = [1, 2, 3, 255, 4, 5, 6, 255]
    let solid = Image.create(2, 1, .RGBA8, opaque)
    Swag.require(Picture.transparencyText(ref solid) == Picture.texts().ui_Opaque)
    let rgb = Image.create(2, 1, .RGB8)
    Swag.require(Picture.transparencyText(ref rgb).isEmpty())

    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("png/title.png"), true)
    let view   = assume cast(*Picture.Panel, window.instances[window.activeChoiceIndex].view)
    let sheet  = InfoSheet.create(ref host.root)
    view.describeInformation(sheet)
    Swag.require(Utf8.contains(sheet.text(), "Transparency\n"), sheet.text())
}

// The zoom reading at the foot of a picture is one target with its chevron: the pointer over the
// words lights one ground under "18 %" and the chevron alike, and a press on the words, not only
// on the chevron, opens the zoom menu.
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("png/title.png"), false)
    let view   = assume cast(*Picture.Panel, window.currentView)
    let zoom   = view.zoomLabel
    Swag.require(zoom.isVisible() and zoom.arrowPosition == .RightUpward)

    // The group of words and chevron is centered in the button; its two ends are the words and
    // the chevron.
    let rect    = zoom.surfaceRect()
    let group   = zoom.itf.measureContent({}).x - zoom.padding.x - zoom.padding.z
    let start   = rect.horzCenter() - group * 0.5
    let onWords = Math.Point{start + 3, rect.vertCenter()}
    let onArrow = Math.Point{start + group - 3, rect.vertCenter()}
    Swag.require(host.wndAt(onWords) == zoom and host.wndAt(onArrow) == zoom)

    let y    = cast(s32, rect.vertCenter())
    let rest = host.renderSettled(ref host.surfaceWnd).pixelColor(cast(s32, rect.x + 2), y)
    host.moveMouse(onWords)
    let hovered = host.renderSettled(ref host.surfaceWnd)
    let left    = hovered.pixelColor(cast(s32, rect.x + 2), y)
    let right   = hovered.pixelColor(cast(s32, rect.right() - 3), y)
    Swag.require(left != rest and left == right, "one hover ground spans the zoom value and its chevron")

    var opened: bool
    host.app.sigFrame += func|host = ref host, opened = ref opened|(_)
    {
        let menu = host.capturedPopupMenu()
        if deref opened or not menu
        {
            return
        }

        deref opened = menu.itemAt(0).name.text == "25 %"
        Swag.require(host.dismissPopupMenu())
    }

    var point = onWords
    host.surface.surfaceToScreen(ref point)
    host.click(point)
    host.app.sigFrame.clear()
    Swag.require(opened, "a press on the zoom value opens the zoom menu")
}

// A viewer shortcut works while the keyboard is still on the document: `F` fits a picture the
// wheel zoomed without the picture having been clicked first.
#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    workspace.openDocument(scopeTestFixturePath("png/sample.png"))
    openViews(ref host, workspace)
    let document = workspace.activeDocument()
    host.finishAnimations()
    let panel  = assume cast(*Picture.Panel, document.currentView)
    let center = panel.imageView.surfaceRect().center()
    host.moveMouse(center)
    host.mouseWheel(center, 1)
    Swag.require(not panel.imageView.isFitted and not panel.imageView.hasFocus())
    host.keyPress(.F)
    Swag.require(panel.imageView.isFitted)
}
