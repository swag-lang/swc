#global internal

using Core, Gui, Pixel, Video, Viewers

func videoPreviewFile(prefix, suffix: string, frameCount = 4_u32)->String fail
{
    return try videoPreviewFileAt(Gui.Testing.tempFilePath(prefix, suffix), frameCount)
}

// Writes a short silent movie of `frameCount` solid pictures at `fileName`.
func videoPreviewFileAt(fileName: string, frameCount = 4_u32, framesPerSecond = 4_u32)->String fail
{
    let rate    = try FrameRate.create(framesPerSecond, 1)
    var clip    = try Clip.create(160, 90, rate)
    let palette = [Color.fromRgb(18, 24, 32), Color.fromRgb(56, 189, 248), Color.fromRgb(247, 249, 0), Color.fromRgb(130, 70, 180)]

    for index in frameCount
    {
        var frame = Image.create(160, 90, .RGB8)
        frame.fill(palette[index % palette.count])
        try clip.addFrame(frame)
    }

    try clip.save(fileName)
    return fileName
}

// Reports whether nothing the film shows can change by itself any more: its index and its sound tracks have arrived,
// its subtitles are attached, and its decode thread has nothing left to do before it is asked again.
func isVideoSettled(view: *Film.Panel)->bool
{
    if view.video.isIndexing() or (view.video.frameCount() and not view.metadataReady)
    {
        return false
    }

    if view.video.audioTrackCount() and not view.thumbnail
    {
        if not view.audioReady or view.audio != view.video.audioTrack(view.audioTrackIndex)
        {
            return false
        }
    }

    if view.subtitleLoad.started or view.pictureLoad.started or not view.pendingSubtitle.isEmpty()
    {
        return false
    }

    if not view.subtitleReady and (view.embeddedSubtitleCount() or not view.subtitleOverlay.sidecars.isEmpty())
    {
        return false
    }

    let count = view.video.frameCount()
    Sync.scopedLock(ref view.queueLock)
    if view.inFlight
    {
        return false
    }

    // A paused film decodes the picture it is parked on and nothing more.
    let producing = not view.hasFailure and
                    not view.awaitsIndex and
                    not view.freeSlots.isEmpty() and
                    (not count or view.nextDecode < count) and
                    (view.playing or (view.ready.isEmpty() and view.nextDecode == view.produceFrom))
    return not producing
}

// Pauses a film once its first picture is on screen, then pumps it until [[isVideoSettled]] holds. Every capture of
// a film goes through this: a control that follows the sound or the index is otherwise drawn as load has left it.
func settleVideo(view: *Film.Panel)
{
    Threading.waitUntil("the film to settle", func|view|()->bool
    {
        view.updatePlayback()
        Swag.require(view.openFailure.kind == .None and not view.hasFailure)
        if not view.openFinished or not view.hasFrame or view.awaitingFrame
        {
            return false
        }

        if view.playing
        {
            view.togglePlayback()
        }

        // What the timer of the view does beside playback.
        view.finishSubtitleLoad()
        view.finishSubtitles()
        view.refreshSubtitle()
        view.decodeWake.signal()
        return isVideoSettled(view)
    })
}

// Decodes the last picture of a film that does not know its picture count yet. A Matroska file publishes the count,
// and with it the frame commands and the read level of the timeline, once decoding has walked its whole index: how
// far that has gone otherwise depends on the load of the machine.
func completeVideoIndex(view: *Film.Panel)
{
    if view.video.frameCount()
    {
        return
    }

    let pictures = Math.round(view.video.durationInSeconds() * view.video.frameRate().framesPerSecond())
    Swag.require(pictures >= 1 and view.showFrame(cast(u64, pictures) - 1))
    settleVideo(view)
    Swag.require(view.video.frameCount() != 0, "the last picture of the film did not complete its index")
}

// Pauses a settled film on one decoded picture, so load speed cannot choose what is photographed, and stops the
// timer of the view: nothing then moves with the time a test takes, the veils included.
func pinVideoFrame(view: *Film.Panel, index: u64)
{
    settleVideo(view)
    completeVideoIndex(view)
    Swag.require(view.showFrame(index))
    settleVideo(view)
    Swag.require(view.frameIndex == index)
    view.stopTimer(ref view.timer)
    holdVideoClock(view)
    view.refreshSubtitle()
    settleVideo(view)
    Swag.require(not view.playing and view.frameIndex == index)
}

// Pumps the timeline preview until the picture of the hovered place is in the tip.
func waitForPreview(view: *Film.Panel)
{
    Threading.waitUntil("the timeline preview of the hovered place", func|view|()->bool
    {
        view.updatePreview()
        return not view.previewDecoding and view.previewTiles.find(view.previewWanted.load()) != null
    })

    view.showPreview()
}

// Stops the clock of a film on its current picture and draws that time, whether it plays or not. A film that
// plays otherwise moves its time cursor by however long the test takes to paint.
func holdVideoClock(view: *Film.Panel)
{
    view.clock.reset()
    view.elapsed = view.frameIndex == 0 ? 0 : view.frameSeconds(view.frameIndex)
    view.refreshTime()
    view.timeline.setValueWithoutGesture(cast(f32, view.elapsed))
}

// Opens a track choice through the command a reader can use from the lens.
func openVideoLensChoice(host: *Testing.HeadlessHost, view: *Film.Panel, title: string)
{
    var results: Lens.Results
    var entries = Viewer.LensEntries.create(ref results, "Video", host.theme)
    view.describeLens(ref entries)
    for ref entry in results.sections[0]!.entries where entry.title == title
    {
        entry.run!()
        return
    }

    Swag.require(false, title)
}
