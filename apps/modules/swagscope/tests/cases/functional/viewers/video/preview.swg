#global private

using Core, Gui, Pixel, Video, Audio, Viewers

// The kept pictures stay under their byte budget, and the one shown least recently leaves first.
#test
{
    var tiles: Film.PreviewTiles
    let image = Image.create(256, 144, .RGB8)
    let fits  = Film.PreviewBytesMax / image.pixels.count
    for place in fits
    {
        tiles.add(Film.PreviewTile{place: place, image: image})
    }

    Swag.require(tiles.tiles.count == fits and tiles.find(0) != null)
    tiles.add(Film.PreviewTile{place: fits, image: image})
    Swag.require(tiles.bytes <= Film.PreviewBytesMax and tiles.tiles.count == fits)
    Swag.require(tiles.find(0) != null and tiles.find(1) == null and tiles.find(fits) != null)
}

// A preview names its frame only where the film decodes on its own; elsewhere it is a neighbour.
#test
{
    var reader = expect Reader.open(scopeTestFixturePath("chapters/chapter-editions.mkv"), pictureOnly: true)
    discard expect reader.decodeFrame(119)
    let key = expect Film.decodePreview(ref reader, 7, 2.05)
    Swag.require(key.place == 7 and key.frame == 20 and key.image.width == 256 and key.image.height == 144)
    let near = expect Film.decodePreview(ref reader, 9, 2.75)
    Swag.require(near.frame == Swag.U64.Max and near.image.isValid())
}

func waitForPreview(view: *Film.Panel)
{
    for 5_000
    {
        view.updatePreview()
        if not view.previewDecoding and view.previewTiles.find(view.previewWanted.load()) != null
        {
            view.showPreview()
            return
        }

        Threading.Thread.sleep(1_ms)
    }

    Swag.require(false, "preview did not arrive")
}

// Hovering shows the picture near the pointer without moving the film, and leaving hides it.
#test
{
    let savedHints = Film.g_PlaybackHintUses
    defer Film.g_PlaybackHintUses = savedHints
    Film.g_PlaybackHintUses = 3
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("chapters/chapter-editions.mkv"), false)
    let view   = assume cast(*Film.Panel, window.currentView)
    pinVideoFrame(view, 0)
    view.stopTimer(ref view.timer)
    let area = view.timeline.surfaceRect()
    host.moveMouse({area.x + area.width * 0.4, area.vertCenter()})
    let tip = unwrap view.preview
    Swag.require(tip.isVisible() and tip.chapter == "La traversée" and not tip.texture.isValid())
    waitForPreview(view)
    Swag.require(tip.texture.isValid() and
                 not tip.label.isEmpty() and
                 view.frameIndex == 0 and
                 not view.awaitingFrame)
    Swag.require(tip.surfaceRect().bottom() <= window.viewerBar.surfaceRect().y)

    // A sweep decodes the place it ends on, not the ones it crossed.
    let kept = view.previewTiles.tiles.count
    for step in 20
    {
        host.moveMouse({area.x + area.width * (0.45 + 0.02 * cast(f32, step)), area.vertCenter()})
    }

    waitForPreview(view)
    Swag.require(view.previewTiles.tiles.count == kept + 1)

    // A playing film that waits for its own picture keeps the processor.
    host.moveMouse({area.x + area.width * 0.1, area.vertCenter()})
    view.playing       = true
    view.awaitingFrame = true
    view.previewCost   = 0
    view.updatePreview()
    Swag.require(not view.previewDecoding)
    view.playing       = false
    view.awaitingFrame = false
    view.updatePreview()
    Swag.require(view.previewDecoding)

    // The request in flight is dropped with the pointer.
    host.moveMouse({area.x + area.width * 0.5, area.y - 200})
    Swag.require(not tip.isVisible() and view.previewWanted.load() == Swag.U64.Max)

    // A paused seek whose picture is late shows its preview over the knob.
    view.awaitingFrame = true
    view.showPreview()
    Swag.require(not tip.isVisible())
    Threading.Thread.sleep(200_ms)
    view.showPreview()
    Swag.require(tip.isVisible() and tip.time == "0:00")
    view.awaitingFrame = false
    view.showPreview()
    Swag.require(not tip.isVisible())

    // Closing the window with that decode still running waits for it.
    host.shutdown()
}
