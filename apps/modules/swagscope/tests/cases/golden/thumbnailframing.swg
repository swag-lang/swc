#global private

using Core, Gui, Pixel

// Detailed subjects near the edge stay visible when the tiles change aspect.
func attentionBoard(host: *Testing.HeadlessHost, posters: bool)->*ViewerWindow
{
    let window   = boardWindow(host, not posters, films: false, width: 880, height: 560)
    let explorer = unwrap window.explorer
    let names    = ["Landscape.mp4", "Portrait.jpg", "Portrait recording.webm"]
    for name, index in names
    {
        let width  = index == 0 ? 240 : 180
        let height = index == 0 ? 120 : 200
        var image  = Image.create(width, height, .RGB8)
        image.fill(Color.fromRgb(28, 32, 38))
        for y in (index == 0 ? 24 : 10) until (index == 0 ? 96 : 70)
        {
            for x in (index == 0 ? 160 : 72) until (index == 0 ? 216 : 108)
            {
                let pixel = image.pixels.storage() + cast(u64, (height - 1 - y) * image.rowStride + x * 3)
                pixel[0] = 220
                pixel[1] = cast(u8, (x + y) % 2 == 0 ? 156 : 136)
                pixel[2] = 104
            }
        }

        explorer.entries.add({name: name, path: name, attempted: true,
                              texture: host.app.renderer.addImage(ref image),
                              framing: ThumbnailFraming.analyze(ref image)})
    }

    explorer.forceBoard(true, posters ? .Posters : .Grid)
    showBoard(host, window, "Pictures", posters ? "Portraits" : "Smart framing")
    return window
}

#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window       = attentionBoard(ref host, false)
    let explorer     = unwrap window.explorer
    let grid         = explorer.grid
    let picture      = grid.tileRect(1)
    let subjectPoint = grid.localToSurface(Math.Point{picture.horzCenter(), picture.y + picture.height * 0.2})
    let image        = host.renderSettled(ref host.surfaceWnd)
    let subject      = image.pixelColor(cast(s32, subjectPoint.x), cast(s32, subjectPoint.y))
    Swag.require(subject.r > 180 and subject.g > 100)
    Pixel.Testing.assertImageGolden(ref image, "framing.grid.paper")
}

#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = attentionBoard(ref host, true)
    let image  = host.renderSettled(window)
    Pixel.Testing.assertImageGolden(ref image, "framing.posters.encre")
}

// The same grid renders decoded pictures, a video frame and the authored openings of documents.
#[Swag.TestTag("golden")]
#test
{
    var host:    Testing.HeadlessHost
    let window   = boardWindow(ref host, false, films: false, width: 1070, height: 330)
    let explorer = unwrap window.explorer
    let samples: [6] struct {name, file: string} = [
        {"Map.jpg",          "jpg/progressive.jpg"},
        {"Wide title.png",   "png/title.png"},
        {"Recording.y4m",    "y4m/sample.y4m"},
        {"Field report.pdf", "pdf/mixed-text-scan.pdf"},
        {"Field notes.odt",  "odt/sample.odt"},
        {"Long report.docx", "docx/internet-governance.docx"}]

    var service: ThumbnailService
    for sample in samples
    {
        let path  = scopeTestFixturePath(sample.file)
        var image = expect service.render(path)
        Swag.require(image.isValid())
        ThumbnailFraming.labelImage(ref image)
        let framing = ThumbnailFraming.fromImage(ref image)
        explorer.entries.add({name: sample.name, path: path, attempted: true,
                              size: (expect File.info(path)).size,
                              duration: thumbnailDuration(ref image),
                              texture: host.app.renderer.addImage(ref image),
                              framing: framing})
    }

    explorer.forceBoard(true, .Grid)
    showBoard(ref host, window, "Examples", "Mixed thumbnails")
    let image = host.renderSettled(window)
    assertScopeImageGolden(ref image, "framing.mixed.encre")
}
