#global private

using Swag, Core, Gui, Pixel, Video

func waitForPlaybackBuffer(timeline: *TimelineBar)
{
    while not timeline.decoder.isBuffered()
    {
        Swag.require(not timeline.decoder.hasFailed())
        Threading.Thread.yield()
    }
}

// The editor seeks by ten seconds or one frame, even when keys arrive before decoding finishes.
#test
{
    var host: Testing.HeadlessHost
    let main = testSetupSurfaceMain(ref host)
    defer host.shutdown()
    let source = Testing.tempFilePath("capture-video-keys-", ".mp4")
    defer discard catch File.delete(source)

    var picture = Image.create(32, 24, .BGRA8)
    picture.fill(Argb.White)
    var writer = expect Mp4.SoftwareRecording.createVideoOnly(source, 32, 24, 1_000_000)
    for frame in 26_u64
    {
        expect writer.addFrame(ref picture, FrameSlot{frame, frame * 1_000_000, 1_000_000, 0})
    }

    expect writer.end()
    main.loadExternalMedia(source)
    let capture  = unwrap main.getCapture()
    let timeline = unwrap main.timeline
    let document = String.from(capture.file)
    defer
    {
        main.releaseCaptureMedia(document)
        discard catch Capture.deleteFiles(document)
    }

    host.focus(main.editWnd.editView)

    func settleSeek(host: *Testing.HeadlessHost, timeline: *TimelineBar)
    {
        Threading.waitUntil("the seek to present its frame", func|host, timeline|()->bool
        {
            Swag.require(not timeline.decoder.hasFailed())
            if timeline.seekTimer
            {
                host.fireTimer(timeline.seekTimer)
            }

            return not timeline.seekTimer
        })
    }

    host.shortcut(.Right, .None)
    host.shortcut(.Right, .None)
    host.shortcut(.Right, .Control)
    settleSeek(ref host, timeline)
    Swag.require(capture.playhead == 21)

    timeline.togglePlay()
    host.shortcut(.Left, .None)
    Swag.require(timeline.isPlaying() and timeline.navigationFrame(capture) == 11)
    host.shortcut(.Left, .Control)
    settleSeek(ref host, timeline)
    Swag.require(not timeline.isPlaying() and capture.playhead == 10)

    let shape = testAddShape(capture, 10, 4, 8, 8)
    capture.selection.add(0)
    capture.selectionHasChanged()
    host.shortcut(.Right, .None)
    Swag.require(shape.x == 11 and capture.playhead == 10)

    capture.selection.clear()
    capture.selectionHasChanged()
    host.shortcut(.Left, .None)
    host.shortcut(.Left, .None)
    settleSeek(ref host, timeline)
    Swag.require(capture.playhead == 0)
}

// Reaching the end of a short sound track must not freeze the remaining video pictures.
#test
{
    var f: HeadlessFixture
    f.setup()
    defer f.shutdown()

    let document = testTempCapturePath()
    let source   = Capture.mediaPathOf(document, .Video)
    defer
    {
        f.capture.closeMedia()
        discard catch Capture.deleteFiles(document)
    }

    let picture = Image.create(64, 48, .BGRA8)
    picture.fill(Argb.White)
    let configs: [1] Mp4.SoftwareAudioConfig = [{48_000, 1, .Voice}]
    var recording = expect Mp4.SoftwareRecording.createWithAudioTracks(source, 64, 48, 1_000_000, configs)
    for frame in 10_u64
    {
        expect recording.addFrame(ref picture, FrameSlot{frame, frame * 100_000, 100_000, 0})
    }

    var samples: Array!{s16}
    samples.resize(4_800)
    expect recording.addAudioFrames(samples.toSlice())
    expect recording.end()

    f.capture.file = document
    expect f.capture.adoptVideo()
    let timeline = TimelineBar.create(f.main, ref f.gui.root)
    f.main.timeline = timeline

    // Playback reads a clock the test holds, so a stalled machine does not run it to the end.
    timeline.pinnedClock = 10_000_000
    timeline.togglePlay()
    defer timeline.stop()
    var event = TimerEvent{timer: unwrap timeline.playTimer}
    waitForPlaybackBuffer(timeline)
    timeline.IWnd.onTimerEvent(ref event)
    Swag.require(timeline.audioReader != null and timeline.audioVoices[0] != null)
    let sound = unwrap timeline.audioReader.audioTrack(0)
    let voice = unwrap timeline.audioVoices[0]
    expect voice.pause()
    expect voice.seekSampleFrame(sound.sampleFrameCount())

    timeline.playFrom  = 0
    timeline.playStart = timeline.pinnedClock - 700_000
    while f.capture.playhead < 7
    {
        Swag.require(timeline.isPlaying() and not timeline.decoder.hasFailed())
        timeline.IWnd.onTimerEvent(ref event)
        Threading.Thread.yield()
    }

    Swag.require(f.capture.playhead >= 7 and timeline.isPlaying())
    Swag.require(f.capture.playbackPlanar)
    let rendered = f.capture.toImage()
    Swag.require(f.capture.backTexturePlanar and rendered.pixelColor(8, 8).argb == Argb.White)

    expect voice.pause()
    expect voice.seekSampleFrame(2_400)
    timeline.audioClockLast = sound.timelineStartSeconds() + voice.playbackPositionSeconds()
    timeline.playFrom       = 0
    timeline.playStart      = timeline.pinnedClock - 800_000
    while f.capture.playhead < 8
    {
        Swag.require(timeline.isPlaying() and not timeline.decoder.hasFailed())
        timeline.IWnd.onTimerEvent(ref event)
        Threading.Thread.yield()
    }

    Swag.require(f.capture.playhead >= 8)

    timeline.togglePlay()
    Swag.require(not timeline.isPlaying() and f.capture.playbackPlanar)

    timeline.stop()
    Swag.require(not f.capture.playbackPlanar)
    Swag.require(f.capture.backImg.pixelColor(8, 8).argb == Argb.White)

    timeline.setPosition({0, 0, 600, TimelineHeight})
    let frames = unwrap f.capture.frames
    timeline.seek(timeline.trackX(frames.timeOf(2) + 1_000))
    Swag.require(timeline.seekTimer != null and f.capture.playhead >= 8)
    var seekEvent = TimerEvent{timer: timeline.seekTimer}
    while f.capture.playhead != 2
    {
        Swag.require(timeline.seekTimer != null and not timeline.decoder.hasFailed())
        timeline.IWnd.onTimerEvent(ref seekEvent)
        Threading.Thread.yield()
    }

    Swag.require(not timeline.isPlaying() and timeline.seekTimer == null and f.capture.playbackPlanar)

    timeline.seek(timeline.trackX(frames.timeOf(4) + 1_000))
    timeline.togglePlay()
    Swag.require(timeline.seekTimer == null and timeline.isPlaying() and timeline.decoder.firstFrame == 4)
    waitForPlaybackBuffer(timeline)

    var replayEvent = TimerEvent{timer: timeline.playTimer}
    timeline.IWnd.onTimerEvent(ref replayEvent)
    Swag.require(f.capture.playhead == 4)
    timeline.togglePlay()

    // The audio reader and decoder worker can still hold the MP4 after a pause. Deleting
    // the edited recent capture must close both before moving its files to the trash.
    f.capture.changed = true
    expect f.capture.save()
    g_Library.addFile(document)
    let trashed = Path.combine(Library.getTrashFolder(), Path.fileName(document) orelse "")
    defer discard catch Capture.deleteFiles(trashed)
    timeline.togglePlay()
    Swag.require(g_Library.removeFile(document))
    Swag.require(not File.exists(document) and not File.exists(source))
    Swag.require(File.exists(trashed) and File.exists(Capture.mediaPathOf(trashed, .Video)))
    Swag.require(timeline.audioReader == null and not timeline.isPlaying())
}

// A video without sound is opened for its audio once; later plays remember it has none, until the
// capture's media is released.
#test
{
    var f: HeadlessFixture
    f.setup()
    defer f.shutdown()

    let document = testTempCapturePath()
    let source   = Capture.mediaPathOf(document, .Video)
    defer
    {
        f.capture.closeMedia()
        discard catch Capture.deleteFiles(document)
    }

    let picture = Image.create(64, 48, .BGRA8)
    picture.fill(Argb.White)
    var recording = expect Mp4.SoftwareRecording.createVideoOnly(source, 64, 48, 1_000_000)
    for frame in 10_u64
    {
        expect recording.addFrame(ref picture, FrameSlot{frame, frame * 100_000, 100_000, 0})
    }

    expect recording.end()

    f.capture.file = document
    expect f.capture.adoptVideo()
    let timeline = TimelineBar.create(f.main, ref f.gui.root)
    f.main.timeline = timeline

    func playUntilClockStarts(timeline: *TimelineBar)
    {
        timeline.togglePlay()
        var event = TimerEvent{timer: unwrap timeline.playTimer}
        waitForPlaybackBuffer(timeline)
        timeline.IWnd.onTimerEvent(ref event)
        Swag.require(timeline.playStart != 0)
    }

    playUntilClockStarts(timeline)
    Swag.require(timeline.audioReader == null and Path.equals(timeline.silentPath, source))
    timeline.togglePlay()

    playUntilClockStarts(timeline)
    Swag.require(timeline.audioReader == null and Path.equals(timeline.silentPath, source))
    timeline.togglePlay()

    timeline.releaseCaptureMedia(document)
    Swag.require(timeline.silentPath.isEmpty())
}

// Switching captures disposes the old audio identity before the former document is removed.
#test
{
    var f: HeadlessFixture
    f.setup()
    defer f.shutdown()

    let timeline = TimelineBar.create(f.main, ref f.gui.root)
    f.main.timeline = timeline
    defer timeline.stop()
    timeline.resize(800, TimelineHeight)
    discard timeline.capture()
    timeline.audioPath  = "former.mp4"
    timeline.silentPath = "former.mp4"

    let current = Memory.new!{Capture}()
    f.editView.setCapture(current)
    f.capture = current
    discard timeline.capture()
    Swag.require(timeline.audioPath.isEmpty() and timeline.silentPath.isEmpty())
}
