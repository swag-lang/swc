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

// Pauses a film on one decoded picture so load speed cannot choose the photographed frame.
func pinVideoFrame(view: *Film.Panel, index: u64)
{
    var attempts: u32
    while (not view.openFinished or not view.hasFrame or view.awaitingFrame) and attempts < 5_000
    {
        Threading.Thread.sleep(1_ms)
        view.updatePlayback()
        attempts += 1
    }

    Swag.require(view.openFinished and view.hasFrame and not view.awaitingFrame)
    if view.playing
    {
        view.togglePlayback()
    }

    Swag.require(view.showFrame(index))

    attempts = 0
    while view.awaitingFrame and attempts < 5_000
    {
        Threading.Thread.sleep(1_ms)
        view.updatePlayback()
        attempts += 1
    }

    Swag.require(not view.awaitingFrame and view.frameIndex == index)
    holdVideoClock(view)
    Swag.require(not view.playing and view.frameIndex == index)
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
