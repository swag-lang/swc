#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Pixel, Video, Gui, Viewers

// The cache keeps attention framing, while a preview without a cached offset crops at the center.
#test
{
    var image = Image.create(144, 96, .RGB8)
    image.fill(Color.fromRgb(16, 16, 16))
    image.visitPixels()
    {
        if x >= 106 and y >= 8 and y < 88
        {
            let value = cast(u8, (x + y) % 2 == 0 ? 220 : 80)
            Memory.set(pix, value, 3)
        }
    }

    ThumbnailFraming.labelImage(ref image)
    let path = Testing.tempFilePath("scope-framing-cache-", ".png")
    defer catch File.delete(path)
    expect ThumbnailCache.write(path, ref image)
    let cached = ThumbnailCache.read(path)
    Swag.require(cached.isValid() and cached.width == 144 and cached.height == 96)
    let framing = ThumbnailFraming.fromImage(ref cached)
    let crop    = framing.crop(144, 96, 1, .Square)
    Swag.require(crop.x > 24 and crop.right() >= 136)
    let fresh: ThumbnailFraming
    Swag.require(fresh.crop(144, 96, 1, .Square) == Math.Rectangle{24, 0, 96, 96})
    Swag.require(framing.crop(144, 96, 0.5, .Poster) == Math.Rectangle{0, 0, 144, 96})
}

// A very wide preview keeps its edges even when the Explorer uses square cover tiles.
#test
{
    var host: Testing.HeadlessHost
    let window   = boardWindow(ref host, true, films: false, width: 880, height: 560)
    let explorer = unwrap window.explorer
    var image    = Image.create(320, 80, .RGB8)
    image.visitPixels()
    {
        pix[0] = x < 24 ? 220 : 0
        pix[1] = x < 24 ? 0 : 80
        pix[2] = x < 24 ? 0 : 140
    }

    let texture = host.app.renderer.addImage(ref image)
    explorer.entries.add({name: "Preview.jpg", path: "Preview.jpg", texture: texture,
                          framing: ThumbnailFraming.analyze(ref image), attempted: true})
    explorer.forceBoard(true, .Covers)
    showBoard(ref host, window, "Pictures", "Scans")
    let grid = explorer.grid
    let tile = grid.tileRect(0)
    let left = grid.localToSurface(Math.Point{tile.x + 3, tile.vertCenter()})
    let x    = cast(s32, left.x)
    let y    = cast(s32, left.y)

    let whole = host.renderSettled(ref host.surfaceWnd)
    Swag.require(whole.pixelColor(x, y).r > 200 and whole.pixelColor(x, y).b < 10)
}

// The Explorer fits a composed thumbnail in a wide tile and preserves both ends after caching.
#test
{
    var image = Image.create(320, 320, .RGB8)
    image.visitPixels()
    {
        let edge = y < 28 or y >= 292
        pix[0] = edge ? 220 : 0
        pix[1] = 0
        pix[2] = edge ? 0 : 220
    }

    image.metadata.add(ImageMetadata{tag: Viewers.Model.FramedThumbnailTag, value: "1"})
    ThumbnailFraming.labelImage(ref image)
    let path = Testing.tempFilePath("scope-contain-thumbnail-", ".png")
    defer catch File.delete(path)
    expect ThumbnailCache.write(path, ref image)
    let cached = ThumbnailCache.read(path)
    Swag.require(cached.isValid())
    let framing = ThumbnailFraming.fromImage(ref cached)
    Swag.require(framing.contain)

    var host: Testing.HeadlessHost
    let window   = boardWindow(ref host, true, films: false, width: 880, height: 560)
    let explorer = unwrap window.explorer
    let texture  = host.app.renderer.addImage(ref cached)
    explorer.entries.add({name: "Model.glb", path: "Model.glb", texture: texture, framing: framing, attempted: true})
    explorer.forceBoard(true, .Grid)
    showBoard(ref host, window, "Models", "Scenes")

    let grid = explorer.grid
    let tile = grid.tileRect(0)
    Swag.require(tile.width > tile.height)
    let drawn = host.renderSettled(ref host.surfaceWnd)
    for y in [tile.y + 5, tile.bottom() - 5]
    {
        let point = grid.localToSurface(Math.Point{tile.horzCenter(), y})
        let color = drawn.pixelColor(cast(s32, point.x), cast(s32, point.y))
        Swag.require(color.r > 200 and color.b < 10)
    }
}

// Portrait video inside a wide canvas can have bands wider than a quarter of the frame.
#test
{
    var image = Image.create(160, 90, .RGB8)
    image.fill(Color.fromRgb(8, 8, 8))
    for y in 90
    {
        for x in 55 until 105
        {
            let pixel = image.pixels.storage() + cast(u64, y * image.rowStride + x * 3)
            Memory.set(pixel, 160, 3)
        }
    }

    Film.trimLetterbox(ref image)
    Swag.require(image.width == 50 and image.height == 90)
    var candidate: Film.ThumbnailCandidate
    candidate.image = Image.create(120, 90, .RGB8)
    candidate.image.fill(Color.fromRgb(56, 189, 248))
    candidate.prepare(320, 4.0 / 3.0)
    Swag.require(candidate.image.width == 160 and candidate.image.height == 90)
}

// When every cheap sample is black, the bounded exact-frame fallback still finds late content.
#test
{
    let path = Testing.tempFilePath("scope-late-thumbnail-", ".y4m")
    defer catch File.delete(path)
    for level in [0_u8, 13]
    {
        var clip = expect Clip.create(32, 24, expect FrameRate.create(24, 1))
        for index in 60
        {
            var image = Image.create(32, 24, .RGB8)
            image.fill(index == 59 ? Color.fromRgb(56, 189, 248) : Color.fromRgb(level, level, level))
            expect clip.addFrame(image)
        }

        expect clip.save(path)
        let thumbnail = expect Film.loadThumbnail(path)
        let colour    = thumbnail.pixelColor(16, 12)
        Swag.require(colour.g > 160 and colour.b > 200)
    }
}
