#global private

using Core, Pixel, Gui, Video, Audio, Viewers

// A generated H.264 field scene decodes at its declared rate and changes when the viewer seeks.
#test
{
    Swag.require(Sound.acquireEngine(.NoSound))
    defer Sound.releaseEngine()
    var host: Testing.HeadlessHost
    host.setup(640, 360)
    let fileName = scopeTestFixturePath("mp4/synthetic-field.mp4")
    var result   = openTestViewer(Film.viewerPlugin(), ref host.root, fileName)
    let view     = assume cast(*Film.Panel, result.view)
    let progress = unwrap result.readLoadingProgress
    let loading  = unwrap result.isLoading
    view.autoPlayPending = false
    Swag.require(progress().phase == .Opening)
    waitForVideoOpen(view)
    Swag.require(progress().phase == .ReadingFirstPage)
    waitForVideoFrame(view)
    Swag.require(view.hasFrame and not loading())

    Swag.require(view.video.width() == 320 and view.video.height() == 180)
    Swag.require(view.video.frameCount() == 150)
    Swag.require(Math.isEqualEpsilon(view.video.frameRate().framesPerSecond(), 25, 0.01))
    Swag.require(Math.isEqualEpsilon(view.video.durationInSeconds(), 6, 0.01))
    Swag.require(view.frameIndex == 0 and not view.hasFailure)
    let opening = host.render(ref host.root)
    Swag.require(opening.isValid())

    view.seekFrame(75)
    waitForVideoFrame(view)
    Swag.require(view.frameIndex == 75 and not view.hasFailure)
    let middle = host.render(ref host.root)
    Swag.require(middle.isValid() and not Slice.equals(opening.pixels.toSlice(), middle.pixels.toSlice()))
}

// Opening fades are excluded; histogram selection returns a representative later scene.
#test
{
    let path = Testing.tempFilePath("scope-thumbnail-fade-", ".y4m")
    defer catch File.delete(path)
    var clip = expect Clip.create(64, 48, expect FrameRate.create(24_000, 1_001))
    for index in 20
    {
        var image = Image.create(64, 48, .RGB8)
        image.fill(index < 5 ? Color.fromRgb(0, 0, 0) : Color.fromRgb(56, 189, 248))
        expect clip.addFrame(image)
    }

    expect clip.save(path)
    let thumbnail = expect Film.loadThumbnail(path)
    let color     = thumbnail.pixelColor(32, 24)
    Swag.require(color.g > 160 and color.b > 200)
    let information = MediaInfoData.fromVideoThumbnail(ref thumbnail)
    Swag.require(information.rows.count == 8)
    Swag.require(information.rows[1].field == .Codec and information.rows[1].value == "Uncompressed YUV")
    Swag.require(information.rows[2].field == .Dimensions and information.rows[2].value == "64 × 48 px")
    Swag.require(information.rows[3].field == .AspectRatio and information.rows[3].value == "4:3")
    Swag.require(information.rows[4].field == .FrameRate)
    Swag.require(information.rows[5].field == .FrameRateRatio and information.rows[5].value == "24000/1001")
    Swag.require(information.rows[6].field == .Frames and information.rows[7].field == .Bitrate)

    var candidates: Array!{Film.ThumbnailCandidate}
    for color in [Color.fromRgb(0, 0, 0), Color.fromRgb(255, 255, 255), Color.fromRgb(56, 189, 248)]
    {
        var candidate: Film.ThumbnailCandidate
        candidate.image = Image.create(32, 24, .RGB8)
        candidate.image.fill(color)
        candidate.analyze()
        candidates.add(#move candidate)
    }

    Swag.require(not candidates[0].usable and not candidates[1].usable and candidates[2].usable)
    Swag.require(Film.representativeThumbnail(candidates.toSlice()) == 2)
}

// MP4's duration-based rate stays labeled as an average through the thumbnail cache.
#test
{
    var video     = expect Reader.open(videoAvcFixturePath())
    var thumbnail = Image.create(1, 1, .RGB8)
    Film.labelVideoInformation(ref thumbnail, ref video)
    let information = MediaInfoData.fromVideoThumbnail(ref thumbnail)
    Swag.require(Film.distinctPresentationCadence(ref video) == 0)
    var foundAverage = false
    for row in information.rows
    {
        if row.field == .AverageFrameRate
        {
            foundAverage = row.value == "25.000 fps"
        }

        Swag.require(row.field != .Cadence)
    }

    Swag.require(foundAverage)
}

// MP4 keeps its exact aspect ratios beside the rounded size in the viewer and thumbnail.
#test
{
    var clip  = expect Clip.create(32, 16, expect FrameRate.create(24, 1))
    var image = Image.create(32, 16, .RGB8)
    image.fill(Color.fromRgb(48, 96, 160))
    expect clip.addFrame(image)

    var options: Mp4.EncodeOptions
    options.pixelAspectWidth  = 16
    options.pixelAspectHeight = 15
    let path = Testing.tempFilePath("scope-video-sample-aspect-", ".mp4")
    defer discard catch File.delete(path)
    expect clip.save(path, options)

    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, path, false)
    let view   = assume cast(*Film.Panel, window.instances[window.activeChoiceIndex].view)
    waitForVideoFrame(view)
    let info = videoInformationText(view, ref host.surfaceWnd)
    Swag.require(Utf8.contains(info, "Display size\n34 × 16 px"), info)
    Swag.require(Utf8.contains(info, "Aspect ratio\n32:15"), info)
    Swag.require(Utf8.contains(info, "Pixel aspect ratio\n16:15"), info)

    var thumbnail = Image.create(1, 1, .RGB8)
    Film.labelVideoInformation(ref thumbnail, ref view.video)
    let cached = MediaInfoData.fromVideoThumbnail(ref thumbnail)
    Swag.require(cached.rows[3].field == .DisplaySize and cached.rows[3].value == "34 × 16 px")
    Swag.require(cached.rows[4].field == .AspectRatio and cached.rows[4].value == "32:15")
    Swag.require(cached.rows[5].field == .PixelAspectRatio and cached.rows[5].value == "16:15")
}

// MP4 authored rotation follows an anamorphic frame into its view, thumbnail and export.
#test
{
    var clip  = expect Clip.create(32, 16, expect FrameRate.create(24, 1))
    var image = Image.create(32, 16, .RGB8)
    for index in image.pixels.count
    {
        image.pixels[index] = (index / 3) % 32 < 16 ? 32 : 224
    }

    expect clip.addFrame(image)
    expect clip.addFrame(image)

    var options: Mp4.EncodeOptions
    options.pixelAspectWidth  = 16
    options.pixelAspectHeight = 15
    var bytes = expect clip.encodeToBytes("rotated.mp4", options)
    let tag   = Utf8.indexOf(bytes.toSlice(), "tkhd")
    Swag.require(tag != Swag.U64.Max and bytes[tag + 4] == 1)

    // Change the version 1 track matrix from identity to a clockwise quarter turn.
    let matrix = tag + 56
    bytes[matrix + 1]  = 0
    bytes[matrix + 5]  = 1
    bytes[matrix + 12] = 0xFF
    bytes[matrix + 13] = 0xFF
    bytes[matrix + 17] = 0
    let path = Testing.tempFilePath("scope-rotated-video-", ".mp4")
    defer discard catch File.delete(path)
    expect File.writeAllBytes(path, bytes.toSlice())

    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, path, false)
    let view   = assume cast(*Film.Panel, window.instances[window.activeChoiceIndex].view)
    waitForVideoFrame(view)
    Swag.require(view.imageView.rotationQuarterTurns == 1)
    view.seekFrame(1)
    waitForVideoFrame(view)
    Swag.require(view.frameIndex == 1 and view.imageView.rotationQuarterTurns == 1)
    let info = videoInformationText(view, ref host.surfaceWnd)
    Swag.require(Utf8.contains(info, "Display size\n16 × 34 px"), info)
    Swag.require(Utf8.contains(info, "Aspect ratio\n15:32"), info)
    Swag.require(Utf8.contains(info, "Pixel aspect ratio\n16:15"), info)

    let exported = expect Film.decodeShownFrame(path, 1)
    Swag.require(exported.width == 16 and exported.height == 34)
    Swag.require(exported.pixelColor(8, 3).r < 80 and exported.pixelColor(8, 28).r > 180)

    let thumbnail = expect Film.loadThumbnail(path)
    Swag.require(thumbnail.width == 16 and thumbnail.height == 34)
    Swag.require(thumbnail.pixelColor(8, 3).r < 80 and thumbnail.pixelColor(8, 28).r > 180)
    let cached = MediaInfoData.fromVideoThumbnail(ref thumbnail)
    Swag.require(cached.rows[3].field == .DisplaySize and cached.rows[3].value == "16 × 34 px")
    Swag.require(cached.rows[4].field == .AspectRatio and cached.rows[4].value == "15:32")
}

// The file's technical reading includes its picture codec, geometry and rate, overall
// throughput, and the audio tracks discovered after the first frame.
#test
{
    Swag.require(Sound.acquireEngine(.NoSound))
    defer Sound.releaseEngine()
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, videoMatroskaFixturePath(), false)
    let view   = assume cast(*Film.Panel, window.instances[window.activeChoiceIndex].view)
    waitForVideoFrame(view)
    waitForVideoAudio(view, 2)
    window.toggleInformation()
    window.infoSheet.selectPage(1)
    let information = window.infoSheet.text()
    Swag.require(Utf8.contains(information, "H.264 / AVC"))
    Swag.require(Utf8.contains(information, "Aspect ratio"))
    if view.video.frameRate().denominator() > 1
    {
        Swag.require(Utf8.contains(information, "Frame rate ratio"))
    }

    Swag.require(Utf8.contains(information, "Approx. bitrate"))
    Swag.require(Utf8.contains(information, "Audio tracks · 2\n1 "))
    Swag.require(Utf8.contains(information, " Hz · ") and not Utf8.contains(information, "Subtitle tracks"))
}

// A container can misstate its rate. The reader corrects it from the times its first pictures
// carry, long before it knows how many there are, and the footer and the sheet follow it.
#test
{
    // The picture track's DefaultDuration declares 40 ms; one millisecond reads as 1000 fps.
    var bytes = expect File.readAllBytes(videoMatroskaFixturePath().toString())
    const Declared: [8] u8 = [0x23, 0xE3, 0x83, 0x84, 0x02, 0x62, 0x5A, 0x00]
    Swag.require(Slice.equals(bytes.toSlice()[356 until 364], Declared))
    bytes[360] = 0x00
    bytes[361] = 0x0F
    bytes[362] = 0x42
    bytes[363] = 0x40
    let fileName = Testing.tempFilePath("scope-video-misstated-", ".mkv")
    defer discard catch File.delete(fileName)
    expect File.writeAllBytes(fileName, bytes.toSlice())

    Swag.require(Sound.acquireEngine(.NoSound))
    defer Sound.releaseEngine()
    var host: Testing.HeadlessHost
    host.setup(640, 360)
    var result = openTestViewer(Film.viewerPlugin(), ref host.root, fileName)
    Swag.require(result.view != null)
    let view = assume cast(*Film.Panel, result.view)

    // A parked film decodes the picture it stands on and nothing more, so the count stays unknown.
    view.autoPlayPending = false
    waitForVideoFrame(view)
    Swag.require(view.video.frameCount() == 0 and Math.isEqualEpsilon(view.video.frameRate().framesPerSecond(), 25, 0.01))
    Swag.require(Utf8.contains(view.details, " · 25.00 fps"), view.details)
    let information = videoInformationText(view, ref host.root)
    Swag.require(Utf8.contains(information, "Frame rate\n25") and not Utf8.contains(information, "1000"), information)
}

// The first lively picture is kept without decoding the other positions: contrast decides, a flat
// colour or a mostly dark frame does not qualify.
#test
{
    var flat: Film.ThumbnailCandidate
    flat.image = Image.create(32, 24, .RGB8)
    flat.image.fill(Color.fromRgb(56, 189, 248))
    flat.analyze()
    Swag.require(flat.usable and not flat.lively)

    var bands: Film.ThumbnailCandidate
    bands.image = Image.create(32, 24, .RGB8)
    for index in bands.image.pixels.count
    {
        bands.image.pixels[index] = cast(u8, ((index / 3) % 32) * 8)
    }

    bands.analyze()
    Swag.require(bands.usable and bands.lively)
}

// Bilinear reduction can flatten a detailed picture; judge its source before shrinking the tile.
#test
{
    var candidate: Film.ThumbnailCandidate
    candidate.image = Image.create(1024, 768, .RGB8)
    let pixels = candidate.image.pixels.storage()
    var random = 0x12345678_u32
    for index in candidate.image.pixels.count
    {
        random        = random ^ (random << 13)
        random        = random ^ (random >> 17)
        random        = random ^ (random << 5)
        pixels[index] = cast(u8, random >> 24)
    }

    candidate.prepare(256)
    Swag.require(candidate.usable and candidate.lively)
    Swag.require(candidate.image.width == 256 and candidate.image.height == 192)
}

// The black bands a film was encoded with are trimmed from every edge; a frame dark from edge to
// edge is a dark scene and stays whole.
#test
{
    var boxed = Image.create(64, 48, .RGB8)
    Memory.set(boxed.pixels.storage(), 0, boxed.pixels.count)
    for y in 6 until 42
    {
        for x in 4 until 60
        {
            let pixel = boxed.pixels.storage() + cast(u64, y) * cast(u64, boxed.rowStride) + cast(u64, x) * 3
            Memory.set(pixel, 160, 3)
        }
    }

    Film.trimLetterbox(ref boxed)
    Swag.require(boxed.width == 56 and boxed.height == 36)

    var night = Image.create(64, 48, .RGB8)
    Memory.set(night.pixels.storage(), 8, night.pixels.count)
    Film.trimLetterbox(ref night)
    Swag.require(night.width == 64 and night.height == 48)
}

// The duration a thumbnail carries comes back from its metadata and reads the way players write it.
#test
{
    var image = Image.create(4, 4, .RGB8)
    Swag.require(thumbnailDuration(ref image) == 0)
    var record: ImageMetadata
    record.tag   = Viewer.ThumbnailDurationTag
    record.value = "7083"
    image.metadata.add(#move record)
    Swag.require(thumbnailDuration(ref image) == 7083)
    Swag.require(formatDuration(7083) == "1:58:03" and
                 formatDuration(65) == "1:05" and
                 formatDuration(9) == "0:09")
}

// Both decoder paths propagate failure into the producer's catch before the queue reports it.
#test
{
    for planar in [false, true]
    {
        var view: Film.Panel
        view.planar = planar
        view.slots.resize(1)
        view.freeSlots.add(0)
        let produced = view.produceOne()
        Swag.require(not produced and view.hasFailure)
        Swag.require(view.failureText == failureShape(appStrings().ui_FailureUnreadable, "video reader has no open stream"))
        Swag.require(view.inFlight == 0 and view.ready.isEmpty() and view.freeSlots.count == 1)
    }
}

func countVideoLoadingChange(wnd: *Wnd)
{
    let count = cast(*u32, unwrap wnd.userData)
    deref count += 1
}

// Answers a movie that has been played through with the continuation stored on the view.
func answerVideoEnd(wnd: *Wnd)->Viewer.Continuation
{
    let answer = cast(*Viewer.Continuation, unwrap wnd.userData)
    return deref answer
}

// Runs the movie on screen to its end and lets the transport act on the host's answer.
func playVideoThrough(view: *Film.Panel)
{
    let count = view.video.frameCount()
    view.seekFrame(count - 1)
    waitForVideoFrame(view)
    Swag.require(view.frameIndex == count - 1 and view.playing)

    // No sound owns this clock, so pushing it past the end is exactly what real time would do.
    view.elapsed = view.video.durationInSeconds() + 1
    view.updatePlayback()
}

// Opens the reader and stops after the GUI publishes it, before the first picture is published.
internal func waitForVideoOpen(view: *Film.Panel)
{
    Threading.waitUntil("the film to open", func|view|()->bool
    {
        view.updatePlayback()
        return view.openFinished
    })

    Swag.require(view.openFinished, Format.toString("open % · state % · failure %", view.openFinished, Atomic.get(ref view.openState), view.openFailure.text()))
}

internal func waitForVideoFrame(view: *Film.Panel)
{
    // Playback runs a producer ahead of the clock, so a picture reaches the screen only when
    // the viewer is next pumped. Drive that pump until the requested picture is published.
    Threading.waitUntil("the requested picture of the film", func|view|()->bool
    {
        view.updatePlayback()
        return view.openFinished and not view.awaitingFrame
    })

    Swag.require(view.openFinished and not view.awaitingFrame, Format.toString("open % · state % · waiting % · playing % · frame % · failure %", view.openFinished, Atomic.get(ref view.openState), view.awaitingFrame, view.playing, view.hasFrame, view.openFailure.text()))
}

// Withholds every free slot and drains any in-flight decode, so a test can observe a loading state.
//
// A fast background producer must not decide whether a test sees the requested wait overlay.
func holdVideoProducer(view: *Film.Panel)
{
    Threading.waitUntil("the decode in flight to end", func|view|()->bool
    {
        Sync.scopedLock(ref view.queueLock)
        view.ready.clear()
        view.freeSlots.clear()
        return view.inFlight == 0
    })
}

// Hands back every slot [[holdVideoProducer]] withheld, and wakes the producer.
func releaseVideoProducer(view: *Film.Panel)
{
    scope
    {
        Sync.scopedLock(ref view.queueLock)
        Swag.require(not view.inFlight and view.ready.isEmpty() and view.freeSlots.isEmpty())
        for index in view.slotCount
        {
            view.freeSlots.add(cast(u32, index))
        }
    }

    view.decodeWake.signal()
}

internal func waitForVideoAudio(view: *Film.Panel, count: u32)
{
    // The decoder can publish tracks before the viewer has installed their first voice.
    Threading.waitUntil("the sound tracks of the film and its voice", func|view, count|()->bool
    {
        view.updatePlayback()
        return not view.video.isIndexing() and view.video.audioTrackCount() == count and view.voice != null
    })

    Swag.require(view.video.audioTrackCount() == count and view.voice != null)
}

func waitForVideoVoicePlaying(view: *Film.Panel)
{
    Swag.require(view.voice != null)
    Threading.waitUntil("the voice of the film to play", func|view|()->bool
    {
        view.updatePlayback()
        return view.voice != null and view.voice.isPlaying()
    })

    Swag.require(view.voice != null and view.voice.isPlaying())
}

func videoAudioFixturePath()->String => scopeTestFixturePath("mp4/glint-aac-mjpeg.mp4")
func videoAvcFixturePath()->String   => scopeTestFixturePath("mp4/ffmpeg-h264-baseline.mp4")
internal func videoMatroskaFixturePath()->String => scopeTestFixturePath("mkv/ffmpeg-h264-two-aac.mkv")

// Times a film told its host that its contribution to the information sheet changed.
var g_VideoInformationChanges: u32

func countVideoInformationChange(_: *Wnd)
{
    g_VideoInformationChanges += 1
}

// Describes the film's contribution to the information sheet and returns what it reads.
func videoInformationText(view: *Film.Panel, parent: *Wnd)->String
{
    let sheet = InfoSheet.create(parent)
    view.information.describe(sheet)
    return sheet.text()
}

// A same-stem sidecar is discovered, selected, and presented on the movie clock. Rendering
// preferences and manual synchronization are available from the same track menu.
#test
{
    let fileName = expect videoPreviewFile("scope-video-subtitle-", ".mp4")
    let folder   = unwrap Path.directoryName(fileName)
    let stem     = unwrap Path.fileNameWithoutExtension(fileName)
    let sidecar  = Path.combine(folder, Format.toString("%.fr.SRT", stem))
    let attached = Path.combine(folder, Format.toString("scope-attached-%.srt", Guid64.random()))
    let replaced = Path.combine(folder, Format.toString("scope-attached-%.vtt", Guid64.random()))
    defer
    {
        discard catch File.delete(sidecar)
        discard catch File.delete(attached)
        discard catch File.delete(replaced)
        discard catch File.delete(fileName)
    }

    expect File.writeAllBytes(sidecar, "1\n00:00:00,000 --> 00:00:00,400\nOpening caption\n\n2\n00:00:00,500 --> 00:00:00,900\nSecond caption\n")

    let savedSettings = Film.g_SubtitleSettings
    defer Film.g_SubtitleSettings = savedSettings
    Film.g_SubtitleSettings = {}

    let standalone = expect Subtitle.Track.loadOwned(sidecar)
    #assert(#typeof(standalone) == *Subtitle.Track)
    let standaloneText = standalone.cueContent(0)
    Swag.require(standaloneText == "Opening caption")
    Subtitle.Track.destroy(standalone)

    var host: Testing.HeadlessHost
    host.setup(720, 420)
    defer discard catch host.app.setLanguage(ReferenceLanguage)
    var services: Viewer.HostServices
    services.reportInformationChanged = ref countVideoInformationChange
    let commands = Wnd.create!{Wnd}(ref host.root, {0, 0, 480, 36})
    var result   = openTestViewer(Film.viewerPlugin(), ref host.root, fileName, commandParent: commands, services: services)
    Swag.require(result.view != null)
    let view = assume cast(*Film.Panel, result.view)
    waitForVideoFrame(view)
    view.playing = false
    view.elapsed = 0

    view.finishSubtitles()
    view.refreshSubtitle()
    Swag.require(view.subtitleOverlay.sidecars.count == 1 and view.subtitleSource == .Sidecar)
    Swag.require(view.subtitleReady)

    // The sheet lists the subtitle files beside the film after its own tracks, and follows a file
    // the reader attaches, then replaces.
    var information = videoInformationText(view, ref host.root)
    let listed      = Format.toString("Subtitle tracks · 1\n1 %.fr\nSubRip · External File", stem)
    Swag.require(Utf8.contains(information, listed.toString()), information)
    expect File.writeAllBytes(attached, "1\n00:00:00,000 --> 00:00:00,400\nAttached caption\n")
    expect File.writeAllBytes(replaced, "WEBVTT\n\n00:00:00.000 --> 00:00:00.400\nReplacing caption\n")
    for file in [attached, replaced]
    {
        let changes = g_VideoInformationChanges
        view.loadSubtitle(file.toString())
        view.subtitleLoad.task.wait()
        view.finishSubtitleLoad()
        Swag.require(g_VideoInformationChanges > changes)
    }

    information = videoInformationText(view, ref host.root)
    Swag.require(Utf8.contains(information, "Subtitle tracks · 2\n"), information)
    let replacement = Format.toString("\n2 %\nWebVTT · External File", unwrap Path.fileNameWithoutExtension(replaced))
    Swag.require(Utf8.contains(information, replacement.toString()), information)

    // A change of language rebuilds the sheet: where an attached file comes from is said anew.
    let beforeLanguage = g_VideoInformationChanges
    expect host.app.setLanguage("fr")
    host.notify(.LanguageChanged)
    information = videoInformationText(view, ref host.root)
    Swag.require(g_VideoInformationChanges > beforeLanguage)
    Swag.require(Utf8.contains(information, "WebVTT · Fichier externe"), information)
    expect host.app.setLanguage(ReferenceLanguage)
    host.notify(.LanguageChanged)
    view.selectSubtitle(.Sidecar, 0)
    var tracks: OptionSheet.Page
    view.describeTracks(ref tracks)
    let track = view.subtitleOverlay.sidecars[0]
    var name  = Film.subtitleTrackTitle(0, track.displayName())
    name += Film.subtitleTrackLanguage(track.languageTag())
    var selected = false
    for ref row in tracks.rows where row.kind == .Choice and row.checked
    {
        Swag.require(row.label.text == name)
        selected = true
    }

    Swag.require(selected)
    let opening = view.subtitleOverlay.sidecars[0].cueContent(0)
    Swag.require(opening == "Opening caption")
    Swag.require(view.subtitleOverlay.text == "Opening caption")
    view.seekSeconds(0.6)
    waitForVideoFrame(view)
    view.refreshSubtitle()
    Swag.require(view.subtitleOverlay.text == "Second caption")

    view.subtitleDelay = -0.5
    view.subtitleSettingsChanged()
    Swag.require(view.subtitleOverlay.text == "Opening caption")

    // The track sheet shows the delay and tracks directly and opens the appearance settings.
    let strings = Film.texts()
    host.activateOptionRowWhenShown(strings.ui_SubtitleAppearance)
    host.thenActivateOptionRow(strings.ui_SubtitleSize)
    host.thenActivateOptionRow(strings.ui_SubtitleSizeLarge)
    view.showTracks()
    Swag.require(host.autoHandled)
    Swag.require(Film.g_SubtitleSettings.size == .Large)

    host.activateOptionRowWhenShown(strings.ui_SubtitleDelay, step: 10)
    view.showTracks()
    Swag.require(Math.isEqualEpsilon(view.subtitleDelay, 0, 0.0001))
    view.subtitleDelay = 0.25
    host.activateOptionRowWhenShown(strings.ui_SubtitleDelayReset)
    host.thenActivateOptionRow(strings.ui_SubtitleOff)
    view.showTracks()
    Swag.require(view.subtitleDelay == 0)
    Swag.require(view.subtitleSource == .Off and view.subtitleOverlay.text.isEmpty())
    Film.g_SubtitleSettings = {}
}

// Switching files retires the old decoder immediately, before deferred GUI deletion keeps its
// frame buffers alive while the replacement allocates its H.264 contexts.
#test
{
    // Decoder retirement races need its native worker; JIT execution can finish each decode inline.
    if Swag.jit()
    {
        return
    }

    var host: Testing.HeadlessHost
    host.setup(640, 360)

    var index    = createViewerPluginRegistry()
    let window   = ViewerWindow.create(ref host.surfaceWnd, #move index)
    let fileName = videoAvcFixturePath()
    window.openFile(fileName, remember: false)
    completeViewerWindowClassification(ref host, window)
    Swag.require(window.currentView != null)
    var previous = assume cast(*Film.Panel, window.currentView)
    waitForVideoFrame(previous)
    Swag.require(previous.video.isOpen() and previous.playing)

    // Replace each decoder while it still owns its playback queue. Repeated replacements
    // exercise allocation and retirement on the actual decoder thread.
    for _ in 8
    {
        Swag.require(previous.hasFrame and previous.decode.isPending())

        window.openFile(fileName, remember: false)
        Swag.require(window.currentView == previous)
        Swag.require(window.startupTimer != null)
        host.fireTimer(window.startupTimer)
        window.choiceLoad.task.wait()
        host.pump()
        Swag.require(previous.retireRequested)
        previous.decode.wait()
        previous.frameExport.wait()
        completeViewerWindowClassification(ref host, window)

        Swag.require(window.outgoingView == previous and window.currentView == previous)
        Swag.require(previous.retired and not previous.video.isOpen())
        Swag.require(not previous.isPendingDestroy)
        let incoming = assume cast(*Film.Panel, window.instances[window.activeChoiceIndex].view)
        Swag.require(incoming != previous)
        waitForVideoFrame(incoming)
        Swag.require(incoming.playing)
        window.commitViewerTransition(incoming)
        Swag.require(previous.isPendingDestroy)
        Swag.require(window.currentView == incoming and window.outgoingView == null)
        previous = incoming
    }
}

#test
{
    // Queue depth depends on native decoder scheduling and is not stable during JIT execution.
    if Swag.jit()
    {
        return
    }

    let fileName = expect videoPreviewFile("scope-video-clock-", ".mp4", 12)
    defer discard catch File.delete(fileName)

    Swag.require(Sound.acquireEngine(.NoSound))
    defer Sound.releaseEngine()
    var sound = expect SoundFile.load(scopeTestFixturePath("wav/sample.wav"))
    var host: Testing.HeadlessHost
    host.setup(640, 360)

    let commands = Wnd.create!{Wnd}(ref host.root, {0, 0, 350, 36})
    var result   = openTestViewer(Film.viewerPlugin(), ref host.root, fileName, commandParent: commands)
    Swag.require(result.view != null)
    let view = assume cast(*Film.Panel, result.view)
    waitForVideoFrame(view)

    // Put every remaining picture in the queue before advancing the presentation clock. A
    // partially filled queue tests producer scheduling instead of the catch-up decision.
    view.playing = true
    view.clock.reset()
    view.decodeWake.signal()
    Threading.waitUntil("eleven pictures to be queued", func|view|()->bool
    {
        Sync.scopedLock(ref view.queueLock)
        return view.ready.count == 11
    })

    // A local clock follows the oldest ready picture even after a long presentation delay.
    view.elapsed = view.frameSeconds(10)
    view.updatePlayback()
    Swag.require(view.frameIndex == 1 and view.elapsed == view.frameSeconds(1))

    // A short audio lead can recover by presenting the oldest ready picture. A longer
    // offset still catches up to the sound.
    view.audio = ref sound
    view.voice = expect Voice.create(ref sound)
    view.audioClockLast = sound.timelineStartSeconds() + view.voice.playbackPositionSeconds()
    view.clock.reset()
    view.elapsed = view.frameSeconds(3)
    view.updatePlayback()
    Swag.require(view.frameIndex == 2)
    view.elapsed = view.frameSeconds(8)
    view.updatePlayback()
    Swag.require(view.frameIndex == 8)

    // The linked scene owns the clock. Capping catch-up at four frames would publish frame 4
    // instead of the frame due on the scene clock.
    view.playing      = true
    view.sceneSeconds = view.frameSeconds(10)
    view.clock.reset()
    view.updatePlayback()
    view.playing = false
    Swag.require(not view.clock.isRunning())
    Swag.require(view.frameIndex == 10)
}

// The container section identifies the declaration, including a QuickTime range left unspecified.
#test
{
    var host: Testing.HeadlessHost
    host.setup(640, 360)
    let sheet = InfoSheet.create(ref host.root)
    Film.describeIsoBmffColor(sheet, {})
    Swag.require(sheet.text().isEmpty())
    Film.describeIsoBmffColor(sheet, {kind: .Nclc, primaries: 6, transfer: 1, matrix: 273})
    Swag.require(Utf8.contains(sheet.text(), "ISO-BMFF Sample Entry Color\nColor declaration\nnclc\nSample range\nUnspecified\nPrimaries\nSMPTE 170M · H.273 6\nTransfer\nBT.709 · H.273 1\nMatrix\nH.273 273"), sheet.text())
}

#test
{
    let fileName = expect videoPreviewFile("scope-video-", ".mp4")
    defer discard catch File.delete(fileName)

    var host: Testing.HeadlessHost
    host.setup(640, 360)
    host.setReducedMotion(true)

    let commands = Wnd.create!{Wnd}(ref host.root, {0, 0, 350, 36})
    var result   = openTestViewer(Film.viewerPlugin(), ref host.root, fileName, commandParent: commands)
    Swag.require(result.view != null)
    let view = assume cast(*Film.Panel, result.view)
    waitForVideoFrame(view)
    Swag.require(view.video.frameCount() == 4)
    Swag.require(result.sidePanelButton == null and result.sidePanelHost == null)
    var information = InfoSheet.create(ref host.root)
    view.describeInformation(information)
    Swag.require(Utf8.contains(information.text(), "160 × 90 px"))
    Swag.require(Utf8.contains(information.text(), "Frames\n4"))
    Swag.require(Utf8.contains(information.text(), "ISO-BMFF File Type\nMajor brand\nisom\nMinor version\n512\nCompatible brands\nisom · iso2 · mp41"))
    Swag.require(view.frameIndex == 0 and view.playing)
    Swag.require(view.playButton.icon.index == cast(s32, ThemeIcons.Pause))
    view.togglePlayback()
    Swag.require(not view.playing)

    var nextFrame = KeyEvent{kind: .Pressed, key: .Right, modifiers: .Control}
    view.sendEvent(ref nextFrame)
    waitForVideoFrame(view)
    Swag.require(nextFrame.accepted and view.frameIndex == 1 and not view.playing)
    var previousFrame = KeyEvent{kind: .Pressed, key: .Left, modifiers: .Control}
    view.sendEvent(ref previousFrame)
    waitForVideoFrame(view)
    Swag.require(previousFrame.accepted and view.frameIndex == 0 and not view.playing)
    view.sendCommandEvent(Film.FilmCommands.Volume, ["percent:", "25"])
    Swag.require(view.volume == 0.25_f32)
    view.sendCommandEvent("scope.video.goToFrame", ["position: 3"])
    waitForVideoFrame(view)
    Swag.require(view.frameIndex == 2 and not view.playing)
    view.sendCommandEvent("scope.video.goToFrame", ["position:", "1"])
    waitForVideoFrame(view)
    Swag.require(view.frameIndex == 0)
    var previousAtStart = KeyEvent{kind: .Pressed, key: .Left, modifiers: .Control}
    view.sendEvent(ref previousAtStart)
    Swag.require(previousAtStart.accepted and view.frameIndex == 0)
    view.togglePlayback()
    let frameBeforePausedStep = view.frameIndex
    var nextWhilePlaying      = KeyEvent{kind: .Pressed, key: .Right, modifiers: .Control}
    view.sendEvent(ref nextWhilePlaying)
    waitForVideoFrame(view)
    Swag.require(nextWhilePlaying.accepted and not view.playing and view.frameIndex == frameBeforePausedStep + 1)

    // A Motion JPEG stream has no planes to hand over, so the queue holds packed pictures.
    Swag.require(not view.planar)
    Swag.require(view.details.indexOf("160 × ") != Swag.U64.Max and view.details.indexOf(" fps") != Swag.U64.Max)
    Swag.require(view.timeText() == "0:00 / 0:01")

    view.seekFrame(2)
    waitForVideoFrame(view)
    Swag.require(view.frameIndex == 2)
    var reading: ViewerReadingState
    reading.capture(ref result, "video", "")
    view.seekFrame(0)
    waitForVideoFrame(view)
    reading.applySettings(ref result)
    discard reading.restore(ref result)
    waitForVideoFrame(view)
    Swag.require(view.frameIndex == 2 and not view.playing)
    view.seekRelative(-10)
    Swag.require(view.seekOverlay!.isLocallyVisible() and
                 view.seekOverlay.direction == -1 and
                 view.seekOverlay.text == "-10")
    Swag.require(view.seekOverlay.presentationOffset == {} and view.seekOverlay.presentationScale == Math.Point{1, 1})
    Swag.require(view.seekOverlay.position.vertCenter() > view.clientRect().vertCenter())
    waitForVideoFrame(view)
    Swag.require(view.frameIndex == 0)
    view.seekRelative(10)
    Swag.require(view.seekOverlay.isLocallyVisible() and
                 view.seekOverlay.direction == 1 and
                 view.seekOverlay.text == "+10")
    waitForVideoFrame(view)
    Swag.require(view.frameIndex == 3)
    view.timeline.setValue(3)
    waitForVideoFrame(view)
    Swag.require(view.frameIndex == 3)
    view.togglePlayback()
    Swag.require(view.playing)
    view.togglePlayback()
    Swag.require(not view.playing)
    view.stopPlayback()
    waitForVideoFrame(view)
    Swag.require(view.frameIndex == 0 and view.elapsed == 0)

    // Play pressed while a seek is pending must honor the new target, even though
    // the last frame is still displayed and normally makes Play start from zero.
    view.seekFrame(3)
    waitForVideoFrame(view)
    holdVideoProducer(view)
    view.seekFrame(1)
    view.requestPlaybackToggle()
    Swag.require(view.playing and view.awaitingFrame and view.currentSeconds() == view.frameSeconds(1))
    releaseVideoProducer(view)
    waitForVideoFrame(view)
    Swag.require(view.frameIndex == 1)
}

// The windowed transport uses the same picture bounds at rest and while a control is in use.
#test
{
    let fileName = expect videoPreviewFileAt(Testing.tempFilePath("scope-windowed-video-transport-", ".avi"))
    defer discard catch File.delete(fileName)
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, fileName, false)
    defer host.shutdown()
    let film = assume cast(*Film.Panel, window.currentView)
    pinVideoFrame(film, 0)
    let picture = film.imageView.surfaceRect()
    window.concealViewerBar()
    Swag.require(not window.viewerBar.isVisible())

    var point = picture.center()
    host.surface.surfaceToScreen(ref point)
    host.moveMouse(point)
    Swag.require(window.viewerBar.isVisible() and film.imageView.surfaceRect() == picture)
    Swag.require(film.surfaceRect().contains(window.viewerBar.surfaceRect().center()))
    host.finishAnimations()
    Swag.require(film.subtitleOverlay.bottomObstruction > 0)

    var timeline = film.timeline.surfaceRect().center()
    host.surface.surfaceToScreen(ref timeline)
    host.mouseDown(timeline)
    Swag.require(film.timeline.dragging)
    host.fireTimer(window.viewerBarTimer)
    Swag.require(window.viewerBar.isVisible())
    host.mouseUp(timeline)
    host.fireTimer(window.viewerBarTimer)
    Swag.require(not window.viewerBar.isVisible() and film.imageView.surfaceRect() == picture)
    host.finishAnimations()
    Swag.require(film.subtitleOverlay.bottomObstruction == 0)
    host.moveMouse(timeline)
    Swag.require(not window.viewerBar.isVisible())
    host.moveMouse(timeline + Math.Point{1, 0})
    Swag.require(window.viewerBar.isVisible())

    host.fireTimer(window.viewerBarTimer)
    Swag.require(not window.viewerBar.isVisible())
    film.setFocus()
    host.keyPress(.Tab)
    Swag.require(window.viewerBar.isVisible())
}

// At rest nothing stands over the picture. A movement of the pointer brings the veils, a moment
// of stillness takes them away, even when the pointer rests on them. A press on the
// timeline seeks there, and the chips open the page of the options they name.
#test
{
    let fileName = expect videoPreviewFile("viewer.video.veils-", ".y4m")
    defer discard catch File.delete(fileName)

    var host: Testing.HeadlessHost
    host.setup(1280, 720)
    var result = openTestViewer(Film.viewerPlugin(), ref host.root, fileName, commandParent: ref host.root)
    Swag.require(result.view != null and result.commands != null)
    let view = assume cast(*Film.Panel, result.view)
    waitForVideoFrame(view)
    view.dockStyle = .Center
    host.root.applyLayout()
    if view.playing
    {
        view.togglePlayback()
    }

    Swag.require(not view.veilsShown and
                 view.bottomVeil.isLocallyVisible())
    let picturePoint = view.localToSurface(Math.Point{640, 300})
    host.moveMouse(picturePoint)
    Swag.require(view.veilsShown and view.bottomVeil.isLocallyVisible())
    Swag.require(view.timeline.position.width == view.commands.clientRect().width - 2 * Film.VeilInset + 16)

    // Still over the picture, the veils leave.
    view.settleVeils(10_000)
    Swag.require(not view.veilsShown and view.bottomVeil.isLocallyVisible() and not view.app().isCursorHidden())

    // Another move event at the same position is not new movement. The next pixel is.
    host.moveMouse(picturePoint)
    Swag.require(not view.veilsShown)
    host.moveMouse(picturePoint + Math.Point{1, 0})
    Swag.require(view.veilsShown and not view.app().isCursorHidden())
    view.settleVeils(10_000)
    Swag.require(not view.veilsShown and not view.app().isCursorHidden())

    // The first movement brings the veils back, the next one lands on their controls.
    host.moveMouse(view.playButton.surfaceRect().center())
    host.moveMouse(view.playButton.surfaceRect().center() + Math.Point{1, 0})
    Swag.require(view.veilsShown and view.veilsHeld)
    view.settleVeils(10_000)
    Swag.require(view.veilsShown and view.bottomVeil.isLocallyVisible())

    // Moving back into the picture releases the hover hold.
    host.moveMouse(picturePoint + Math.Point{2, 0})
    view.settleVeils(10_000)
    Swag.require(not view.veilsShown and not view.veilsHeld)

    // An active drag keeps the controls visible until it ends.
    host.moveMouse(view.playButton.surfaceRect().center() + Math.Point{2, 0})
    view.timelineChanging = true
    view.settleVeils(10_000)
    Swag.require(view.veilsShown)
    view.timelineChanging = false
    host.moveMouse(picturePoint + Math.Point{3, 0})
    view.settleVeils(10_000)
    Swag.require(not view.veilsShown)

    // A press on the timeline seeks to where it points.
    let timeline   = view.timeline.surfaceRect()
    let trackX     = timeline.x + 8
    let trackWidth = timeline.width - 16
    host.moveMouse(Math.Point{trackX + trackWidth * 0.75, timeline.vertCenter()})
    host.click(Math.Point{trackX + trackWidth * 0.75, timeline.vertCenter()})
    waitForVideoFrame(view)
    Swag.require(view.frameIndex == 3 and view.timeText() == "0:00 / 0:01")

    // The keys move the film too: Space plays and pauses, the arrows seek and set the volume.
    view.setFocus()
    Swag.require(view.hasFocus() and view.isFocusStop())
    host.keyPress(.Space)
    Swag.require(view.playing)
    host.keyPress(.Space)
    Swag.require(not view.playing)
    host.keyPress(.Left)
    waitForVideoFrame(view)
    Swag.require(view.frameIndex == 0)
    let volume = view.volume
    host.keyPress(.Down)
    Swag.require(view.volume < volume)

    // Playback moves the timeline without keeping the pointer chrome on screen.
    host.keyPress(.Space)
    Swag.require(view.playing)
    host.moveMouse(picturePoint)
    view.settleVeils(10_000)
    Swag.require(view.playing and not view.veilsShown)
    host.keyPress(.Space)

    // At rest the lens offers what the film is watched with, and nothing it cannot do: this film
    // has neither subtitles nor a second sound track.
    var results: Lens.Results
    var entries = Viewer.LensEntries.create(ref results, "Video", host.theme)
    view.describeLens(ref entries)
    Swag.require(results.sections.count == 1 and results.sections[0]!.entries.count == 7)
    Swag.require(results.sections[0]!.entries[0].title == appStrings().cmd_Play)
    Swag.require(results.sections[0]!.entries[1].title == Film.texts().cmd_Subtitles)
    Swag.require(results.sections[0]!.entries[2].title == Film.texts().cmd_GoToTime)
    Swag.require(results.sections[0]!.entries[3].title == Film.texts().cmd_GoToFrame)
    for ref entry in results.sections[0]!.entries
    {
        Swag.require(entry.glyph.isValid(), entry.title)
    }

    // Playback options open the speed choices, with the current rate checked.
    Swag.require(view.optionsButton.isEnabled() and
                 view.tracksButton.isEnabled() and
                 not view.volumeControl.slider.isEnabled())
    var speeds: OptionSheet.Page
    view.describeSpeeds(ref speeds)
    host.activateOptionRowWhenShown(Film.texts().ui_OptionSpeed)
    host.thenActivateOptionRow("1.5×")
    host.moveMouse(view.optionsButton.surfaceRect().center())
    host.finishAnimations()
    host.clickWnd(view.optionsButton)
    host.pumpPostedEvents()
    Swag.require(view.playbackRate == 1.5)
}

// The seek feedback is a Voltage mark with an ink keyline over the picture, which reads over a
// bright picture as over a dark one, and leaves on its own.
#test
{
    let fileName = expect videoPreviewFile("viewer.video.seek-", ".y4m")
    defer discard catch File.delete(fileName)

    var host: Testing.HeadlessHost
    host.setup(720, 420)
    var result = openTestViewer(Film.viewerPlugin(), ref host.root, fileName, commandParent: ref host.root)
    let view   = assume cast(*Film.Panel, result.view)
    waitForVideoFrame(view)
    view.dockStyle = .Center
    host.root.applyLayout()

    // A film without sound offers no sound track among its options, and its sound is off.
    var options: OptionSheet.Page
    view.describeOptions(ref options)
    for row in options.rows
    {
        Swag.require(row.label != Film.texts().ui_OptionAudio)
    }

    Swag.require(not view.volumeControl.muteButton.isEnabled() and
                 not view.volumeControl.slider.isEnabled() and
                 view.tracksButton.isEnabled())

    host.setReducedMotion(false)
    view.showSeekFeedback(10)
    Swag.require(view.seekOverlay!.timer != null and view.seekOverlay.presentationOffset.x < 0)
    let overlayTimer = view.seekOverlay.timer
    host.fireTimer(overlayTimer)
    Swag.require(not view.seekOverlay.isLocallyVisible() and view.seekOverlay.timer == null)

    host.theme.setLight()
    host.notify(.ThemeChanged)
    view.showSeekFeedback(-10)
    Swag.require(view.seekOverlay.backgroundStyle == .Transparent)
    Swag.require(Voltage.contrastRatio(Ink) >= 4.5)
    host.fireTimer(view.seekOverlay.timer)
}

// RV40 reaches the normal planar viewer and seeks across B pictures and open groups.
#test
{
    var host: Testing.HeadlessHost
    host.setup(640, 360)
    let fileName = scopeTestFixturePath("mkv/rv40-legacy-clock.mkv")
    var result   = openTestViewer(Film.viewerPlugin(), ref host.root, fileName, commandParent: ref host.root)
    Swag.require(result.view != null)
    let view = assume cast(*Film.Panel, result.view)
    waitForVideoFrame(view)
    Swag.require(view.planar and not view.hasFailure)
    Swag.require(view.video.width() == 96 and view.video.height() == 64)
    for index in [7_u64, 3, 8, 0]
    {
        view.repositionTo(index)
        view.decodeWake.signal()
        waitForVideoFrame(view)
        Swag.require(view.frameIndex == index and not view.hasFailure and view.planar)
    }
}

private struct VideoFailureCapture
{
    kind:   Viewer.FailureKind
    detail: String
}

func captureVideoFailureDiagnostic(wnd: *Wnd, diagnostic: *const Viewer.FailureDiagnostic)
{
    let captured = cast(*VideoFailureCapture, unwrap wnd.userData)
    captured.kind   = diagnostic.kind
    captured.detail = diagnostic.detail
}

#test
{
    let fileName = Gui.Testing.tempFilePath("scope-video-", ".y4m")
    defer discard catch File.delete(fileName)
    expect File.writeAllBytes(fileName, "not a video")

    var host: Testing.HeadlessHost
    host.setup(640, 360)
    var result = openTestViewer(Film.viewerPlugin(), ref host.root, fileName, commandParent: ref host.root, services: {reportFailureDiagnostic: ref captureVideoFailureDiagnostic})
    Swag.require(result.view != null and result.commands != null)
    let view = assume cast(*Film.Panel, result.view)
    var failure: VideoFailureCapture
    view.userData = ref failure
    waitForVideoFrame(view)
    Swag.require(view.openFailure.kind == .InvalidContent and not view.video.isOpen())
    Swag.require(failure.kind == view.openFailure.kind)
    Swag.require(failure.detail == view.openFailure.detail)
    Swag.require(not failure.detail.isEmpty(), failure.detail)
}

#test
{
    Swag.require(Sound.acquireEngine(.NoSound))
    defer Sound.releaseEngine()

    var host: Testing.HeadlessHost
    host.setup(640, 360)

    let commands = Wnd.create!{Wnd}(ref host.root, {0, 0, 350, 36})
    let fileName = videoAudioFixturePath()
    var result   = openTestViewer(Film.viewerPlugin(), ref host.root, fileName, commandParent: commands)
    Swag.require(result.view != null)
    let view = assume cast(*Film.Panel, result.view)
    waitForVideoFrame(view)
    Swag.require(view.volumeControl.muteButton.icon.isValid() and
                 view.volumeControl.muteButton.flags.has(.Toggle) and
                 view.volumeControl.muteButton.isEnabled())
    Swag.require(view.volumeControl.slider.isEnabled() and view.volumeControl.slider.toolTip == appStrings().ui_Volume)
    Swag.require(view.audio != null and view.voice != null and view.video.audioTrackCount() == 1)
    Swag.require(view.playing and view.voice.isPlaying())
    view.setVolume(0.35)
    Swag.require(Math.isEqualEpsilon(expect view.voice.volume(), 0.35, 0.001))
    Swag.require(view.volume == 0.35 and Math.isEqualEpsilon(view.volumeControl.slider.value(), 0.35, 0.001))
    view.volumeControl.slider.setValue(0.6)
    Swag.require(Math.isEqualEpsilon(view.volume, 0.6, 0.001) and
                 Math.isEqualEpsilon(expect view.voice.volume(), 0.6, 0.001))
    view.setVolume(0.35)
    view.setMuted(true)
    Swag.require(view.muted and view.volumeControl.muteButton.isChecked and view.volumeControl.slider.isEnabled())
    Swag.require(Math.isEqualEpsilon(expect view.voice.volume(), 0, 0.001))
    view.setMuted(false)
    Swag.require(view.volumeControl.slider.isEnabled() and Math.isEqualEpsilon(expect view.voice.volume(), 0.35, 0.001))

    holdVideoProducer(view)
    view.timeline.setValue(cast(f32, view.frameSeconds(5)))
    Swag.require(view.awaitingFrame and view.resumeAudioAfterSeek)
    releaseVideoProducer(view)
    waitForVideoFrame(view)
    Swag.require(not view.resumeAudioAfterSeek and view.voice.isPlaying())
    Swag.require(view.voice.playbackSampleFrame() == cast(u64, Math.round(view.video.frameTimestamp(5) * 44_100.0)))
    view.togglePlayback()
    Swag.require(not view.playing and not view.voice.isPlaying())
    view.stopPlayback()
    Swag.require(view.voice.playbackSampleFrame() == 0)
}

// The playback speed menu changes how fast the movie plays: an adjusted rate scales the silent
// clock and the sound together, and stays declared in the footer until reset.
#test
{
    Swag.require(Sound.acquireEngine(.NoSound))
    defer Sound.releaseEngine()

    var host: Testing.HeadlessHost
    host.setup(640, 360)

    let commands = Wnd.create!{Wnd}(ref host.root, {0, 0, 480, 36})
    let fileName = videoAudioFixturePath()
    var result   = openTestViewer(Film.viewerPlugin(), ref host.root, fileName, commandParent: commands)
    Swag.require(result.view != null)
    let view = assume cast(*Film.Panel, result.view)
    waitForVideoFrame(view)
    Swag.require(view.optionsButton.isEnabled())
    Swag.require(view.audio != null and view.voice != null)

    // Playback options read the current rate after each change.
    view.setPlaybackRate(1.5)
    var options: OptionSheet.Page
    view.describeOptions(ref options)
    Swag.require(options.rows[1].value == "1.5×")
    view.setPlaybackRate(1.25)
    var changedOptions: OptionSheet.Page
    view.describeOptions(ref changedOptions)
    Swag.require(changedOptions.rows[1].value == "1.25×")
    view.setPlaybackRate(1)

    // The speed entry rescales the voice with the clock, and the footer declares the rate.
    host.activateOptionRowWhenShown(Film.texts().ui_OptionSpeed)
    host.thenActivateOptionRow("2×")
    view.showOptions()
    Swag.require(view.playbackRate == 2)
    Swag.require(Math.isEqualEpsilon(expect view.voice.frequencyRatio(), 2, 0.001))
    Swag.require(view.details.indexOf("2×") != Swag.U64.Max)
    view.setPlaybackRate(1)
    Swag.require(view.playbackRate == 1 and view.details.indexOf("2×") == Swag.U64.Max)
    Swag.require(Math.isEqualEpsilon(expect view.voice.frequencyRatio(), 1, 0.001))
    var faster = KeyEvent{kind: .Pressed, key: .Right, modifiers: .Shift}
    view.sendEvent(ref faster)
    Swag.require(faster.accepted and view.playbackRate == 1.25)
    Swag.require(Math.isEqualEpsilon(expect view.voice.frequencyRatio(), 1.25, 0.001))
    var slower = KeyEvent{kind: .Pressed, key: .Left, modifiers: .Shift}
    view.sendEvent(ref slower)
    Swag.require(slower.accepted and view.playbackRate == 1)
    view.setPlaybackRate(2)
    var fastest = KeyEvent{kind: .Pressed, key: .Right, modifiers: .Shift}
    view.sendEvent(ref fastest)
    Swag.require(fastest.accepted and view.playbackRate == 2)
}

// The host's answer to a movie that has been played through is what the transport does with
// it: a replay restarts from the first picture without leaving the playing state, and any other
// answer parks it on the last picture.
#test
{
    let fileName = expect videoPreviewFile("scope-video-loop-", ".mp4")
    defer discard catch File.delete(fileName)

    var host: Testing.HeadlessHost
    host.setup(640, 360)

    let commands = Wnd.create!{Wnd}(ref host.root, {0, 0, 480, 36})
    var result   = openTestViewer(Film.viewerPlugin(), ref host.root, fileName, commandParent: commands, services: {reportFinished: ref answerVideoEnd})
    Swag.require(result.view != null)
    let view   = assume cast(*Film.Panel, result.view)
    var answer = Viewer.Continuation.Replay
    view.userData = ref answer
    waitForVideoFrame(view)
    Swag.require(view.playing and view.voice == null)

    playVideoThrough(view)
    waitForVideoFrame(view)
    Swag.require(view.frameIndex == 0 and view.playing)

    // Told that the next file is on its way, the transport parks on the last picture.
    answer = .Next
    playVideoThrough(view)
    Swag.require(not view.playing and view.frameIndex == view.video.frameCount() - 1)
}

// Played through with the folder mode on, a movie hands over to the next movie of its folder,
// past the notes stored beside it, and the last one hands over to the first. The movie that
// arrives starts playing on its own, which is what makes the folder a playlist.
#test
{
    let folder = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("scope_chain_%", Guid64.random()))
    expect Directory.create(folder)
    defer discard catch Directory.delete(folder, recurse: true)
    discard expect videoPreviewFileAt(Path.combine(folder, "clip1.mp4"))
    discard expect videoPreviewFileAt(Path.combine(folder, "clip2.mp4"))
    expect File.writeAllBytes(Path.combine(folder, "notes.txt"), "a readable line\n")

    var host: Testing.HeadlessHost
    host.setup(960, 680)
    var index  = createViewerPluginRegistry()
    let window = ViewerWindow.create(ref host.surfaceWnd, #move index)
    window.openFile(Path.combine(folder, "clip1.mp4"), remember: false)
    completeViewerWindowClassification(ref host, window)
    window.setPlayMode(.Folder)

    for expected in ["clip2.mp4", "clip1.mp4"]
    {
        let view = assume cast(*Film.Panel, window.instances[window.activeChoiceIndex].view)
        waitForVideoFrame(view)
        Swag.require(window.currentView == view and view.playing)
        Swag.require(view.optionsButton.parent == view.bottomVeil and view.tracksButton.parent == view.bottomVeil)

        // The clip is shorter than the walk through the sheet, so it waits while the reader chooses.
        view.togglePlayback()
        host.activateOptionRowWhenShown(appStrings().ui_PlayMode)
        host.thenActivateOptionRow(appStrings().ui_PlayShuffle)
        host.thenActivateOptionRow(Film.texts().ui_OptionSpeed)
        host.thenActivateOptionRow("2×")
        view.showOptions()
        view.togglePlayback()
        Swag.require(view.playbackRate == 2 and window.playMode == .Shuffle)
        view.setPlaybackRate(1)
        window.setPlayMode(.Folder)

        var page: OptionSheet.Page
        view.describeOptions(ref page)
        Swag.require(page.rows[0].label == appStrings().ui_PlayMode and page.rows[0].value == appStrings().ui_PlayFolder)

        host.fireTimer(window.viewerBarTimer)
        Swag.require(not window.viewerBar.isLocallyVisible())
        playVideoThrough(view)
        Swag.require(not view.playing and Path.fileName(window.pendingFile) == expected)
        completeViewerWindowClassification(ref host, window)
        let next = assume cast(*Film.Panel, window.instances[window.activeChoiceIndex].view)
        waitForVideoFrame(next)
        Swag.require(window.currentView == next and
                     next.playing and
                     Path.fileName(window.currentFile) == expected)
        Swag.require(not window.viewerBar.isLocallyVisible() and window.viewerBarTimer == null)
    }

    window.notePointer({20, 20})
    Swag.require(window.viewerBar.isLocallyVisible())
}

// Pointer playback and automatic file replacement leave transport actions out of keyboard focus.
#[Swag.TestTag("focus.playback")]
#test
{
    let folder = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("scope-focus-%", Guid64.random()))
    expect Directory.create(folder)
    defer discard catch Directory.delete(folder, recurse: true)
    discard expect videoPreviewFileAt(Path.combine(folder, "clip1.mp4"))
    discard expect videoPreviewFileAt(Path.combine(folder, "clip2.mp4"))

    var host: Testing.HeadlessHost
    host.setup(960, 680)
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.openExplorer(folder)
    let explorer = unwrap window.explorer
    explorer.setMode(.Details)
    completeExplorer(ref host, explorer)
    Swag.require(explorer.shown.count == 2 and explorer.entries[explorer.shown[0]].name == "clip1.mp4")

    let cell   = explorer.list.cellTextRect(0, 0)
    var target = explorer.list.listView.localToSurface(cell.center())
    host.surface.surfaceToScreen(ref target)
    host.click(target)
    Swag.require(explorer.list.hasFocus() and not explorer.list.hasVisibleFocus())
    host.doubleClick(target)
    completeViewerWindowClassification(ref host, window)
    let first = assume cast(*Film.Panel, window.instances[window.activeChoiceIndex].view)
    waitForVideoFrame(first)
    Swag.require(window.currentView == first and first.playing)
    Swag.require(window.focusedWindow() == null, Format.toString("focus after opening from Explorer: %", window.focusedWindow()?.id orelse "unnamed"))
    window.setPlayMode(.Folder)

    host.clickWnd(first.playButton)
    Swag.require(not first.playing and not first.playButton.hasVisibleFocus())
    host.clickWnd(first.playButton)
    Swag.require(first.playing and not first.playButton.hasFocus())

    // The picture can hold keyboard focus from a pointer press outside the transport.
    var picture = first.imageView.surfaceRect().center()
    host.surface.surfaceToScreen(ref picture)
    host.sendMouseEvent(first.imageView, .Pressed, picture, .Left, .None)
    host.sendMouseEvent(first.imageView, .Released, picture, .Left, .None)
    Swag.require(first.imageView.hasFocus() and not first.imageView.hasVisibleFocus())
    playVideoThrough(first)
    completeViewerWindowClassification(ref host, window)
    let second = assume cast(*Film.Panel, window.instances[window.activeChoiceIndex].view)
    waitForVideoFrame(second)
    Swag.require(window.currentView == second and
                 second.playing and
                 Path.fileName(window.currentFile) == "clip2.mp4")
    Swag.require(window.focusedWindow() == null, Format.toString("focus after automatic playback advance: %", window.focusedWindow()?.id orelse "unnamed"))

    // Tab can still reach the transport explicitly.
    let order = FocusOrder.around(second.playButton)
    for _ in order.stops.count
    {
        if second.playButton.hasFocus()
        {
            break
        }

        host.keyPress(.Tab)
    }

    Swag.require(second.playButton.hasVisibleFocus())

    // A keyboard choice belonged to the previous transport and does not carry to its replacement.
    playVideoThrough(second)
    completeViewerWindowClassification(ref host, window)
    let wrapped = assume cast(*Film.Panel, window.instances[window.activeChoiceIndex].view)
    waitForVideoFrame(wrapped)
    Swag.require(window.currentView == wrapped and
                 wrapped.playing and
                 Path.fileName(window.currentFile) == "clip1.mp4")
    Swag.require(window.focusedWindow() == null)
}

// Full-screen chrome is presentation-only: resizing and revealing either bar preserves the
// active voice and the transport state.
#test
{
    Swag.require(Sound.acquireEngine(.NoSound))
    defer Sound.releaseEngine()

    var host: Testing.HeadlessHost
    host.setup(960, 680)
    var index  = createViewerPluginRegistry()
    let window = ViewerWindow.create(ref host.surfaceWnd, #move index)
    window.openFile(videoAudioFixturePath(), remember: false)
    completeViewerWindowClassification(ref host, window)
    let view = assume cast(*Film.Panel, window.currentView)
    waitForVideoFrame(view)

    // A click on the bottom timeline keeps the stale picture until the decoder publishes the
    // requested frame, and brings the central wait overlay over it only once the decode has
    // taken long enough to be a wait.
    holdVideoProducer(view)
    view.timeline.setValue(cast(f32, view.frameSeconds(5)))
    Swag.require(view.awaitingFrame and
                 not window.loadingOverlay.isLocallyVisible() and
                 window.loadingWantedSince != 0)
    expireViewerLoadingDelay(window)
    Swag.require(window.loadingOverlay.isLocallyVisible())
    releaseVideoProducer(view)
    waitForVideoFrame(view)
    window.updateLoadingIndicator()
    Swag.require(window.loadingOverlay.isLocallyVisible())
    expireViewerLoadingLinger(window)
    Swag.require(not window.loadingOverlay.isLocallyVisible())

    let voice = unwrap view.voice

    // The global F11 shortcut owns full screen; the film does not assign F to it.
    view.setFocus()
    host.keyPress(.F)
    Swag.require(not window.fullScreen)
    host.keyPress(.F11)
    Swag.require(window.fullScreen)
    window.notePointer({10, 1})
    window.notePointer(Math.Point{10, window.clientRect().height - 1})
    host.keyPress(.Escape)
    Swag.require(not window.fullScreen)

    Swag.require(view.playing and view.voice == voice and voice.isPlaying())
}

// Choosing another viewer for a playing film pauses it, sound included, and coming back finds it
// paused where it was rather than playing on behind the other viewer.
#test
{
    Swag.require(Sound.acquireEngine(.NoSound))
    defer Sound.releaseEngine()

    var host: Testing.HeadlessHost
    host.setup(960, 680)
    var index  = createViewerPluginRegistry()
    let window = ViewerWindow.create(ref host.surfaceWnd, #move index)
    window.openFile(videoAudioFixturePath(), remember: false)
    completeViewerWindowClassification(ref host, window)
    let view = assume cast(*Film.Panel, window.currentView)
    waitForVideoFrame(view)
    Swag.require(view.playing and (unwrap view.voice).isPlaying())

    var binary = Swag.U32.Max
    for choice, choiceIndex in window.choices where window.index.plugins[choice.pluginIndex].key == "binary"
    {
        binary = cast(u32, choiceIndex)
    }

    let film = window.activeChoiceIndex
    Swag.require(binary != Swag.U32.Max and window.activateChoice(binary))
    Swag.require(window.currentView != view and not view.playing)
    Swag.require(view.voice != null and not view.voice.isPlaying())

    // The binary report finishes before the film is chosen again: a viewer still loading is
    // retired rather than kept, and the host waits for that.
    let report = ref window.instances[binary]
    Threading.waitUntil("the binary report to load", func|report, host = ref host|()->bool
    {
        host.fireTimers()
        return not report.isLoading or not report.isLoading()
    })

    Swag.require(window.activateChoice(film) and window.currentView == view)
    Swag.require(not view.playing and not view.voice.isPlaying())
}

// Playback shortcuts belong to the active media viewer, not to whichever toolbar or panel
// happens to own focus. Held-key repeats are consumed without toggling transport again.
#test
{
    Swag.require(Sound.acquireEngine(.NoSound))
    defer Sound.releaseEngine()

    var host: Testing.HeadlessHost
    host.setup(960, 680)
    var index  = createViewerPluginRegistry()
    let window = ViewerWindow.create(ref host.surfaceWnd, #move index)
    window.openFile(videoAudioFixturePath(), remember: false)
    completeViewerWindowClassification(ref host, window)
    let view = assume cast(*Film.Panel, window.currentView)
    Swag.require(not window.loadingOverlay.isLocallyVisible() and window.loadingWantedSince != 0)
    expireViewerLoadingDelay(window)
    Swag.require(window.loadingOverlay.isLocallyVisible())
    waitForVideoFrame(view)
    window.updateLoadingIndicator()
    expireViewerLoadingLinger(window)
    Swag.require(not window.loadingOverlay.isLocallyVisible())

    // Start the shortcut scenario from a deliberate pause; opening itself already started play.
    view.togglePlayback()
    Swag.require(not view.playing and not view.voice!.isPlaying())

    // A control of the window outside the viewer keeps the keyboard while the keys play.
    let outside = Viewer.createActionButton(window, .Options)
    outside.setFocus()
    var press = KeyEvent{kind: .Pressed, key: .Space}
    Swag.require(window.hookOnChildEvent!(outside, ref press))
    Swag.require(view.playing and view.voice!.isPlaying() and outside.hasFocus())
    Swag.require(window.hookOnChildEvent(outside, ref press))
    Swag.require(view.playing and view.voice!.isPlaying())

    var release = KeyEvent{kind: .Released, key: .Space}
    Swag.require(window.hookOnChildEvent(outside, ref release))
    Swag.require(window.hookOnChildEvent(outside, ref press))
    Swag.require(not view.playing and not view.voice!.isPlaying() and outside.hasFocus())
    Swag.require(window.hookOnChildEvent(outside, ref release))

    view.setPlaybackRate(1)
    var faster = KeyEvent{kind: .Pressed, key: .Right, modifiers: .Shift}
    Swag.require(window.hookOnChildEvent(outside, ref faster))
    Swag.require(view.playbackRate == 1.25 and outside.hasFocus())
    Swag.require(Math.isEqualEpsilon(expect view.voice!.frequencyRatio(), 1.25, 0.001))
    let frameBeforeStep = view.frameIndex
    var nextFrame       = KeyEvent{kind: .Pressed, key: .Right, modifiers: .Control}
    Swag.require(window.hookOnChildEvent(outside, ref nextFrame))
    waitForVideoFrame(view)
    Swag.require(view.frameIndex == frameBeforeStep + 1 and not view.playing and outside.hasFocus())
}

// A Matroska file carrying several sound tracks exposes them on a chip. Changing it creates and
// positions the replacement voice before releasing the previous one, so transport, volume, and
// mute state survive the handoff.
#[Swag.TestTag("focus.mkv-track-switch")]
#test
{
    Swag.require(Sound.acquireEngine(.NoSound))
    defer Sound.releaseEngine()

    var host: Testing.HeadlessHost
    host.setup(ViewerWindow.MinWidth, 450)
    defer discard catch host.app.setLanguage(ReferenceLanguage)
    host.theme.setDark()
    host.theme.metrics.surfaceWnd_ShadowSize   = 0
    host.theme.metrics.surfaceWnd_CornerRadius = 0
    host.notify(.ThemeChanged)

    with let commands = Wnd.create!{Wnd}(ref host.root, {0, 0, 0, 52})
    {
        .dockStyle       = .Bottom
        .backgroundStyle = .Window
        .padding         = {16, 8, 16, 8}
    }

    let path   = videoMatroskaFixturePath()
    var result = openTestViewer(Film.viewerPlugin(), ref host.root, path, commandParent: commands)
    Swag.require(result.view != null)
    let view = assume cast(*Film.Panel, result.view)
    view.autoPlayPending = false
    waitForVideoFrame(view)
    Swag.require(view.timeline.isEnabled())
    waitForVideoAudio(view, 2)

    Swag.require(view.video.audioTrackCount() == 2)
    var information = InfoSheet.create(ref host.root)
    view.information.describe(information)
    Swag.require(Utf8.contains(information.text(), "1 Primary\n"))
    Swag.require(Utf8.contains(information.text(), "2 Alternate\n"))
    Swag.require(Utf8.contains(information.text(), "44100 Hz"))
    Swag.require(view.audioTrackIndex == 0)
    Swag.require(Film.audioTrackName(0, unwrap view.video.audioTrack(0)) == "Primary")
    Swag.require(Film.audioTrackName(1, unwrap view.video.audioTrack(1)) == "Alternate")
    Swag.require(Film.audioDetailsText(unwrap view.video.audioTrack(1)) == "AAC-LC · 2 ch · 44.1 kHz")
    Swag.require(Format.toString(Film.texts().ui_AudioTrackLang, "fre") == "(fre)")
    Swag.require(view.volumeControl.muteButton.isEnabled() and
                 view.volumeControl.slider.isEnabled() and
                 view.tracksButton.isEnabled())
    view.setVolume(0.4)
    view.setMuted(true)
    Swag.require(view.muted and view.volumeControl.slider.isEnabled())

    // This fixture lasts only 800 ms. Inspect the popup while paused, then exercise the same
    // handoff while playing at an explicitly held position, independent of menu/render latency.
    view.seekFrame(5)
    waitForVideoFrame(view)
    Swag.require(not view.playing and not view.voice!.isPlaying())

    host.activateOptionRowWhenShown(Film.texts().ui_OptionAudio)
    host.thenActivateOptionRow("Alternate")
    view.showTracks()
    Swag.require(host.autoHandled, host.autoFailure)
    Swag.require(view.audioTrackIndex == 1 and view.audio!.displayName() == "Alternate")
    let pausedVoice = unwrap view.voice
    Swag.require(not view.playing and not pausedVoice.isPlaying())
    Swag.require(view.muted and Math.isEqualEpsilon(expect pausedVoice.volume(), 0, 0.001))
    let switchedSample = pausedVoice.playbackSampleFrame()
    let seekSample     = cast(u64, Math.round(view.video.frameTimestamp(5) * 44_100.0))
    let currentSample  = Film.soundSample(unwrap view.audio, view.currentSeconds())
    let sampleDrift    = switchedSample > currentSample ? switchedSample - currentSample : currentSample - switchedSample
    Swag.require(switchedSample >= seekSample and sampleDrift < 4_410)

    // Another index of the track that plays takes over without another voice.
    var earlier = deref view.audio
    expect pausedVoice.continueWith(ref earlier)
    view.audio = ref earlier
    view.updatePlayback()
    Swag.require(view.voice == pausedVoice and view.audio == view.video.audioTrack(1))
    Swag.require(pausedVoice.playbackSampleFrame() == switchedSample)

    view.setMuted(false)
    Swag.require(view.volumeControl.slider.isEnabled() and Math.isEqualEpsilon(expect view.voice.volume(), 0.4, 0.001))
    view.togglePlayback()
    Swag.require(view.playing and view.voice.isPlaying())
    view.clock.reset()

    // The popup pumps the event loop and a Matroska index update can replace a voice there.
    // Check its identity across the synchronous handoff, before another update can run.
    let playingVoiceAddress = cast(u64, view.voice)
    expect view.selectAudioTrack(0)
    Swag.require(view.voice != null and cast(u64, view.voice) != playingVoiceAddress)
    waitForVideoVoicePlaying(view)
    Swag.require(view.playing and view.audioTrackIndex == 0)
    view.clock.reset()
    expect view.selectAudioTrack(1)
    waitForVideoVoicePlaying(view)
    Swag.require(view.playing and view.audioTrackIndex == 1)
    view.togglePlayback()
    view.seekFrame(5)
    waitForVideoFrame(view)
    Swag.require(Math.isEqualEpsilon(view.timeline.value(), cast(f32, view.frameSeconds(5)), 0.001))

    expect host.app.setLanguage("fr")
    host.notify(.LanguageChanged)
    Swag.require(view.volumeControl.slider.toolTip == "Volume")
    Swag.require(view.tracksButton.toolTip == "Audio et sous-titres")
    Swag.require(view.optionsButton.toolTip == "Options de lecture")
    Swag.require(Film.texts().ui_OptionAudio == "Piste audio")
    Swag.require(Film.audioDetailsText(unwrap view.video.audioTrack(1)).indexOf("can.") != Swag.U64.Max)
}

// A progressive sound prefix must not become the master clock for a seek beyond that prefix.
// It stays paused until a longer index arrives, while the picture timeline remains at the point
// the user requested instead of snapping back to the last indexed sound sample.
#test
{
    Swag.require(Sound.acquireEngine(.NoSound))
    defer Sound.releaseEngine()

    let fileName = expect videoPreviewFile("scope-video-audio-range-", ".mp4", 12)
    defer discard catch File.delete(fileName)
    let soundPath = Gui.Testing.tempFilePath("scope-video-audio-range-", ".pcm")
    defer discard catch File.delete(soundPath)
    var pcm: Array!{u8}
    pcm.resize(200)
    expect File.writeAllBytes(soundPath, pcm.toSlice())
    let packets: [1] SoundPacket = [SoundPacket{0, 200, 100}]
    var sounds:  ArrayPtr!{SoundFile}
    let sound = sounds.allocate()
    deref sound = expect SoundFile.openPcmPacketStream(soundPath, .Pcm16, 100, 1, packets)
    sounds.add(sound)

    var host: Testing.HeadlessHost
    host.setup(640, 360)
    let commands = Wnd.create!{Wnd}(ref host.root, {0, 0, 350, 36})
    var result   = openTestViewer(Film.viewerPlugin(), ref host.root, fileName, commandParent: commands)
    Swag.require(result.view != null)
    let view = assume cast(*Film.Panel, result.view)
    waitForVideoFrame(view)

    let longerPath = Gui.Testing.tempFilePath("scope-video-audio-range-long-", ".pcm")
    defer discard catch File.delete(longerPath)
    pcm.resize(800)
    expect File.writeAllBytes(longerPath, pcm.toSlice())
    const LongerPackets: [1] SoundPacket = [SoundPacket{0, 800, 400}]
    let longerSound = sounds.allocate()
    deref longerSound = expect SoundFile.openPcmPacketStream(longerPath, .Pcm16, 100, 1, LongerPackets)
    sounds.add(longerSound)

    for paused in [false, true]
    {
        view.audio   = sound
        view.voice   = expect Voice.create(sound)
        view.playing = not paused
        view.seekFrame(8)
        waitForVideoFrame(view)
        if paused
        {
            Swag.require(not view.playing)
            view.requestPlaybackToggle()
        }

        Swag.require(view.playing and
                     view.audioRangePending and
                     view.resumeAudioAfterSeek and
                     not view.voice.isPlaying())
        Swag.require(view.currentSeconds() >= 1.9 and view.voice.playbackSampleFrame() == 0)
        view.followAudioClock()
        Swag.require(view.currentSeconds() >= 1.9)

        // The replacement voice must start at the requested time in both cases.
        view.voice.destroy()
        view.audio = longerSound
        view.voice = expect Voice.create(longerSound)
        view.resumeAudio()
        Swag.require(not view.audioRangePending and not view.resumeAudioAfterSeek and view.voice.isPlaying())
        Swag.require(view.voice.playbackSampleFrame() >= 200)
        view.voice.destroy()
        view.voice = null
        view.audio = null
    }
}

// A Matroska seek window carries a media-timeline origin. The viewer maps that absolute movie
// position to the window's local sample frames instead of treating the window as time zero.
#test
{
    let soundPath = Gui.Testing.tempFilePath("scope-video-audio-window-", ".ac3")
    defer discard catch File.delete(soundPath)
    expect File.writeAllBytes(soundPath, [0x0B_u8, 0x77, 0, 0, 0, 0, 0])
    const Packets: [1] SoundPacket = [SoundPacket{0, 7, 1536}]
    var config: Array!{u8}
    var sound = expect SoundFile.openPacketStream(soundPath, .Ac3, 48_000, 2, 1536, Packets, config.toSlice(), {timelineStartSeconds: 100})

    Swag.require(not Film.soundCovers(ref sound, 99.99))
    Swag.require(Film.soundCovers(ref sound, 100.01))
    Swag.require(Film.soundSample(ref sound, 100.01) == 480)
    Swag.require(not Film.soundCovers(ref sound, 101))
}

// An output device that never consumes what it was given reports the same position for ever.
// Presentation follows the sound, but it may not stop when the sound does: the no-sound backend
// consumes nothing here, and the picture still has to advance.
#test
{
    Swag.require(Sound.acquireEngine(.NoSound))
    defer Sound.releaseEngine()

    var host: Testing.HeadlessHost
    host.setup(640, 360)

    let commands = Wnd.create!{Wnd}(ref host.root, {0, 0, 350, 36})
    let fileName = videoAudioFixturePath()
    var result   = openTestViewer(Film.viewerPlugin(), ref host.root, fileName, commandParent: commands)
    Swag.require(result.view != null)
    let view = assume cast(*Film.Panel, result.view)
    waitForVideoFrame(view)
    Swag.require(view.voice != null)

    let stalled = view.voice.playbackSampleFrame()
    Swag.require(view.playing)

    Threading.waitUntil("the picture to advance past the first one", func|view|()->bool
    {
        view.updatePlayback()
        return view.frameIndex != 0
    })

    Swag.require(view.voice.playbackSampleFrame() == stalled)
    Swag.require(view.frameIndex != 0)
}

// An H.264 stream is played from the planes its decoder reconstructed, without ever being
// converted to packed pixels.
//
// This is the path that matters for a real recording: converting a picture to RGB costs more
// processor time at high resolutions than decoding it did, and the renderer can sample the planes
// where it draws. Seeking must keep using it, since a seek rebuilds the queue.
#test
{
    var host: Testing.HeadlessHost
    host.setup(640, 360)

    let commands = Wnd.create!{Wnd}(ref host.root, {0, 0, 350, 36})
    let fileName = videoAvcFixturePath()
    var result   = openTestViewer(Film.viewerPlugin(), ref host.root, fileName, commandParent: commands, services: {reportLoadingChanged: ref countVideoLoadingChange})
    Swag.require(result.view != null)
    let view = assume cast(*Film.Panel, result.view)
    var counters: ArrayPtr!{u32}
    let loadingChanges = counters.allocate()
    counters.add(loadingChanges)
    view.userData = loadingChanges
    waitForVideoFrame(view)
    deref loadingChanges = 0

    Swag.require(view.planar)
    Swag.require(view.video.width() == 64 and view.video.height() == 48)
    Swag.require(view.frameIndex == 0 and not view.hasFailure)
    Swag.require(result.isLoading != null and not result.isLoading())

    // A viewer reports every outstanding visible picture, not only its first one. The application
    // can therefore cover a stale frame while this exact seek reconstructs its target.
    view.repositionTo(12)
    Swag.require(result.isLoading())
    Swag.require(deref loadingChanges == 1)
    view.decodeWake.signal()
    waitForVideoFrame(view)
    Swag.require(view.frameIndex == 12 and not view.hasFailure)
    Swag.require(not result.isLoading())
    Swag.require(deref loadingChanges == 2)
    Swag.require(view.planar)
    view.userData = null
}

// The run-ahead queue stays a FIFO as pictures are taken from it.
//
// Taking the front with an unstable removal would put the newest picture there instead, and the
// ones it steps over would never be taken at all: the queue would report itself full while the
// run-ahead it exists for shrinks to two pictures, so any decode longer than one frame period
// reaches the screen as a stall. Playback would still look sequential, which is why this asserts
// the order rather than what is shown.
#test
{
    // Queue fill depends on native decoder scheduling and is not stable during JIT execution.
    if Swag.jit()
    {
        return
    }

    let fileName = expect videoPreviewFile("scope-video-queue-", ".mp4", 40)
    defer discard catch File.delete(fileName)

    var host: Testing.HeadlessHost
    host.setup(640, 360)

    let commands = Wnd.create!{Wnd}(ref host.root, {0, 0, 350, 36})
    var result   = openTestViewer(Film.viewerPlugin(), ref host.root, fileName, commandParent: commands)
    Swag.require(result.view != null)
    let view = assume cast(*Film.Panel, result.view)
    waitForVideoFrame(view)
    Swag.require(view.frameIndex == 0)

    view.togglePlayback()
    Swag.require(not view.playing)

    // A paused viewer decodes only the picture it is parked on, so let the producer run and wait
    // until it has filled every slot, which is also when it stops touching the queue.
    view.playing = true
    view.clock.reset()
    view.decodeWake.signal()
    Threading.waitUntil("the producer to fill every slot", func|view|()->bool
    {
        Sync.scopedLock(ref view.queueLock)
        return view.ready.count == cast(u64, view.slotCount)
    })

    Swag.require(view.ready.count == cast(u64, view.slotCount))

    for step in 1_u64 to 5
    {
        view.elapsed = view.frameSeconds(step)
        view.clock.reset()
        Swag.require(view.publishHead(step, true))
        Swag.require(view.frameIndex == step)

        // Everything still queued follows what is on screen, in order and without a hole.
        Sync.scopedLock(ref view.queueLock)
        var expected = view.frameIndex
        for slot in view.ready
        {
            expected += 1
            Swag.require(view.slots[cast(u64, slot)].index == expected)
        }
    }
}

// A high dynamic range film leaves its colors to the renderer, whole or reduced to a small viewport, and
// shows those that the reader would give.
#test
{
    let fileName = scopeTestFixturePath("mp4/hevc-pq.mp4")
    var reader   = expect Reader.open(fileName)
    var planes: PlanarFrame
    expect reader.decodeFramePlanesInto(ref planes, 0)
    Swag.require(planes.color.isHighDynamicRange())
    var expected: Image
    planes.view().convertToRgb(ref expected)
    for isWhole in [true, false]
    {
        var host: Testing.HeadlessHost
        host.setup(640, 360)
        var result = openTestViewer(Film.viewerPlugin(), ref host.root, fileName)
        let view   = assume cast(*Film.Panel, result.view)
        view.autoPlayPending = false
        view.sceneViewport   = isWhole ? {0, 0} : {40, 40}
        waitForVideoFrame(view)
        Swag.require(view.isDeep)
        let texture = view.imageView.presentationTexture()
        Swag.require(texture.isValid() and texture.pixelFormat == .RGB8)
        Swag.require(isWhole ? texture.width == planes.width and texture.height == planes.height : texture.width == 40)
        if isWhole
        {
            Swag.require(host.app.renderer.readTexturePixels(texture, .RGB8) == expected.pixels)
        }
    }
}

// Decoded run-ahead follows its byte budget, and seeking never waits for more slots than exist.
#test
{
    const ByteBudget = 64 * 1024 * 1024_u64
    Swag.require(Film.prefetchSlotCount(ByteBudget / Film.videoPictureBytes(1920, 1080, true), 12) == 12)
    Swag.require(Film.prefetchSlotCount(ByteBudget / Film.videoPictureBytes(3840, 2160, true), 12) == 5)
    Swag.require(Film.prefetchSlotCount(ByteBudget / Film.videoPictureBytes(3840, 2160, false), 12) == 2)
    Swag.require(Film.rebufferPictureCount(2, 4) == 2)
    Swag.require(Film.rebufferPictureCount(8, 4) == 4)
}

// A delayed presentation interrupts preroll. The audio may start once the surface has had
// a continuous stretch of steady turns, with a deadline for a host below the source cadence.
#test
{
    var view: Film.Panel
    Swag.require(not view.startupPaintReady(10_000))
    Swag.require(not view.startupPaintReady(20_000))
    Swag.require(not view.startupPaintReady(100_000))
    for step in 6_u64
    {
        Swag.require(not view.startupPaintReady(140_000 + 40_000 * step))
    }

    Swag.require(view.startupPaintReady(360_000))
    Swag.require(view.startupPaintReady(1_500_000))
}

// A silent film holds the next frame time while the decoder is late and then shows that frame.
#test
{
    let fileName = expect videoPreviewFile("scope-video-buffer-", ".mp4", 40)
    defer discard catch File.delete(fileName)

    var host: Testing.HeadlessHost
    host.setup(640, 360)

    let commands = Wnd.create!{Wnd}(ref host.root, {0, 0, 350, 36})
    var result   = openTestViewer(Film.viewerPlugin(), ref host.root, fileName, commandParent: commands)
    Swag.require(result.view != null and result.isLoading != null and result.needsLoadingOverlay != null)
    let view = assume cast(*Film.Panel, result.view)
    waitForVideoFrame(view)
    Swag.require(view.frameIndex == 0)

    holdVideoProducer(view)
    view.playing = true
    view.elapsed = view.frameSeconds(12)
    view.clock.reset()
    view.updatePlayback()

    Swag.require(view.frameIndex == 0 and not view.clock.isRunning())
    Swag.require(view.currentSeconds() == view.frameSeconds(1))
    Swag.require(not result.isLoading() and not result.needsLoadingOverlay())

    // The test discarded any picture the worker had already reserved.
    scope
    {
        Sync.scopedLock(ref view.queueLock)
        view.nextDecode = 1
    }

    releaseVideoProducer(view)
    Threading.waitUntil("the released producer to give the next picture", func|view|()->bool
    {
        view.updatePlayback()
        return view.frameIndex != 0
    })

    Swag.require(view.frameIndex == 1 and view.clock.isRunning())
}

// A colon and an instant in the lens move a film there, as Go to Time does, remembering the jump.
#test
{
    Swag.require(Sound.acquireEngine(.NoSound))
    defer Sound.releaseEngine()
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, videoMatroskaFixturePath(), false)
    let view   = assume cast(*Film.Panel, window.instances[window.activeChoiceIndex].view)
    waitForVideoFrame(view)
    Swag.require(view.playButton.isEnabled())

    window.lens.open(":0:00")
    host.finishAnimations()
    let section = unwrap window.lens.results.sections[0]
    Swag.require(section.entries[0].title == Format.toString(appStrings().lens_GoToTime, "0:00"))
    let arguments = CommandLine.argumentViews(section.entries[0].arguments.toSlice())
    window.sendCommandEvent(section.entries[0].commandId(), arguments.toSlice())
    window.lens.close()
    host.finishAnimations()
    waitForVideoFrame(view)
    Swag.require(view.seekHistory.canGoBack() and view.currentSeconds() < 0.5)
}

// The lens and the paused film's context menu export the displayed picture at its display size.
#test
{
    if not Clipboard.isFake()
    {
        return
    }

    let path = Testing.tempFilePath("scope-frame-", ".y4m")
    defer catch File.delete(path)
    var clip = expect Clip.create(64, 48, expect FrameRate.create(2, 1))
    for index in 6
    {
        var image = Image.create(64, 48, .RGB8)
        image.fill(Color.fromRgb(cast(u8, index * 40), 96, cast(u8, 250 - index * 40)))
        expect clip.addFrame(image)
    }

    expect clip.save(path)
    Swag.require(Sound.acquireEngine(.NoSound))
    defer Sound.releaseEngine()
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, path, false)
    let view   = assume cast(*Film.Panel, window.instances[window.activeChoiceIndex].view)
    pinVideoFrame(view, 3)

    var results = Testing.lensResults("copy")
    var entries = Viewer.LensEntries.create(ref results, "Film", host.theme)
    view.describeLens(ref entries)
    var found = false
    for ref entry in results.sections[0]!.entries where entry.title == Film.texts().cmd_CopyFrame
    {
        Swag.require(not entry.disabled)
        entry.run!()
        found = true
    }

    Swag.require(found and view.frameExporting)
    view.frameExport.wait()
    view.finishFrameExport()
    Swag.require(not view.frameExporting and Clipboard.hasImage())
    let copied = Clipboard.getImage()
    Swag.require(copied.width == 64 and copied.height == 48)
    let color = copied.pixelColor(32, 24)
    Swag.require(Math.abs(cast(s32, color.r) - 120) < 12 and Math.abs(cast(s32, color.b) - 130) < 12, Format.toString("% % %", color.r, color.g, color.b))

    var point = view.imageView.surfaceRect().center()
    host.surface.surfaceToScreen(ref point)
    host.clickPopupMenuItemWhenShown(Film.FrameAction.Time)
    host.click(point, .Right)
    Swag.require(host.autoHandled, host.autoFailure)
    Swag.require(Clipboard.getString() == "0:01", Clipboard.getString())

    host.clickPopupMenuItemWhenShown(Film.FrameAction.Copy)
    host.click(point, .Right)
    Swag.require(host.autoHandled, host.autoFailure)
    view.frameExport.wait()
    view.finishFrameExport()
    Swag.require(Clipboard.getImage().pixelColor(32, 24) == color)

    let stem  = unwrap Path.fileNameWithoutExtension(path)
    let saved = Path.combine(unwrap Path.directoryName(path), Format.toString("%-frame-4.png", stem))
    defer discard catch File.delete(saved)
    host.clickPopupMenuItemWhenShown(Film.FrameAction.Save)
    host.thenClickModalButton(Dialog.BtnCancel)
    host.click(point, .Right)
    Swag.require(host.autoHandled and not view.frameExporting and not File.exists(saved))

    host.clickPopupMenuItemWhenShown(Film.FrameAction.Save)
    host.thenClickModalButton(Dialog.BtnOk)
    host.click(point, .Right)
    Swag.require(host.autoHandled)
    view.frameExport.wait()
    view.finishFrameExport()
    let exported = expect Image.load(saved)
    Swag.require(exported.width == copied.width and exported.height == copied.height)
    Swag.require(exported.pixelColor(32, 24) == color)

    view.togglePlayback()
    Swag.require(view.playing)
    host.click(point, .Right)
    Swag.require(host.capturedPopupMenu() == null)
}

// Two points marked on a film loop the passage between them: past its end, playback goes back to
// its start without a jump to undo, and the timeline and the footer show it.
#test
{
    let path = Testing.tempFilePath("scope-loop-passage-", ".y4m")
    defer catch File.delete(path)
    var clip = expect Clip.create(32, 24, expect FrameRate.create(24, 1))
    for index in 48
    {
        var image = Image.create(32, 24, .RGB8)
        image.fill(Color.fromRgb(cast(u8, index * 5), 80, 160))
        expect clip.addFrame(image)
    }

    expect clip.save(path)
    Swag.require(Sound.acquireEngine(.NoSound))
    defer Sound.releaseEngine()
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, path, false)
    let view   = assume cast(*Film.Panel, window.instances[window.activeChoiceIndex].view)
    waitForVideoFrame(view)

    // Paused, so that only the call below follows the loop; playing, the timer does it.
    if view.playing
    {
        view.togglePlayback()
    }

    view.seekFrame(12)
    waitForVideoFrame(view)
    view.setLoopStart()
    view.seekFrame(36)
    waitForVideoFrame(view)
    view.setLoopEnd()
    Swag.require(Math.abs(view.loopStart - 0.5) < 0.05 and Math.abs(view.loopEnd - 1.5) < 0.05, Format.toString("% %", view.loopStart, view.loopEnd))
    Swag.require(view.timeline.loopEnd > view.timeline.loopStart and view.timeline.loopStart > 0)
    Swag.require(Utf8.contains(window.instances[window.activeChoiceIndex].details.toString(), Format.toString(Film.texts().ui_Loop, view.loopStart, view.loopEnd).toString()), window.instances[window.activeChoiceIndex].details)

    view.seekFrame(40)
    waitForVideoFrame(view)
    view.seekHistory.clear()
    Swag.require(view.followLoop(), Format.toString("at % frame %", view.currentSeconds(), view.frameIndex))
    waitForVideoFrame(view)
    Swag.require(view.frameIndex == 12 and not view.seekHistory.canGoBack(), Format.toString("frame %", view.frameIndex))

    window.lens.open(">Edit Loop Range")
    host.finishAnimations()
    let command = unwrap window.lens.chosenEntry()
    Swag.require(command.bindId == "scope.video.editLoopRange" and not command.disabled)
    window.lens.close()
    host.finishAnimations()

    let form   = view.createLoopRangeDialog()
    let submit = unwrap form.dialog.validateResult
    Swag.require(form.start.text() == "0.5" and form.end.text() == "1.5")
    Swag.require(form.span.text() == "1.000000 s")
    form.start.setText("-1")
    Swag.require(form.span.text() == "—" and not submit(form.dialog, Dialog.BtnOk))
    form.start.setText("0:00.625")
    for end in ["0.625", "0.500", "2.001"]
    {
        form.end.setText(end)
        Swag.require(form.span.text() == "—" and not submit(form.dialog, Dialog.BtnOk))
    }

    form.end.setText("+0.875")
    Swag.require(form.span.text() == "0.750000 s")
    Swag.require(submit(form.dialog, Dialog.BtnCancel))
    Swag.require(view.loopStart == 0.5 and view.loopEnd == 1.5)
    Swag.require(submit(form.dialog, Dialog.BtnOk))
    form.dialog.surface!.destroy()
    Swag.require(view.loopStart == 0.625 and view.loopEnd == 1.375)
    Swag.require(view.frameIndex == 12 and
                 view.elapsed == 0.5 and
                 not view.seekHistory.canGoBack() and
                 not view.playing)
    Swag.require(Utf8.contains(window.instances[window.activeChoiceIndex].details.toString(), "0.625–1.375 s"))

    view.seekFrame(34)
    waitForVideoFrame(view)
    Swag.require(view.followLoop())
    waitForVideoFrame(view)
    Swag.require(view.frameIndex == 15 and not view.seekHistory.canGoBack())

    view.clearLoop()
    Swag.require(view.timeline.loopStart < 0 and not view.followLoop())
}

// Playback goes on after damaged pictures, and so does each way of moving through the film.
#test
{
    Swag.require(Sound.acquireEngine(.NoSound))
    defer Sound.releaseEngine()

    // The slice of the fourth picture is damaged, and the next key picture is the thirteenth.
    var bytes = expect File.readAllBytes(videoMatroskaFixturePath())
    Swag.require(bytes[6046] == 0x41)
    bytes[6046] |= 0x80
    let fileName = Gui.Testing.tempFilePath("scope-damaged-", ".mkv")
    defer discard catch File.delete(fileName)
    expect File.writeAllBytes(fileName, bytes.toSlice())

    var host: Testing.HeadlessHost
    host.setup(640, 360)
    var result = openTestViewer(Film.viewerPlugin(), ref host.root, fileName)
    let view   = assume cast(*Film.Panel, result.view)
    view.autoPlayPending = false
    waitForVideoFrame(view)
    Swag.require(view.frameIndex == 0 and not view.hasFailure)

    view.seekFrame(5)
    waitForVideoFrame(view)
    Swag.require(view.frameIndex == 12 and not view.hasFailure)

    view.seekFrame(2)
    waitForVideoFrame(view)
    Swag.require(view.frameIndex == 2 and not view.hasFailure)

    discard view.stepFrame(true)
    waitForVideoFrame(view)
    Swag.require(view.frameIndex == 12 and not view.hasFailure)

    discard view.stepFrame(false)
    waitForVideoFrame(view)
    Swag.require(view.frameIndex == 2 and not view.hasFailure)

    view.togglePlayback()
    Threading.waitUntil("playback to reach frame 15", func|view|()->bool
    {
        view.updatePlayback()
        return view.frameIndex >= 15
    })

    Swag.require(view.frameIndex >= 15 and not view.hasFailure)
}

// Shows the subtitle picture of the current position, which a worker reads from the film.
func refreshPictureSubtitle(view: *Film.Panel)
{
    view.refreshSubtitle()
    if view.pictureLoad.started
    {
        view.pictureLoad.task.wait()
        view.refreshSubtitle()
    }
}

// Subtitles stored as pictures follow a seek, and are painted where the film puts them.
#test
{
    var host: Testing.HeadlessHost
    host.setup(640, 400)
    var result = openTestViewer(Film.viewerPlugin(), ref host.root, scopeTestFixturePath("mkv/pgs/generated-pgs.mkv"))
    let view   = assume cast(*Film.Panel, result.view)
    waitForVideoFrame(view)
    view.playing = false
    view.elapsed = 0
    Threading.waitUntil("the subtitle tracks of the film", func|view|()->bool
    {
        return view.embeddedSubtitleCount() != 0
    })

    // The index publishes the cues of a window around a position before those of the whole film, and a track is
    // only valid until the player releases the ones it replaced. Wait for the whole index before keeping one.
    settleVideo(view)
    view.video.waitForIndex()
    Swag.require(view.video.subtitleTrackCount() == 0 and view.embeddedSubtitleCount() == 1)
    view.finishSubtitles()
    Swag.require(view.subtitleSource == .Embedded and view.subtitleTrackIndex == 0)
    let information = videoInformationText(view, ref host.root)
    Swag.require(Utf8.contains(information, "PGS"), information)

    let track   = unwrap view.video.pictureSubtitleTrack(0)
    let overlay = view.subtitleOverlay
    for entry in [{seconds: 1.3, cue: 3_u64}, {seconds: 0.5, cue: 1}, {seconds: 0.1, cue: 0}]
    {
        view.seekSeconds(entry.seconds)
        waitForVideoFrame(view)
        refreshPictureSubtitle(view)
        let expected = expect track.decode(entry.cue)
        Swag.require(overlay.picture.canvasWidth == 320 and overlay.picture.canvasHeight == 200)
        Swag.require(overlay.picture.parts.count == expected.parts.count)
        for ref part, index in expected.parts
        {
            let shown = ref overlay.picture.parts[index]
            Swag.require(shown.x == part.x and shown.y == part.y)
            Swag.require(shown.image.pixels.toSlice() == part.image.pixels.toSlice())
        }
    }

    // The selected track keeps its place among the pictures when the number of text tracks before it changes.
    view.subtitleTrackIndex = 3
    view.subtitleTextCount  = 3
    refreshPictureSubtitle(view)
    Swag.require(view.subtitleTrackIndex == 0 and view.pictureSubtitleTrack() == track)

    // What the subtitle changes on screen lies in its place on the film.
    view.dockStyle = .Center
    host.root.applyLayout()
    let film          = view.imageView.contentRect()
    let origin        = view.imageView.surfaceRect()
    let scaleX        = film.width / 320
    let scaleY        = film.height / 200
    var left, top     = Swag.F32.Max
    var right, bottom = 0_f32
    for ref part in overlay.picture.parts
    {
        left   = Math.min(left, origin.x + film.x + part.x * scaleX)
        top    = Math.min(top, origin.y + film.y + part.y * scaleY)
        right  = Math.max(right, origin.x + film.x + (part.x + part.image.width) * scaleX)
        bottom = Math.max(bottom, origin.y + film.y + (part.y + part.image.height) * scaleY)
    }

    let shown = host.render(ref host.root)
    view.selectSubtitle(.Off)
    Swag.require(overlay.picture.parts.isEmpty())
    let bare    = host.render(ref host.root)
    var changed = 0_u32
    for y in shown.height
    {
        for x in shown.width where shown.pixelColor(x, y) != bare.pixelColor(x, y)
        {
            changed += 1
            Swag.require(x >= left - 2 and
                         x <= right + 2 and
                         y >= top - overlay.bottomObstruction - 2 and
                         y <= bottom + 2)
        }
    }

    Swag.require(changed > 100)

    // A film cut from a larger canvas keeps the size of its subtitles.
    let cropped = Film.subtitleCanvasPlace({0, 100, 960, 400}, 1920, 1080)
    Swag.require(cropped.x == 0 and cropped.y == 30 and cropped.width == 960 and cropped.height == 540)
    let narrow = Film.subtitleCanvasPlace({0, 0, 1024, 576}, 720, 576)
    Swag.require(narrow.width == 1024 and narrow.height == 576)

    // Nothing is shown between two cues.
    view.selectSubtitle(.Embedded, 0)
    view.seekSeconds(1)
    waitForVideoFrame(view)
    refreshPictureSubtitle(view)
    Swag.require(overlay.picture.parts.isEmpty())
}

// Pictures that change shape along the film keep their own, inside the frame of the first ones.
#test
{
    let path = scopeTestFixturePath("h264/ffmpeg-h264-annexb-resized.h264")
    var host: Testing.HeadlessHost
    host.setup(640, 360)
    var result = openTestViewer(Film.viewerPlugin(), ref host.root, path)
    let view   = assume cast(*Film.Panel, result.view)
    view.autoPlayPending = false
    waitForVideoFrame(view)
    view.dockStyle = .Center
    host.root.applyLayout()
    Swag.require(view.video.width() == 96 and view.video.height() == 64)

    // The stream stores pictures of 96x64, 64x80, 66x50, and 96x64 again.
    for entry in [{index: 0_u64, width: 96_s32, height: 64_s32},
                  {index: 9, width: 51, height: 64},
                  {index: 17, width: 84, height: 64},
                  {index: 21, width: 96, height: 64}]
    {
        let index = cast(u64, entry.index)
        view.seekFrame(index)
        waitForVideoFrame(view)
        Swag.require(view.frameIndex == index)
        let shape = view.imageView.contentRect()
        Swag.require(Math.isEqualEpsilon(shape.width / shape.height, cast(f32, entry.width) / cast(f32, entry.height), 0.001))

        let exported = expect Film.decodeShownFrame(path, index)
        Swag.require(exported.width == entry.width and exported.height == entry.height)
    }

    // A codec that scales its pictures rounds their sides, and they still fill the frame.
    let scaled = Film.shownPictureSize(ref view.video, 58, 38)
    Swag.require(scaled.width == 96 and scaled.height == 64)
}

// The technical sheet lists the sound that no decoder reads, with the reason.
#test
{
    var bytes = expect File.readAllBytes(scopeTestFixturePath("mp4/glint-aac-mjpeg.mp4"))
    let entry = Slice.findSubslice(bytes.toSlice(), "mp4a")
    Swag.require(entry != Swag.U64.Max)
    bytes[entry + 3] = 'x'
    let path = Testing.tempFilePath("scope-unheard-", ".mp4")
    expect File.writeAllBytes(path, bytes.toSlice())
    defer discard catch File.delete(path)

    var host: Testing.HeadlessHost
    host.setup(320, 240)
    let result = openTestViewer(Film.viewerPlugin(), ref host.root, path)
    let view   = assume cast(*Film.Panel, result.view)
    waitForVideoFrame(view)
    var found = 0_u32
    for ref row in view.information.rows where row.field == .Track and Utf8.contains(row.value.toString(), "mp4x")
    {
        Swag.require(Utf8.contains(row.value.toString(), Film.texts().ui_ObstacleCodec))
        found += 1
    }

    Swag.require(found == 1 and view.video.audioTrackCount() == 0)
}

// A transport stream of several programs opens on its default one and reopens on the chosen one.
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("ts/two-programs.ts"), false)
    var view   = assume cast(*Film.Panel, window.instances[window.activeChoiceIndex].view)
    waitForVideoFrame(view)
    Swag.require(view.video.programNumber() == 10 and view.video.width() == 96 and view.video.audioTrackCount() == 1)
    Swag.require(Utf8.contains(view.details, "Program 10"), view.details)

    let strings = Film.texts()
    host.activateOptionRowWhenShown(strings.ui_OptionProgram)
    host.thenActivateOptionRow("Program 20")
    view.showTracks()
    Swag.require(host.autoHandled)
    completeQueuedViewerFile(ref host, window)

    view = assume cast(*Film.Panel, window.instances[window.activeChoiceIndex].view)
    waitForVideoFrame(view)
    Swag.require(view.video.programNumber() == 20 and view.video.width() == 64 and view.video.audioTrackCount() == 0)

    // The command goes back, and the choices of the first program come back with it.
    view.sendCommand!{Film.ProgramOptions}(Film.FilmCommands.Program, {program: 10})
    completeQueuedViewerFile(ref host, window)
    view = assume cast(*Film.Panel, window.instances[window.activeChoiceIndex].view)
    waitForVideoFrame(view)
    Swag.require(view.video.programNumber() == 10 and view.video.audioTrackCount() == 1)
}

// The sheet gives each declared track its native identity and flags, the picture included.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 240)
    let result = openTestViewer(Film.viewerPlugin(), ref host.root, videoMatroskaFixturePath())
    let view   = assume cast(*Film.Panel, result.view)
    waitForVideoFrame(view)

    var expected: Array!{String}
    for index in view.video.trackCount()
    {
        let track = unwrap view.video.track(index)
        if track.kind == .Picture or track.kind == .Sound
        {
            Swag.require(track.id != 0)
            expected.add(Format.toString("ID %", track.id))
        }
    }

    Swag.require(expected.count == 3)
    var rows: String
    for ref row in view.information.rows where row.field == .Track
    {
        rows += row.value.toString()
        rows += "\n"
    }

    for id in expected
    {
        Swag.require(Utf8.contains(rows, id.toString()), rows)
    }

    Swag.require(Utf8.contains(rows, Film.texts().ui_TrackDefault), rows)
    Swag.require(Utf8.contains(rows, "V_MPEG4/ISO/AVC"), rows)
}
