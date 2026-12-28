using Core, Pixel

const PageLabels = [
    {title: "BMP encoder and decoder",
     description: "The bundled BMP is decoded, converted to four pixel layouts, encoded by Swag, then decoded again."},
    {title: "TGA encoder and decoder",
     description: "The bundled TGA is regenerated as raw and RLE-compressed true-color images from RGB and BGR layouts."},
    {title: "JPEG encoder and decoder",
     description: "The bundled JPEG is regenerated at four quality levels and each encoded buffer is decoded for display."},
    {title: "PNG encoder and decoder",
     description: "The bundled PNG is regenerated with filtered, Adam7-interlaced, stored and alpha-bearing encodings."},
    {title: "GIF encoder and decoder",
     description: "The bundled GIF is regenerated with exact, transparent and quantized palettes before LZW decoding."},
    {title: "TIFF encoder and decoder",
     description: "The bundled TIFF is regenerated as uncompressed, PackBits and LZW-compressed RGB and RGBA data."},
    {title: "ICO encoder and decoder",
     description: "The bundled icon is regenerated as four 32-bit DIB entries with different sizes and alpha layouts."},
    {title: "WebP encoder and decoder",
     description: "The bundled WebP is regenerated as lossless VP8L data from RGB, BGR and alpha-bearing layouts."}]

const NavigationWidth = 112.0
const NavigationGap   = 8.0

const W                = 1260
const H                = 860
const GalleryCols      = 2
const GalleryRows      = 2
const CardsPerPage     = GalleryCols * GalleryRows
const PageCount        = cast(s32, PageLabels.count)
const CardHeaderHeight = 78.0
const MaxSourceSide    = 192.0
const AlphaFadeStep    = 16

const PageBmp  = 0
const PageTga  = 1
const PageJpg  = 2
const PagePng  = 3
const PageGif  = 4
const PageTiff = 5
const PageIco  = 6
const PageWebp = 7

struct SceneLayout
{
    scale: f32
    rect:  Math.Rectangle
}

struct DecoderCard
{
    title:   String
    details: String
    texture: Texture
}

var g_Window:      Env.Window
var g_WindowRenderer: PixelExample.WindowRenderer
late var g_Render: Pixel.IRenderer
var g_Painter:     Pixel.Painter
var g_Keyboard:    Input.Keyboard

late var g_TitleFont: *Pixel.Font
late var g_LabelFont: *Pixel.Font
late var g_HelpFont:  *Pixel.Font

var g_NeedsPaint = true
var g_Page:  s32
var g_Cards: [PageCount][CardsPerPage] DecoderCard

func loadFonts() fail
{
    let regular = try TypeFace.create("Inter Regular", #include("../../../../std/modules/gui/src/theme/inter-regular.ttf"))
    g_TitleFont = g_Render.fontCache().createFont(regular, 34)
    g_LabelFont = g_Render.fontCache().createFont(regular, 18)
    g_HelpFont  = g_Render.fontCache().createFont(regular, 14)
}

func normalizeSource(image: Image)->Image
{
    let maxSide = cast(f32, Math.max(image.width, image.height))
    if maxSide <= MaxSourceSide
    {
        return Image.create(image.width, image.height, image.pixelFormat, image.pixels.toSlice())
    }

    let scale     = MaxSourceSide / maxSide
    let newWidth  = Math.max(cast(s32, Math.round(cast(f32, image.width) * scale)), 1)
    let newHeight = Math.max(cast(s32, Math.round(cast(f32, image.height) * scale)), 1)
    return image.resized(newWidth, newHeight, .Quadratic)
}

func loadSource(fileName: string)->Image fail
{
    let sourceDir = Path.directoryName(#curlocation.fileName)
    let path      = Path.combine(sourceDir, "..", "datas", fileName)
    let image     = try Image.load(path)
    return normalizeSource(image)
}

func sourceVariant(source: Image, pixelFormat: PixelFormat, withAlphaBorder = false)->Image
{
    let converted = source.convertedTo(pixelFormat)
    var result    = Image.create(converted.width, converted.height, converted.pixelFormat, converted.pixels.toSlice())
    if not withAlphaBorder
    {
        return result
    }

    Swag.assert(pixelFormat.hasAlpha())
    var pixel = result.pixels.storage()
    for y in result.height
    {
        for x in result.width
        {
            let edgeDistance = Math.min(x, result.width - x - 1, y, result.height - y - 1)
            let borderAlpha  = cast(u8, Math.min(edgeDistance * AlphaFadeStep, 255))
            pixel[3] = cast(u8, ((cast(u16, pixel[3]) * borderAlpha + 127) / 255))
            pixel    += 4
        }
    }

    return result
}

func paletteVariant(source: Image, withAlpha: bool)->Image
{
    var result      = sourceVariant(source, withAlpha ? .RGBA8 : .RGB8)
    var pixel       = result.pixels.storage()
    let borderWidth = Math.max(Math.min(result.width, result.height) / 12, 1)
    for y in result.height
    {
        for x in result.width
        {
            pixel[0] = (pixel[0] >> 6) * 85
            pixel[1] = (pixel[1] >> 6) * 85
            pixel[2] = (pixel[2] >> 6) * 85
            if withAlpha
            {
                let edgeDistance = Math.min(x, result.width - x - 1, y, result.height - y - 1)
                if edgeDistance < borderWidth
                {
                    pixel[3] = 0
                }
            }

            pixel += result.bytesPerPixel
        }
    }

    return result
}

func nonNullBytes(bytes: maybe [..] u8)->[..] const u8
{
    Swag.assert(bytes != null)
    return Swag.makeSlice(cast([*] u8, bytes.buffer), bytes.count)
}

func setCard(card: *DecoderCard, title, encoding: string, image: Image, encodedSize: u64)
{
    card.title   = title
    card.details = Format.toString("% | % x % | % bytes", encoding, image.width, image.height, encodedSize)
    card.texture = g_Render.addImage(image)
}

func encodeCard(card: *DecoderCard, fileName, title, encoding: string, source: Image, options: maybe any = null) fail
{
    var encoded = try source.encode(fileName, options)
    encoded.makeLinear()

    let bytes   = nonNullBytes(encoded.toSlice())
    let decoded = try Image.decode(fileName, bytes)
    setCard(card, title, encoding, decoded, bytes.count)
}

#[Swag.Propagate]
func buildPages() fail
{
    buildBmpPage()
    buildTgaPage()
    buildJpgPage()
    buildPngPage()
    buildGifPage()
    buildTiffPage()
    buildIcoPage()
    buildWebpPage()
}

func drawWrappedText(painter: *Pixel.Painter, rect: Math.Rectangle, text: string, font: *Pixel.Font, color: Color)
{
    var richText: RichString = text
    var format:   RichStringFormat
    format.font.regular = font
    format.palette[0]   = color
    format.lineGap      = 0
    format.flags        = .WordWrap

    // Transform the clip with the gallery so it follows the text when the window resizes.
    painter.pushClippingSurfaceRect(painter.transform().transformBounds(rect))
    painter.drawRichString(rect, ref richText, format)
    painter.popClippingRect()
}

func computeSceneLayout(width, height: s32)->SceneLayout
{
    let surfaceWidth  = Math.max(width, 1)
    let surfaceHeight = Math.max(height, 1)
    let scaleX        = cast(f32, surfaceWidth) / cast(f32, W)
    let scaleY        = cast(f32, surfaceHeight) / cast(f32, H)

    with var result: #returntype
    {
        .scale  = Math.min(scaleX, scaleY)
        .rect   = Math.Rectangle{0, 0, cast(f32, W) * .scale, cast(f32, H) * .scale}
        .rect.x = Math.round((cast(f32, surfaceWidth) - .rect.width) * 0.5)
        .rect.y = Math.round((cast(f32, surfaceHeight) - .rect.height) * 0.5)
    }

    return result
}

func getCardRect(index: s32)->Math.Rectangle
{
    let gap         = 18.0
    let top         = 118.0
    let bottomInset = 42.0
    let cardWidth   = (W - 56.0 - (GalleryCols - 1) * gap) / cast(f32, GalleryCols)
    let cardHeight  = (H - top - bottomInset - (GalleryRows - 1) * gap) / cast(f32, GalleryRows)
    let col         = index % GalleryCols
    let row         = index / GalleryCols
    return Math.Rectangle{28 + col * (cardWidth + gap), top + row * (cardHeight + gap), cardWidth, cardHeight}
}

func fitTextureRect(bounds: Math.Rectangle, texture: Texture)->Math.Rectangle
{
    let scale  = Math.min(bounds.width / cast(f32, texture.width), bounds.height / cast(f32, texture.height))
    let width  = cast(f32, texture.width) * scale
    let height = cast(f32, texture.height) * scale
    return Math.Rectangle{bounds.horzCenter() - width * 0.5, bounds.vertCenter() - height * 0.5, width, height}
}

func drawCard(painter: *Pixel.Painter, rect: Math.Rectangle, card: DecoderCard)
{
    let headerRect    = Math.Rectangle{rect.x, rect.y, rect.width, CardHeaderHeight}
    let detailsRect   = Math.Rectangle{rect.x + 14, rect.y + 38, rect.width - 28, CardHeaderHeight - 42}
    let previewLeft   = rect.x + 14
    let previewTop    = rect.y + CardHeaderHeight + 14
    let previewWidth  = rect.width - 28
    let previewHeight = rect.height - CardHeaderHeight - 28
    let previewRect   = Math.Rectangle{previewLeft, previewTop, previewWidth, previewHeight}

    painter.fillRoundRect(rect, 18, 18, Argb.White)
    painter.drawRoundRect(rect, 18, 18, Color.fromArgb(72, Argb.SlateGray), 2)
    painter.fillRoundRect(headerRect, 18, 18, Color.fromArgb(22, Argb.MidnightBlue))
    painter.fillRoundRect(previewRect, 14, 14, Color.fromArgb(255, 239, 242, 247))

    painter.drawString(rect.x + 14, rect.y + 11, card.title, g_LabelFont, Argb.DarkSlateBlue)
    drawWrappedText(painter, detailsRect, card.details, g_HelpFont, Argb.DimGray)

    painter.pushClippingSurfaceRect(painter.transform().transformBounds(previewRect))
    painter.drawTexture(fitTextureRect(previewRect, card.texture), card.texture)
    painter.popClippingRect()
}

func navigationRect(index: s32)->Math.Rectangle
{
    let right = W - 28.0
    let width = NavigationWidth * 2 + NavigationGap
    return {right - width + index * (NavigationWidth + NavigationGap), H - 36, NavigationWidth, 28}
}

func drawFooter(painter: *Pixel.Painter)
{
    painter.drawString(28, H - 30, Format.toString("Page % of %", g_Page + 1, PageCount), g_HelpFont, Argb.DimGray)
    const Labels = ["Previous · F2", "Next · F1"]
    for label, index in Labels
    {
        let rect = navigationRect(cast(s32, index))
        painter.fillRoundRect(rect, 6, 6, Argb.White)
        painter.drawRoundRect(rect, 6, 6, Color.fromArgb(72, Argb.SlateGray), 1)
        painter.drawStringCenter(rect.horzCenter(), rect.vertCenter(), label, g_HelpFont, Argb.DarkSlateGray)
    }
}

func drawScene(painter: *Pixel.Painter)
{
    painter.setColorMaskFull()
    painter.clear(Color.fromArgb(255, 245, 246, 249))
    painter.setColorMaskColor()
    painter.setParams(.Antialiased)
    let page = PageLabels[g_Page]
    painter.drawString(28, 22, page.title, g_TitleFont, Argb.MidnightBlue)
    drawWrappedText(painter, {30, 64, W - 60, 42}, page.description, g_HelpFont, Argb.DimGray)

    for i in CardsPerPage
    {
        drawCard(painter, getCardRect(i), g_Cards[g_Page][i])
    }

    drawFooter(painter)
}

func sceneLayout()->SceneLayout
{
    let scale = g_Painter.contentScale()
    return computeSceneLayout(cast(s32, Math.round(g_WindowRenderer.width / scale)),
                              cast(s32, Math.round(g_WindowRenderer.height / scale)))
}

func display()->bool fail
{
    if not (try g_WindowRenderer.begin())
    {
        return true
    }

    defer g_WindowRenderer.end()
    let layout = sceneLayout()
    g_Painter.begin()
    g_Painter.pushClippingSurfaceRect(layout.rect)
    g_Painter.pushTransform()
    g_Painter.scaleTransform(layout.scale)
    g_Painter.translateTransform(layout.rect.x, layout.rect.y)
    drawScene(ref g_Painter)
    g_Painter.popTransform()
    g_Painter.popClippingRect()
    g_Painter.end()
    try g_Painter.render()
    return try g_WindowRenderer.present()
}

func onResize(window: *Env.Window, width, height: s32)
{
    g_WindowRenderer.width  = width
    g_WindowRenderer.height = height
    g_Painter.setContentScale(window.dpiScale())
    g_NeedsPaint = true
}

func onPaint(_: *Env.Window)
{
    g_NeedsPaint = true
}

func changePage(step: s32)
{
    g_Page       = (g_Page + step + PageCount) % PageCount
    g_NeedsPaint = true
}

func onPointer(_: *Env.Window, event: Env.WindowPointerEvent)
{
    if event.kind != .ButtonUp or event.button != .Left
    {
        return
    }

    let scale  = g_Painter.contentScale()
    let layout = sceneLayout()
    let x      = (event.x / scale - layout.rect.x) / layout.scale
    let y      = (event.y / scale - layout.rect.y) / layout.scale
    if navigationRect(0).contains(x, y)
    {
        changePage(-1)
    }
    else if navigationRect(1).contains(x, y)
    {
        changePage(1)
    }
}

func updateShortcuts()
{
    g_Keyboard.update()
    if g_Keyboard.isKeyJustPressed(.F1)
    {
        changePage(1)
    }
    else if g_Keyboard.isKeyJustPressed(.F2)
    {
        changePage(-1)
    }
}

#main
{
    g_Window = try Env.createWindow({identifier: "pixel7",
                                     title: "Pixel image codec showcase",
                                     width: W,
                                     height: H,
                                     flags: .Minimizable})
    defer catch g_Window.close()
    try g_Window.setClientSize(W, H)
    try g_WindowRenderer.open(ref g_Window)
    defer g_WindowRenderer.close()
    g_Render  = g_WindowRenderer.renderer()
    g_Painter = Pixel.Painter.create(g_Render)

    Swag.startWorkers()
    try loadFonts()
    try buildPages()

    g_Window.callbacks.onResize  = ref onResize
    g_Window.callbacks.onPointer = ref onPointer
    g_Window.callbacks.onPaint   = ref onPaint
    try g_Window.show()

    let smoke = Env.isSmokeRun()
    var loop: Env.WindowLoop
    if smoke
    {
        loop.smokeFrames = PageCount
    }

    while loop.next()
    {
        updateShortcuts()
        if g_NeedsPaint
        {
            g_NeedsPaint = not (try display())
        }

        if smoke and not g_NeedsPaint and g_Page + 1 < PageCount
        {
            changePage(1)
        }
        else if not smoke
        {
            Threading.Thread.sleep(Time.Duration.fromMilliseconds(8))
        }
    }
}
