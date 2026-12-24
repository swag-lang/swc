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

    // The inset can widen the frame enough to cross the tile's original crop threshold.
    let nearSquare = fresh.crop(1199, 1312, 1.4, .Grid, .Fill)
    Swag.require(nearSquare.width == 1199 and nearSquare.height < 1312)
    Swag.require(fresh.crop(80, 320, 1.4, .Grid, .Fill) == Math.Rectangle{0, 0, 80, 320})
    Swag.require(fresh.crop(1199, 1312, 1.4, .Grid, .Whole) == Math.Rectangle{0, 0, 1199, 1312})
}

// A distinct silhouette should stay whole even if the foreground has more fine texture.
#test
{
    var picture = Image.create(140, 160, .RGB8)
    picture.fill(Color.fromRgb(37, 159, 230))
    picture.visitPixels()
    {
        let line = image.height - 1 - y
        if (x >= 57 and x < 83 and line >= 7 and line < 101) or
           (x >= 51 and x < 89 and line >= 10 and line < 22)
        {
            pix[0] = 217
            pix[1] = 56
            pix[2] = 40
        }
        else if line >= 123
        {
            Memory.set(pix, cast(u8, (x + y) % 2 * 255), 3)
        }
    }

    // The old cache describes a crop anchored at the opposite end of the image.
    picture.metadata.add(ImageMetadata{tag: "scope.thumbnail.crop", value: "FFFFFFFFFF"})
    let recovered = ThumbnailFraming.fromImage(ref picture)
    let crop      = recovered.crop(140, 160, 4.0 / 3, .Grid, .Cover)
    Swag.require(crop.y <= 7 and crop.bottom() >= 101 and crop.height == 105)
    ThumbnailFraming.labelImage(ref picture)
    let saved = ThumbnailFraming.fromImage(ref picture)
    Swag.require(saved.crop(140, 160, 4.0 / 3, .Grid, .Cover) == crop)
}

// A document excerpt starts at the top and keeps the full line width.
#test
{
    let framing: ThumbnailFraming
    Swag.require(framing.crop(200, 300, 4.0 / 3, .Grid, .Page) == Math.Rectangle{0, 0, 200, 150})
    Swag.require(framing.crop(100, 400, 4.0 / 3, .Grid, .Page) == Math.Rectangle{0, 0, 100, 75})
    Swag.require(framing.crop(320, 180, 4.0 / 3, .Grid, .Page) == Math.Rectangle{0, 0, 320, 180})
}

// Even a very wide photo or video frame uses the full tile. An online poster fits whole.
#test
{
    var host: Testing.HeadlessHost
    let window   = boardWindow(ref host, true, films: false, width: 880, height: 560)
    let explorer = unwrap window.explorer
    for name, index in ["Panorama.jpg", "Preview.mp4", "Poster.mp4"]
    {
        var image = Image.create(320, 80, .RGB8)
        image.fill(Color.fromRgb(0, 80, 140))
        if index != 0
        {
            let movie = OnlineMovie{title: name, sources: "TMDB"}
            movie.label(ref image, index == 1 ? .Frame : .Poster)
        }

        let texture = host.app.renderer.addImage(ref image)
        explorer.entries.add({name: name, path: name, texture: texture,
                              framing: ThumbnailFraming.analyze(ref image),
                              attempted: true})
        explorer.entries[index].media.setMovie(MovieSummary.fromImage(ref image))
    }

    explorer.forceBoard(true, .Grid)
    showBoard(ref host, window, "Pictures", "Scans")
    let grid = explorer.grid
    let modes: [3] ExplorerMode = [.Small, .Medium, .Large]
    for mode in modes
    {
        explorer.setMode(mode)
        let shot = host.renderSettled(ref host.surfaceWnd)
        for row in 3
        {
            let tile = grid.tileRect(row)
            let top  = grid.localToSurface(Math.Point{tile.horzCenter(), tile.y + 2})
            let left = grid.localToSurface(Math.Point{tile.x + 2, tile.vertCenter()})
            for point in [top, left]
            {
                let ink      = shot.pixelColor(cast(s32, point.x), cast(s32, point.y))
                let entry    = ref explorer.entries[explorer.shown[row]]
                let expected = entry.name == "Poster.mp4" ? window.themeColors().raised : Color.fromRgb(0, 80, 140)
                Swag.require(ink == expected)
            }
        }
    }
}

// Transparent margins do not make a short font specimen or model tiny on any Explorer scale.
#test
{
    var host: Testing.HeadlessHost
    let window   = boardWindow(ref host, true, films: false, width: 880, height: 560)
    let explorer = unwrap window.explorer
    for name in ["Avocado.glb", "Lantern.glb"]
    {
        var image = Image.create(200, 200, .RGBA8)
        image.fill(Color.fromArgb(0))
        image.visitPixels()
        {
            if x >= 80 and x < 120 and y >= 70 and y < 130
            {
                pix[0] = 220
                pix[1] = 255
                pix[2] = 255
                pix[3] = 255
            }
        }

        image.metadata.add(ImageMetadata{tag: Viewers.Model.FramedThumbnailTag, value: "1"})
        let texture = host.app.renderer.addImage(ref image)
        explorer.entries.add({name: name, path: name, texture: texture,
                              framing: ThumbnailFraming.fromImage(ref image), attempted: true})
    }

    explorer.forceBoard(true, .Grid)
    showBoard(ref host, window, "Artwork", "Transparent margins")

    let modes:     [3] ExplorerMode = [.Small, .Medium, .Large]
    var lastWidth: f32
    for mode in modes
    {
        explorer.setMode(mode)
        let shot = host.renderSettled(ref host.surfaceWnd)
        let grid = explorer.grid
        Swag.require(grid.tileRect(0).width > lastWidth)
        lastWidth = grid.tileRect(0).width
        for row in 2
        {
            let tile        = grid.tileRect(row)
            let point       = grid.localToSurface(Math.Point{tile.horzCenter(), tile.y + tile.height * 0.25})
            let ink         = shot.pixelColor(cast(s32, point.x), cast(s32, point.y))
            let groundPoint = grid.localToSurface(Math.Point{tile.x + 5, tile.vertCenter()})
            Swag.require(ink != grid.themeColors().raised)
            Swag.require(shot.pixelColor(cast(s32, groundPoint.x), cast(s32, groundPoint.y)) == grid.themeColors().raised)
        }
    }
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
    for y in [tile.y + 14, tile.bottom() - 14]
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
