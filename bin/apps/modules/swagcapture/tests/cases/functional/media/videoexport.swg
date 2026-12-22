#global private

using Swag, Core, Gui, Pixel, Video

// A failed background-safe copy must leave an existing export intact.
#test
{
    let missing = Gui.Testing.tempFilePath("capture-missing-video-", ".mp4")
    let target  = Gui.Testing.tempFilePath("capture-existing-video-", ".mp4")
    defer discard catch File.delete(target)
    expect File.writeAllText(target, "previous export")
    var failure: Swag.Error
    discard catch exportOriginalVideo(missing, target) into failure
    Swag.require(failure.value() != null)
    Swag.require((expect File.readAllText(target)) == "previous export")
}

// The editor exports its kept span with time-limited annotations and both sound sources.
#test
{
    var f: HeadlessFixture
    f.setup(registerHeadlessCommands: true)
    defer f.shutdown()
    testRegisterIoActions(f.main)

    let document = testTempCapturePath()
    let source   = Capture.mediaPathOf(document, .Video)
    let exported = Gui.Testing.tempFilePath("capture-video-export-", ".mp4")
    defer
    {
        f.capture.closeMedia()
        discard catch Capture.deleteFiles(document)
    }

    defer discard catch File.delete(exported)

    let picture = Image.create(64, 48, .BGRA8)
    picture.fill(Argb.White)
    let configs: [2] Mp4.SoftwareAudioConfig = [{48_000, 1, .Voice}, {48_000, 2, .Full}]
    var recorder = expect Mp4.SoftwareRecording.createWithAudioTracks(source, 64, 48, 1_000_000, Swag.makeSlice(ref configs[0], configs.count))
    for frame in 3_u64
    {
        expect recorder.addFrame(ref picture, FrameSlot{frame, frame * 100_000, 100_000, 0})
    }

    var microphone: Array!{s16}
    var system:     Array!{s16}
    microphone.resize(14_400)
    system.resize(2 * 14_400)
    for i in microphone.count
    {
        microphone[i] = 1_000
    }

    for i in system.count
    {
        system[i] = 2_000
    }

    expect recorder.addAudioFrames(microphone.toSlice(), 0)
    expect recorder.addAudioFrames(system.toSlice(), 1)
    expect recorder.end()
    let sourceBytes = expect File.readAllBytes(source)

    f.capture.file = String.from(document)
    expect f.capture.adoptVideo()
    var overwrite: Swag.Error
    discard catch f.capture.exportVideo(source) into overwrite
    Swag.require(overwrite.value() != null and File.exists(source))
    let timeline = TimelineBar.create(f.main, ref f.gui.root)
    timeline.panel.setPosition({0, 0, 800, TimelineHeight})
    timeline.resize(800, TimelineHeight)
    timeline.zoomAt(timeline.trackRect().horzCenter(), 2)
    var timelineImage = f.gui.render(timeline)
    Swag.require(timelineImage.isValid() and timeline.thumbsReady and timeline.thumbReader != null)

    let shape = testAddShape(f.capture, 8, 8, 20, 20)
    shape.kind      = .Rectangle
    shape.timeStart = 100_000
    shape.timeEnd   = 200_000
    f.capture.setTrim(100_000, 300_000)
    expect f.capture.showFrame(2)
    f.gui.acceptModalFileDialog(exported)
    f.main.sendCommandEvent(ActionFile.SaveAsImage)
    f.gui.pump()
    f.waitMediaExport()
    Swag.require(f.gui.autoHandled and File.exists(exported))
    Swag.require(f.capture.playhead == 2 and File.exists(source))
    let afterExport = expect File.readAllBytes(source)
    Swag.require(Slice.equals(sourceBytes.toSlice(), afterExport.toSlice()))

    var result = expect Reader.open(exported)
    Swag.require(result.frameCount() == 2 and result.audioTrackCount() == 2)
    Swag.require((unwrap result.audioTrack(0)).sampleFrameCount() == 9_600)
    Swag.require((unwrap result.audioTrack(1)).sampleFrameCount() == 9_600)
    let first = expect result.decodeFrame(0)
    Swag.require(first.pixelColor(16, 16).g < 80)
    let second = expect result.decodeFrame(1)
    Swag.require(second.pixelColor(16, 16).g > 180)
    result.close()

    // Library export gives a video its playable MP4, with the same edits and sound tracks.
    expect f.capture.save()
    var folder = Gui.Testing.tempFilePath("capture-video-folder-", "")

    // Exercise a destination where appending both temporary suffixes would exceed Windows' path limit.
    while folder.count < 160
    {
        folder += 'x'_u8
    }

    expect Directory.create(folder)
    defer discard catch Directory.delete(folder, recurse: true)
    let library = f.setupLibraryWnd()
    var files: Array!{String}
    files.add(document)
    f.exportLibraryFiles(library, files, folder)
    var name = String.from(Path.fileNameWithoutExtension(document) orelse "capture")
    name += ".mp4"
    let libraryVideo  = Path.combine(folder, name)
    var libraryReader = expect Reader.open(libraryVideo)
    Swag.require(libraryReader.frameCount() == 2 and libraryReader.audioTrackCount() == 2)
    libraryReader.close()

    // Copy offers the rendered video as a file, including sound, rather than a GIF or still.
    var copyState = Gui.Testing.commandState(ActionCopyPaste.CopyAsImage)
    Swag.require(Gui.Testing.actionUpdate!{ActionCopyPaste}(f.main, ActionCopyPaste.CopyAsImage, ref copyState))
    Swag.require(copyState.name == appStrings().act_CopyVideo)
    copyState = Gui.Testing.commandState(ActionFile.CopyImage)
    Swag.require(Gui.Testing.actionUpdate!{ActionFile}(f.main, ActionFile.CopyImage, ref copyState))
    Swag.require(copyState.name == appStrings().act_CopyVideoToClipboard)
    f.main.copyLibraryImage(document)
    f.main.copyJob!.task.wait()
    f.gui.pump()
    f.waitMediaExport()
    let copied = Clipboard.getFiles()
    Swag.require(copied.count == 1 and not Path.equals(copied[0], source))
    defer
    {
        Clipboard.clear()
        discard catch File.delete(copied[0])
    }

    var clipboardVideo = expect Reader.open(copied[0])
    Swag.require(clipboardVideo.frameCount() == 2 and clipboardVideo.audioTrackCount() == 2)
    clipboardVideo.close()
}

// An odd-sided capture is exported in an even picture whose extra column stays white in every frame.
#test
{
    var f: HeadlessFixture
    f.setup()
    defer f.shutdown()

    let document = testTempCapturePath()
    let source   = Capture.mediaPathOf(document, .Video)
    let exported = Gui.Testing.tempFilePath("capture-odd-video-", ".mp4")
    defer
    {
        f.capture.closeMedia()
        discard catch Capture.deleteFiles(document)
    }

    defer discard catch File.delete(exported)

    let picture = Image.create(64, 48, .BGRA8)
    picture.fill(Argb.Black)
    var recording = expect Mp4.SoftwareRecording.createVideoOnly(source, 64, 48, 1_000_000)
    for frame in 3_u64
    {
        expect recording.addFrame(ref picture, FrameSlot{frame, frame * 100_000, 100_000, 0})
    }

    expect recording.end()

    f.capture.file = document
    expect f.capture.adoptVideo()
    f.capture.width  = 63
    f.capture.height = 47
    expect f.capture.exportVideo(exported)

    var result = expect Reader.open(exported)
    defer result.close()
    Swag.require(result.width() == 64 and result.height() == 48 and result.frameCount() == 3)
    for frame in 3_u64
    {
        let image = expect result.decodeFrame(frame)
        Swag.require(image.pixelColor(8, 24).g < 80 and image.pixelColor(63, 24).g > 180)
    }
}
