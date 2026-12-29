#global private

using Swag, Core, Pixel

// A still picture publishes its zoom and orientation immediately, even while the
// texture settles. Direct manipulation and replacement must retire the old movement.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 220)
    defer host.shutdown()
    host.setReducedMotion(false)
    var image = Image.create(600, 400, .RGBA8)
    image.fill(Argb.White)
    let view = ImageView.create(ref host.root, {0, 0, 300, 200})
    view.setImage(#move image)
    host.finishAnimations()
    let anchor = Math.Point{100, 80}
    let before = view.pixelAt(anchor)
    host.mouseWheel(anchor, 1)
    let after = view.pixelAt(anchor)
    Swag.require(before.x == after.x and before.y == after.y)
    Swag.require(host.app.animator.isActive(view.transformMotion))
    host.advanceAnimations(0.04)
    Swag.require(view.remaining > 0 and view.remaining < 1)
    discard host.render()
    let during = view.pixelAt(anchor)
    Swag.require(Math.abs(during.x - before.x) <= 1 and Math.abs(during.y - before.y) <= 1)
    view.setPanOffset({1, 1})
    Swag.require(not host.app.animator.isActive(view.transformMotion))
    view.rotateClockwise()
    Swag.require(view.rotationQuarterTurns == 1)
    host.advanceAnimations(0.04)
    Swag.require(view.remaining > 0 and view.remaining < 1)
    discard host.render()
    view.clear()
    host.finishAnimations()
    Swag.require(view.remaining == 0 and not view.hasPicture())
}

// Only the renderer texture survives the old view, and only for one short handoff.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 220)
    defer host.shutdown()
    host.setReducedMotion(false)
    let previous = ImageView.create(ref host.root, {0, 0, 300, 200})
    let incoming = ImageView.create(ref host.root, {0, 0, 300, 200})
    previous.setImage(Image.create(80, 60, .RGB8))
    incoming.setImage(Image.create(120, 80, .RGB8))
    host.paint()
    incoming.fadeFromRetiringPicture(previous)
    Swag.require(not previous.presentationTexture().isValid())
    previous.destroy()
    host.advanceAnimations(0.04)
    discard host.render()
    Swag.require(incoming.previousTexture.isValid() and incoming.previousOpacity > 0 and incoming.previousOpacity < 1)
    host.finishAnimations()
    Swag.require(not incoming.previousTexture.isValid() and incoming.presentationTexture().isValid())
}

// A movie decoded away from the widget is published by ownership exchange only.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 220)

    var image = Image.create(4, 2, .RGBA8)
    image.fill(Argb.White)
    let fileName = Testing.tempFilePath("gui-imageview-", ".gif")
    defer discard catch File.delete(fileName)
    let encoded = expect image.encode("prepared.gif")
    expect File.writeAllBytes(fileName, unwrap encoded.toSlice())
    var movie: Movie
    expect movie.load(fileName)

    let view = ImageView.create(ref host.root, {0, 0, 300, 200})
    Swag.require(view.exchangeMovie(ref movie))
    Swag.require(view.movie.isValid() and not movie.isValid())
    Swag.require(view.movie.frameCount == 1 and view.uploadedTexture.isValid())

    var replacement: Movie
    expect replacement.load(fileName)
    Swag.require(view.exchangeMovie(ref replacement))
    Swag.require(view.movie.isValid() and replacement.isValid())
}

// A still image starts fitted, supports explicit zoom, and releases its renderer texture cleanly.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 220)

    let view  = ImageView.create(ref host.root, {0, 0, 300, 200})
    var image = Image.create(100, 50, .RGBA8)
    image.fill(Argb.White)
    view.setImage(image)

    Swag.require(view.isFitted)
    Swag.require(Math.isEqualEpsilon(view.effectiveZoom(), 3, 0.001))

    view.actualSize()
    Swag.require(not view.isFitted)
    Swag.require(Math.isEqualEpsilon(view.effectiveZoom(), 1, 0.001))

    view.zoomIn()
    Swag.require(Math.isEqualEpsilon(view.effectiveZoom(), 1.25, 0.001))

    view.setPanOffset({37, -24})
    Swag.require(view.panOffset == Math.Point{37, -24} and not view.isFitted)

    view.zoomToFit()
    Swag.require(view.isFitted)
    Swag.require(view.panOffset == Math.Point{})

    view.rotateClockwise()
    Swag.require(view.rotationQuarterTurns == 1 and not view.isMirrored)
    Swag.require(Math.isEqualEpsilon(view.effectiveZoom(), 2, 0.001))
    view.mirrorHorizontally()
    Swag.require(view.rotationQuarterTurns == 3 and view.isMirrored)
    view.mirrorVertically()
    Swag.require(view.rotationQuarterTurns == 3 and not view.isMirrored)
    view.rotateCounterClockwise()
    Swag.require(view.rotationQuarterTurns == 2)
    view.resetTransform()
    Swag.require(view.rotationQuarterTurns == 0 and not view.isMirrored)

    let textureHandle = view.uploadedTexture.handle
    image.fill(Argb.Red)
    view.updateImage(ref image)
    Swag.require(view.uploadedTexture.handle == textureHandle)
    Swag.require(view.image.pixels[0] == 255 and view.image.pixels[1] == 0)
    Swag.require(view.isFitted)

    view.clear()
    Swag.require(not view.uploadedTexture.isValid() and view.rotationQuarterTurns == 0 and not view.isMirrored)
}

// Fitting averages fine colour rules at display size and keeps the original samples for 100%.
#test
{
    var host: Testing.HeadlessHost
    host.setup(60, 40)
    let view    = ImageView.create(ref host.root, {0, 0, 30, 10})
    var stripes = Image.create(90, 30, .RGB8)
    for offset in stripes.byteCount
    {
        stripes.pixels[offset] = offset % 9 % 4 == 0 ? 255 : 0
    }

    view.setImage(stripes)
    view.actualSize()
    let atSourceSize = host.render()

    view.enableAreaFilteredFit()
    view.zoomToFit()
    host.paint()
    Swag.drainWork()
    let fitted  = host.render()
    let preview = view.fitPreview.texture
    Swag.require(preview.isValid() and preview.width == 30 and preview.height == 10)
    Swag.require(fitted.pixelColor(15, 5) == Color.fromRgb(85, 85, 85))

    view.actualSize()
    let actual = host.render()
    Swag.require(Memory.compare(actual.pixels.storage(), atSourceSize.pixels.storage(), actual.byteCount) == 0)
    Swag.require(Memory.compare(view.image.pixels.storage(), stripes.pixels.storage(), stripes.byteCount) == 0)

    view.zoomToFit()
    host.paint()
    Swag.require(view.fitPreview.texture.handle == preview.handle)

    // Changing the view's size may have submitted another filter job. Retirement lets that
    // job finish without allowing its pixels to replace the original or start a fresh job.
    view.setPosition({0, 0, 24, 8})
    host.paint()
    discard view.retireFilteredFit()
    Swag.drainWork()
    Swag.require(view.retireFilteredFit())
    host.paint()
    Swag.require(not view.fitPreview.texture.isValid() and not view.fitPreview.task.isPending())
}

// Replacing a preview takes ownership and keeps the reader's view of the same subject.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 220)
    let view    = ImageView.create(ref host.root, {0, 0, 300, 200})
    var preview = Image.create(64, 48, .RGB8)
    preview.fill(Argb.Blue)
    view.takeImage(ref preview)
    view.setZoom(2)
    view.setPanOffset({21, -17})
    view.rotateClockwise()
    view.mirrorHorizontally()
    let turns  = view.rotationQuarterTurns
    let offset = view.panOffset

    var full = Image.create(256, 192, .RGB8)
    full.fill(Argb.Red)
    let pixels = full.pixels.storage()
    view.takeReplacementImage(ref full, 4)

    let picture = unwrap view.picture()
    Swag.require(not full.isValid() and picture.pixels.storage() == pixels)
    Swag.require(picture.width == 256 and picture.height == 192 and picture.pixelColor(0, 0).r == 255)
    Swag.require(not view.isFitted and view.zoom == 0.5 and view.panOffset == offset)
    Swag.require(view.rotationQuarterTurns == turns and view.isMirrored)
}

// The zoom signal fires only when the effective scale changes, including at both limits.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 220)
    let view  = ImageView.create(ref host.root, {0, 0, 300, 200})
    var image = Image.create(100, 50, .RGBA8)
    image.fill(Argb.White)
    view.setImage(image)

    var zoomChanges: u32
    view.sigZoomChanged += func|ref zoomChanges|(_) { zoomChanges += 1 }
    view.setZoom(2)
    Swag.require(zoomChanges == 1)
    view.setZoom(2)
    Swag.require(zoomChanges == 1)

    view.setZoom(100)
    Swag.require(view.effectiveZoom() == ImageView.MaxZoom and zoomChanges == 2)
    Swag.require(not view.canZoomIn() and view.canZoomOut())
    view.zoomIn()
    Swag.require(zoomChanges == 2)
    host.mouseWheel({150, 100}, 1)
    Swag.require(zoomChanges == 2)

    view.setZoom(0)
    Swag.require(view.effectiveZoom() == ImageView.MinZoom and view.canZoomIn() and not view.canZoomOut())
}

// A tiny picture fitted to the view already shows past the largest zoom, so a zoom in leaves it
// as it is instead of clamping it smaller, and a zoom out still shrinks it.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 220)
    let view  = ImageView.create(ref host.root, {0, 0, 300, 200})
    var image = Image.create(2, 1, .RGBA8)
    image.fill(Argb.White)
    view.setImage(image)

    let fitted = view.effectiveZoom()
    Swag.require(view.isFitted and fitted > ImageView.MaxZoom)
    Swag.require(not view.canZoomIn() and view.canZoomOut())
    view.zoomIn()
    host.mouseWheel({150, 100}, 1)
    Swag.require(view.isFitted and view.effectiveZoom() == fitted)
    view.zoomOut()
    Swag.require(not view.isFitted and view.effectiveZoom() == ImageView.MaxZoom)
}

// The frame signal fires only when seeking changes the displayed frame.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 220)
    let view = ImageView.create(ref host.root, {0, 0, 300, 200})
    var frameChanges: u32
    view.sigFrameChanged += func|ref frameChanges|(_) { frameChanges += 1 }

    view.setFrameIndex(0)
    Swag.require(frameChanges == 0)

    let fileName = guiTestFixturePath("imageset-animation.webp")
    expect view.loadMovie(fileName.toString())
    view.setFrameIndex(0)
    view.setFrameIndex(-1)
    Swag.require(view.movie.frameIndex == 0 and frameChanges == 0)

    view.setFrameIndex(1)
    Swag.require(view.movie.frameIndex == 1 and frameChanges == 1)
    view.setFrameIndex(100)
    Swag.require(view.movie.frameIndex == 2 and frameChanges == 2)
}

// Exchanging a picture keeps the texture and the view, and hands the previous pixels back.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 220)

    let view  = ImageView.create(ref host.root, {0, 0, 300, 200})
    var image = Image.create(100, 50, .RGBA8)
    image.fill(Argb.White)
    view.setImage(image)

    let textureHandle = view.uploadedTexture.handle
    var next = Image.create(100, 50, .RGBA8)
    next.fill(Argb.Red)
    let nextPixels = next.pixels.buffer
    view.exchangeImage(ref next)

    // The view shows the new picture, and the caller now owns the one that just left it.
    Swag.require(view.uploadedTexture.handle == textureHandle)
    Swag.require(view.image.pixels.buffer == nextPixels)
    Swag.require(view.image.pixels[0] == 255 and view.image.pixels[1] == 0)
    Swag.require(next.pixels[0] == 255 and next.pixels[1] == 255)
    Swag.require(view.isFitted)

    // A different geometry falls back to a copy and leaves the caller's picture alone.
    var wider = Image.create(120, 50, .RGBA8)
    wider.fill(Argb.Blue)
    let widerPixels = wider.pixels.buffer
    view.exchangeImage(ref wider)
    Swag.require(wider.pixels.buffer == widerPixels)
    Swag.require(view.image.width == 120)
}

// The texture of linear light holds encoded colors, and follows the pixels that replace the light.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 220)

    func gray(light: f32)->Image
    {
        var result = Image.create(100, 50, .GrayF32)
        result.setColorEncoding(.Linear)
        for ref sample in Swag.makeSlice(cast([*] f32, result.pixels.storage()), 5000)
        {
            deref sample = light
        }

        return result
    }

    func shown(view: *ImageView)->u8
    {
        let bytes = view.app().renderer.readTexturePixels(view.uploadedTexture, .RGBA8)
        return bytes[0]
    }

    let view  = ImageView.create(ref host.root, {0, 0, 300, 200})
    var light = gray(0.18)
    view.setImage(light)
    Swag.require(shown(view) == 118)

    light = gray(0.5)
    view.updateImage(ref light)
    Swag.require(shown(view) == 188)

    light = gray(1)
    view.exchangeImage(ref light)
    Swag.require(shown(view) == 255 and view.image.colorEncoding == .Linear)
}

// A one-shot decode can hand its storage to the view without allocating a second pixel buffer.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 220)

    let view  = ImageView.create(ref host.root, {0, 0, 300, 200})
    var image = Image.create(100, 50, .RGBA8)
    image.fill(Argb.Red)
    let pixels = image.pixels.buffer

    view.takeImage(ref image)

    Swag.require(not image.isValid())
    Swag.require(view.image.pixels.buffer == pixels)
    Swag.require(view.uploadedTexture.isValid() and view.isFitted)
}

// Counts the pixels of one row that sit between the two plateaus of an opaque red-on-white
// picture, which is how wide the edges crossing that row are drawn.
private func edgeSpread(image: *Image, row: s32)->s32
{
    var result = 0_s32
    for x in image.width
    {
        let green = cast(s32, image.pixelColor(x, row).g)
        if green > 8 and green < 247
        {
            result += 1
        }
    }

    return result
}

// A display cache changes the sampled texture, while the SVG still determines layout and zoom.
#test
{
    const Source = #raw """

        <svg viewBox="0 0 5184 3456">
        <rect width="5184" height="3456" fill="#2040E0" opacity=".65"/>
        <rect x="2500" width="60" height="3456" fill="#40E020"/>
        </svg>

        """
    var host: Testing.HeadlessHost
    host.setup(1280, 853)
    let drawing = expect Svg.Drawing.parse(Source)
    let view    = ImageView.create(ref host.root, {0, 0, 1280, 853})

    // Different colors distinguish the overview from the rasterized tiles.
    var cache = Image.create(2048, 1365, .BGRA8)
    cache.fill(Color.fromRgb(224, 40, 32))
    view.setDrawing(#move drawing, #move cache)
    Swag.require(view.contentSize().width == 5184 and view.contentSize().height == 3456)
    Swag.require(Math.isEqualEpsilon(view.effectiveZoom(), 853.0_f32 / 3456, 0.000001))
    let fitted = view.contentRect()
    Swag.require(Math.isEqualEpsilon(fitted.x, 0.25, 0.001) and Math.isEqualEpsilon(fitted.height, 853, 0.001))
    let fitImage  = host.render(ref host.root)
    let fittedInk = fitImage.pixelColor(640, 426)
    Swag.require(fittedInk.r > fittedInk.b)

    view.setZoom(0.625)
    let magnified = view.contentRect()
    Swag.require(Math.isEqualEpsilon(magnified.width, 3240, 0.001) and Math.isEqualEpsilon(magnified.height, 2160, 0.001))
    discard host.render(ref host.root)
    view.tileRender.task.wait()
    let zoomImage = host.render(ref host.root)
    let zoomInk   = zoomImage.pixelColor(640, 426)
    Swag.require(zoomInk.b > zoomInk.r)
    let stripe = zoomImage.pixelColor(600, 426)
    Swag.require(stripe.g > stripe.b)
    Swag.require(view.tileRender.task.isPending() or view.tileRender.task.isDone())
    view.tileRender.task.wait()
    discard host.render(ref host.root)

    // Successive zooms borrow the last ready detail even while a newer job is pending.
    view.setZoom(1.25)
    let zooming = host.render(ref host.root)
    Swag.require(zooming.pixelColor(640, 426) == zoomInk)
    Swag.require(zooming.pixelColor(565, 426) == stripe)
    view.tileRender.task.wait()
    discard host.render(ref host.root)
    view.setZoom(0.4)
    let zoomingOut = host.render(ref host.root)
    Swag.require(view.tileRender.previous.scale == 0.625)
    Swag.require(zoomingOut.pixelColor(640, 426) == zoomInk)
    Swag.require(zoomingOut.pixelColor(615, 426) == stripe)
    Swag.require(zoomingOut.pixelColor(1270, 426) == fittedInk)

    // Let a cancelled job retire before waiting for the current zoom's tiles.
    view.tileRender.task.wait()
    discard host.render(ref host.root)
    view.tileRender.task.wait()
    discard host.render(ref host.root)
    view.tileRender.task.wait()
    let settled     = host.render(ref host.root)
    let restoredInk = settled.pixelColor(1270, 426)
    Swag.require(restoredInk.b > restoredInk.r)
    Swag.require(view.tileRender.previous.tiles.count() == 0)
}

// A high-DPI viewport crosses a tile boundary at maximum zoom and keeps its tiles when panned.
#test
{
    const Source = #raw """

        <svg viewBox="0 0 100 100">
        <rect x="-20" width="140" height="100" fill="#FF0000"/>
        <rect x="50" width="70" height="100" fill="#0000FF"/>
        </svg>

        """
    var host: Testing.HeadlessHost
    host.setup(470, 160, dpiScale: 1.5)
    let view    = ImageView.create(ref host.root, {10, 10, 450, 140})
    let drawing = expect Svg.Drawing.parse(Source, {preferScanFills: true})
    view.setDrawing(#move drawing)
    view.setZoom(ImageView.MaxZoom)

    let zoomed = host.render(ref host.root)
    Swag.require(zoomed.pixelColor(300, 120).argb == Argb.Red)
    for x in 360 until 680
    {
        Swag.require(zoomed.pixelColor(x, 120).argb == Argb.Blue)
    }

    let cached = view.tileRender.current.tiles.count()
    Swag.require(cached > 2)
    host.surface.invalidateRect({30, 30, 4, 4})
    host.surface.paintWnd(ref host.root)
    Swag.require(view.tileRender.current.tiles.count() == cached)

    let tileBounds = Math.Rectangle{4608, 4608, 512, 512}
    let handle     = (unwrap view.tileRender.current.tiles.find(tileBounds)).texture.handle
    view.setPanOffset({12, 0})
    let panned = host.render(ref host.root)
    Swag.require(panned.pixelColor(360, 120).argb == Argb.Red)
    Swag.require(panned.pixelColor(400, 120).argb == Argb.Blue)
    Swag.require((unwrap view.tileRender.current.tiles.find(tileBounds)).texture.handle == handle)

    view.setZoom(1)
    view.setPanOffset({0, 0})
    let actual = host.render(ref host.root)
    Swag.require(actual.pixelColor(260, 120).argb == view.themeColors().view_Bk.argb)
    Swag.require(actual.pixelColor(300, 120).argb == Argb.Red)
}

// A large still image uploads an overview and retains native source tiles across zoom changes.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 160)
    let view   = ImageView.create(ref host.root, {0, 0, 320, 160})
    var source = Image.create(1280, 640, .BGRA8)
    source.visitPixels()
    {
        deref cast(*u32, pix) = x < 640 ? 0xFFFF0000_u32 : 0xFF0000FF_u32
    }

    var overview = Image.create(320, 160, .BGRA8)
    overview.fill(Argb.Green)
    view.takeImage(ref source, ref overview)
    Swag.require(not source.isValid())
    Swag.require(view.picture()!.width == 1280)
    let fitted = host.render()
    Swag.require(fitted.pixelColor(100, 80).argb == Argb.Green)
    Swag.require(view.tileRender.current.tiles.count() == 0)

    view.actualSize()
    host.paint()
    view.tileRender.task.wait()
    let detail = host.render()
    Swag.require(detail.pixelColor(100, 80).argb == Argb.Red)
    Swag.require(detail.pixelColor(250, 80).argb == Argb.Blue)
    let bounds = Math.Rectangle{512, 0, 512, 512}
    let handle = (unwrap view.tileRender.current.tiles.find(bounds)).texture.handle

    view.setZoom(3)
    let zoomed = host.render()
    Swag.require(zoomed.pixelColor(100, 80).argb == Argb.Red)
    Swag.require(zoomed.pixelColor(250, 80).argb == Argb.Blue)
    Swag.require((unwrap view.tileRender.current.tiles.find(bounds)).texture.handle == handle)

    view.setZoom(0.5)
    host.paint()
    view.tileRender.task.wait()
    let reduced = host.render()
    Swag.require(view.tileRender.current.scale == 0.5)
    Swag.require(reduced.pixelColor(250, 80).argb == Argb.Blue)
}

// A vector document is drawn at the scale the view shows it at, so a magnified drawing is drawn
// again rather than magnified: its edges stay a pixel wide however far the view zooms in.
//
// The same document rasterized once at its view-box size and shown through the picture path is
// the control: there the zoom magnifies pixels, and every edge is spread over the zoom factor.
// The document is opaque and covers its whole view box, so the only pixels between the two
// plateaus of the measured row are the two edges of the disc.
#test
{
    const Source = """
        <svg viewBox='0 0 40 40'><rect width='40' height='40' fill='#FFFFFF'/>\
        <circle cx='20' cy='20' r='16' fill='#FF0000'/></svg>
        """

    var host: Testing.HeadlessHost
    host.setup(240, 240)

    let drawing = expect Svg.Drawing.parse(Source)
    let view    = ImageView.create(ref host.root, {0, 0, 240, 240})

    view.setDrawing(drawing)
    Swag.require(view.hasContent() and view.isFitted)
    Swag.require(view.contentSize().width == 40 and view.contentSize().height == 40)
    Swag.require(Math.isEqualEpsilon(view.effectiveZoom(), 6, 0.001))

    // A row crossing the disc where its edge is slanted, so the edge covers more than one column
    // and its width is what the measure reports.
    const SlantedRow = 52_s32
    var vectorRender = host.render(ref host.root)
    let vectorEdge   = edgeSpread(ref vectorRender, SlantedRow)

    view.setImage(drawing.rasterize(40, 40, 1))
    Swag.require(not view.hasDrawing() and view.image.width == 40)
    Swag.require(Math.isEqualEpsilon(view.effectiveZoom(), 6, 0.001))
    var rasterRender = host.render(ref host.root)
    let rasterEdge   = edgeSpread(ref rasterRender, SlantedRow)

    Swag.require(vectorEdge > 0 and vectorEdge <= 8)
    Swag.require(rasterEdge >= vectorEdge * 3)

    view.clear()
    Swag.require(not view.hasContent() and not view.hasDrawing())
}

// A video frame reaches the view as planes: the texture is kept across frames, the geometry comes
// from the picture even though the view holds no image, and the next size starts a new texture.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 220)

    let view = ImageView.create(ref host.root, {0, 0, 300, 200})

    var planes: Array!{u8}
    planes.resize(100 * 50 + 50 * 50 * 2)
    Memory.set(planes.storage(), 235, 100 * 50)
    Memory.set(planes.storage() + 100 * 50, 128, 50 * 50 * 2)

    let picture = YuvPlanarView{
        luma: planes.toSlice(),
        chromaB: planes[100 * 50 to],
        chromaR: planes[100 * 50 + 50 * 25 to],
        lumaStride: 100,
        chromaStride: 50,
        width: 100,
        height: 50}

    view.updateVideoFrame(ref picture)
    Swag.require(view.hasContent())
    Swag.require(not view.image.isValid())
    Swag.require(view.uploadedTexture.isValid() and view.uploadedTexture.pixelFormat == .Yuv420)
    Swag.require(view.contentSize().width == 100 and view.contentSize().height == 50)
    Swag.require(view.isFitted)
    Swag.require(Math.isEqualEpsilon(view.effectiveZoom(), 3, 0.001))

    // The next picture of a playing stream reuses the texture the first one created.
    let textureHandle = view.uploadedTexture.handle
    view.updateVideoFrame(ref picture)
    Swag.require(view.uploadedTexture.handle == textureHandle)

    // So does one with an opacity, which shows the ground of the view.
    let covered = host.render().pixelColor(150, 100)
    var alpha: Array!{u8}
    alpha.resize(100 * 50)
    var clear = picture
    clear.alpha       = alpha.toSlice()
    clear.alphaStride = 100
    view.updateVideoFrame(ref clear)
    Swag.require(view.uploadedTexture.handle == textureHandle)
    Swag.require(host.render().pixelColor(150, 100) != covered)

    // A stream changing its chroma height needs a fresh texture at the same luma size.
    var fullHeight = picture
    fullHeight.chromaR = planes[100 * 50 + 50 * 50 to]
    fullHeight.fullHeightChroma = true
    view.updateVideoFrame(ref fullHeight)
    Swag.require(view.uploadedTexture.isValid() and view.uploadedTexture.pixelFormat == .Yuv422)
    Swag.require(view.uploadedTexture.handle != textureHandle)

    let fullHeightHandle = view.uploadedTexture.handle
    view.updateVideoFrame(ref fullHeight)
    Swag.require(view.uploadedTexture.handle == fullHeightHandle)

    // A stream that changes size, or a view that is cleared, starts over.
    let smaller = YuvPlanarView{
        luma: planes.toSlice(),
        chromaB: planes[100 * 50 to],
        chromaR: planes[100 * 50 + 50 * 25 to],
        lumaStride: 100,
        chromaStride: 50,
        width: 60,
        height: 40}
    view.updateVideoFrame(ref smaller)
    Swag.require(view.contentSize().width == 60 and view.contentSize().height == 40)

    view.clear()
    Swag.require(not view.hasContent())
    Swag.require(not view.uploadedTexture.isValid())
}

// A picture whose samples are not square is laid out and fitted with the size it is shown at,
// while the storage it was given keeps every column it holds.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 220)

    let view  = ImageView.create(ref host.root, {0, 0, 300, 200})
    var image = Image.create(100, 50, .RGBA8)
    image.fill(Argb.White)
    view.setImage(image)
    Swag.require(view.isFitted)
    Swag.require(Math.isEqualEpsilon(view.effectiveZoom(), 3, 0.001))

    // Two hundred columns across the same fifty rows: the fit halves.
    view.setDisplaySize(200, 50)
    Swag.require(view.isFitted)
    Swag.require(Math.isEqualEpsilon(view.effectiveZoom(), 1.5, 0.001))

    view.setDisplaySize(0, 0)
    Swag.require(Math.isEqualEpsilon(view.effectiveZoom(), 3, 0.001))
}

// The pixel a point names is the one drawn there, whatever rotation and mirror the view shows:
// each sample of a picture with eight distinct colors is found again under its own rendered cell.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 220)

    // Rows are stored bottom first; a pixel's red names its column and its green its row.
    var image = Image.create(4, 2, .RGBA8)
    for y in 2
    {
        for x in 4
        {
            let at = ((1 - y) * 4 + x) * 4
            image.pixels[at + 0] = cast(u8, 40 + x * 60)
            image.pixels[at + 1] = cast(u8, 60 + y * 120)
            image.pixels[at + 2] = 30
            image.pixels[at + 3] = 255
        }
    }

    Swag.require(image.pixelColor(3, 0).r == 220 and image.pixelColor(3, 0).g == 60)

    let view = ImageView.create(ref host.root, {0, 0, 300, 200})
    view.setImage(image)
    view.setZoom(20)
    for turn in 8
    {
        view.resetTransform()
        for _ in turn % 4
        {
            view.rotateClockwise()
        }

        if turn >= 4
        {
            view.mirrorHorizontally()
        }

        let frame = host.render(view)
        var found = 0
        for py in 4
        {
            for px in 6
            {
                // Sample in the middle of the 20-unit cells around the view's centre.
                let point = Math.Point{150 + (cast(f32, px) - 3) * 20 + 10, 100 + (cast(f32, py) - 2) * 20 + 10}
                let pixel = view.pixelAt(point)
                if not pixel.inside
                {
                    continue
                }

                let drawn  = frame.pixelColor(cast(s32, point.x), cast(s32, point.y))
                let stored = image.pixelColor(pixel.x, pixel.y)
                Swag.require(drawn.r == stored.r and drawn.g == stored.g, Format.toString("turn % at %,% names %,%", turn, px, py, pixel.x, pixel.y))
                found += 1
            }
        }

        Swag.require(found == 8)
    }

    Swag.require(not view.pixelAt(Math.Point{2, 2}).inside)
}

// The picture never leaves the view: smaller than it, it moves inside it; larger, it keeps
// covering it. A fitted picture still moves along the axis it leaves room on.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 220)
    let view  = ImageView.create(ref host.root, {0, 0, 300, 200})
    var image = Image.create(40, 20, .RGB8)
    image.fill(Argb.White)
    view.setImage(image)
    let client = view.paddedClientRect()

    // Fitted, the picture fills the width and leaves room above and below.
    Swag.require(view.panRange().y > 0)
    view.setPanOffset({500, 500})
    var shown = view.contentRect()
    Swag.require(Math.isEqualEpsilon(shown.x, client.x, 0.01) and Math.isEqualEpsilon(shown.bottom(), client.bottom(), 0.01))
    Swag.require(view.isFitted)

    // Smaller than the view, it stops at the edge it is pushed against.
    view.setZoom(1)
    view.setPanOffset({-500, -500})
    shown = view.contentRect()
    Swag.require(Math.isEqualEpsilon(shown.x, client.x, 0.01) and Math.isEqualEpsilon(shown.y, client.y, 0.01))

    // Larger than the view, it keeps covering it.
    view.setZoom(20)
    view.setPanOffset({5000, -5000})
    shown = view.contentRect()
    Swag.require(Math.isEqualEpsilon(shown.x, client.x, 0.01) and Math.isEqualEpsilon(shown.bottom(), client.bottom(), 0.01))

    // Zooming out from a corner brings it back into the view.
    let corner = Math.Point{client.right() - 1, client.bottom() - 1}
    for _ in 40
    {
        host.mouseWheel(view.localToSurface(corner), -1)
    }

    shown = view.contentRect()
    Swag.require(shown.x >= client.x - 0.01 and shown.right() <= client.right() + 0.01)
    Swag.require(shown.y >= client.y - 0.01 and shown.bottom() <= client.bottom() + 0.01)
}

// A pixel filter changes what is presented, tiled or not, and leaves the decoded pixels alone.
#test
{
    var host: Testing.HeadlessHost
    host.setup(200, 100)
    let view  = ImageView.create(ref host.root, {0, 0, 200, 100})
    var image = Image.create(20, 10, .RGB8)
    image.fill(Color.fromRgb(200, 40, 90))
    view.setImage(image)
    view.setPixelFilter(func(picture) => picture.inspected({rendition: .Green}))
    host.paint()
    view.pixelFilter.task.wait()

    // The end of the job asks for the repaint that shows it.
    view.surface!.isDirty = false
    host.pump()
    Swag.require(view.surface.isDirty)
    var shown = host.render()
    Swag.require(shown.pixelColor(100, 50) == Color.fromRgb(40, 40, 40))
    Swag.require(view.picture()!.pixelColor(3, 3) == Color.fromRgb(200, 40, 90))

    // The filter survives a new picture, whose overview and tiles both go through it.
    var large = Image.create(1000, 500, .RGB8)
    large.fill(Color.fromRgb(10, 220, 90))
    let overview = large.resized(200, 100)
    view.takeImage(ref large, ref overview)
    host.paint()
    view.pixelFilter.task.wait()
    shown = host.render()
    Swag.require(shown.pixelColor(100, 50) == Color.fromRgb(220, 220, 220))
    view.setZoom(1)
    host.paint()
    view.tileRender.task.wait()
    shown = host.render()
    Swag.require(view.tileRender.current.tiles.count() != 0)
    Swag.require(shown.pixelColor(100, 50) == Color.fromRgb(220, 220, 220))

    view.setPixelFilter(null)
    host.paint()
    view.tileRender.task.wait()
    shown = host.render()
    Swag.require(shown.pixelColor(100, 50) == Color.fromRgb(10, 220, 90))
}

// A movie frame is filtered as it is uploaded, whether it is already shown or sought later.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 220)
    let view = ImageView.create(ref host.root, {0, 0, 300, 200})
    expect view.loadMovie(guiTestFixturePath("imageset-animation.webp").toString())
    view.setPaused(true)
    view.setPixelFilter(func(picture) => picture.inspected({rendition: .Alpha}))
    for index in view.movie.frameCount
    {
        view.setFrameIndex(index)
        let alpha = view.movie.frame.pixelColor(0, 0).a
        let shown = host.render()
        let area  = view.contentRect()
        Swag.require(shown.pixelColor(cast(s32, area.x) + 1, cast(s32, area.y) + 1) == Color.fromRgb(alpha, alpha, alpha))
    }
}

// Fitting one extent spans the viewport on that axis, follows a resize, and ends with a zoom.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 220)
    let view  = ImageView.create(ref host.root, {0, 0, 300, 200})
    var image = Image.create(100, 400, .RGB8)
    image.fill(Argb.White)
    view.setImage(image)
    Swag.require(view.fit == .Whole and Math.isEqualEpsilon(view.effectiveZoom(), 0.5, 0.001))
    view.zoomToFit(.Width)
    Swag.require(view.isFitted and Math.isEqualEpsilon(view.effectiveZoom(), 3, 0.001))
    view.setPanOffset({0, 10000})
    Swag.require(view.panOffset.y == 500 and view.fit == .Width)
    view.setPosition({0, 0, 200, 200})
    Swag.require(Math.isEqualEpsilon(view.effectiveZoom(), 2, 0.001) and view.panOffset.y == 300)
    view.rotateClockwise()
    Swag.require(Math.isEqualEpsilon(view.effectiveZoom(), 0.5, 0.001))
    view.zoomToFit(.Height)
    Swag.require(Math.isEqualEpsilon(view.effectiveZoom(), 2, 0.001))
    view.setZoom(1.5)
    Swag.require(not view.isFitted and view.fit == .Whole)
}

// Smooth sampling blends across the edge of a tile as it does inside one.
#test
{
    var host: Testing.HeadlessHost
    host.setup(240, 40)
    var image = Image.create(1024, 16, .RGB8)
    for y in image.height
    {
        for x in image.width
        {
            let level = cast(u8, (x * 16) & 0xFF)
            let at    = y * image.rowStride + x * 3
            image.pixels[at], image.pixels[at + 1], image.pixels[at + 2] = level
        }
    }

    let overview = image.resized(128, 2)
    let whole    = ImageView.create(ref host.root, {0, 0, 240, 40})
    whole.setSampling(.Linear)
    whole.setImage(image)
    whole.setZoom(8)
    let expected = host.render()

    let tiled = ImageView.create(ref host.root, {0, 0, 240, 40})
    tiled.setSampling(.Linear)
    var copy = image
    tiled.takeImage(ref copy, ref overview)
    tiled.setZoom(8)
    host.paint()
    tiled.tileRender.task.wait()
    let shown = host.render()
    Swag.require(tiled.tileRender.current.tiles.count() >= 2)
    for x in shown.width
    {
        let a = cast(s32, shown.pixelColor(x, 20).r)
        let b = cast(s32, expected.pixelColor(x, 20).r)
        Swag.require(Math.abs(a - b) <= 2, Format.toString("%: % %", x, a, b))
    }

    // Flat squares have no blended column between two texels.
    whole.bringToFront()
    whole.setSampling(.Pixel)
    let flat = host.render()
    Swag.require(flat.pixelColor(120, 20) == flat.pixelColor(126, 20))
}

// The pixel grid outlines source pixels once they are large enough, and only then.
#test
{
    var host: Testing.HeadlessHost
    host.setup(100, 100)
    let view  = ImageView.create(ref host.root, {0, 0, 100, 100})
    var image = Image.create(10, 10, .RGB8)
    image.fill(Argb.White)
    view.setImage(image)
    view.setPixelGrid(8)
    Swag.require(view.showsPixelGrid())
    let grid = host.render()
    Swag.require(grid.pixelColor(30, 35).r < 230 and grid.pixelColor(35, 40).r < 230)
    Swag.require(grid.pixelColor(35, 35) == Color.fromRgb(255, 255, 255))

    view.setZoom(6)
    Swag.require(not view.showsPixelGrid())
    view.setPixelGrid(0)
    view.zoomToFit()
    let plain = host.render()
    Swag.require(plain.pixelColor(30, 35) == Color.fromRgb(255, 255, 255))
}

// The visible region follows the pan and the orientation, and a region-backed picture counts the
// same samples as a decoded one.
#test
{
    var host: Testing.HeadlessHost
    host.setup(100, 100)
    let view  = ImageView.create(ref host.root, {0, 0, 100, 100})
    var image = Image.create(40, 600, .RGB8)
    for offset in image.byteCount
    {
        image.pixels[offset] = cast(u8, (offset * 31) & 0xFF)
    }

    view.setImage(image)
    Swag.require(view.visibleRegion() == Math.Rectangle{0, 0, 40, 600})
    view.setZoom(10)
    view.setPanOffset({10000, 10000})
    Swag.require(view.visibleRegion() == Math.Rectangle{0, 0, 10, 10})

    // Mirroring centres the picture again; its left edge then shows the last columns.
    view.mirrorHorizontally()
    Swag.require(view.visibleRegion() == Math.Rectangle{15, 295, 10, 10})
    view.setPanOffset({10000, 10000})
    Swag.require(view.visibleRegion() == Math.Rectangle{30, 0, 10, 10})

    let whole   = expect view.histogram()
    let encoded = expect image.encode("sample.bmp")
    var reader  = expect ImageReader.decode("sample.bmp", unwrap encoded.toSlice())
    Swag.require(view.takeImageReader(ref reader, 0))
    let regional = expect view.histogram()
    Swag.require(regional.pixelCount == whole.pixelCount and regional.highlightPixels == whole.highlightPixels)
    for channel in [ImageChannel.Red, .Green, .Blue]
    {
        Swag.require(regional.channel(channel).mean == whole.channel(channel).mean)
    }

    let part = expect view.histogram({region: {0, 100, 40, 300}})
    Swag.require(part.pixelCount == 12000)
}
