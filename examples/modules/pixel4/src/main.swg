using Core, Pixel

const NavigationWidth = 112.0
const NavigationGap   = 8.0

const W                    = 980
const H                    = 732
const MaxPages             = 13
const PanelHeaderHeight    = 76.0
const PreviewCaptionGap    = 8.0
const PreviewCaptionHeight = 36.0

var g_Window:      Env.Window
var g_WindowRenderer: PixelExample.WindowRenderer
late var g_Render: Pixel.IRenderer
var g_Painter:     Pixel.Painter
var g_Keyboard:    Input.Keyboard

late var g_TypeFace:     *const Pixel.TypeFace
late var g_TitleFont:    *Pixel.Font
late var g_OutlineFont:  *Pixel.Font
late var g_SubTitleFont: *Pixel.Font
late var g_LabelFont:    *Pixel.Font
late var g_HelpFont:     *Pixel.Font
var g_FillTexture:       Texture
var g_TileTexture:       Texture
var g_OutlineText:       LinePathList

var g_NeedsPaint = true
var g_Page: s32

func loadFonts() fail
{
    g_TypeFace     = try TypeFace.create("Inter Regular", #include("../../../../std/modules/gui/src/theme/inter-regular.ttf"))
    g_TitleFont    = g_Render.fontCache().createFont(g_TypeFace, 34)
    g_OutlineFont  = g_Render.fontCache().createFont(g_TypeFace, 84)
    g_SubTitleFont = g_Render.fontCache().createFont(g_TypeFace, 18)
    g_LabelFont    = g_Render.fontCache().createFont(g_TypeFace, 16)
    g_HelpFont     = g_Render.fontCache().createFont(g_TypeFace, 14)
}

func buildFillBrushImage()->Image
{
    var img = Image.create(96, 96, .RGBA8)
    for y in img.height
    {
        var pix = img.pixels.storage() + y * img.rowStride
        for x in img.width
        {
            if ((x / 12 + y / 12) & 1) == 0
            {
                pix[0] = 255
                pix[1] = 182
                pix[2] = 76
                pix[3] = 255
            }
            else
            {
                pix[0] = 34
                pix[1] = 122
                pix[2] = 255
                pix[3] = 255
            }

            if (x - y + img.width * 2) % 24 < 4
            {
                pix[0] = 255
                pix[1] = 248
                pix[2] = 228
            }

            pix += img.bytesPerPixel
        }
    }

    return img
}

func buildTileBrushImage()->Image
{
    var img = Image.create(48, 48, .RGBA8)
    for y in img.height
    {
        var pix = img.pixels.storage() + y * img.rowStride
        for x in img.width
        {
            if ((x / 8 + y / 8) & 1) == 0
            {
                pix[0] = 252
                pix[1] = 238
                pix[2] = 193
                pix[3] = 255
            }
            else
            {
                pix[0] = 120
                pix[1] = 64
                pix[2] = 40
                pix[3] = 255
            }

            if x % 8 == 0 or y % 8 == 0
            {
                pix[0] = 26
                pix[1] = 26
                pix[2] = 26
            }

            pix += img.bytesPerPixel
        }
    }

    return img
}

func loadBrushTextures()
{
    // Keep the showcase self-contained by generating brush textures on the fly.
    g_FillTexture = g_Render.addImage(buildFillBrushImage())
    g_TileTexture = g_Render.addImage(buildTileBrushImage())
}

func loadTextShowcase()
{
    g_OutlineText = expect g_TypeFace.buildStringOutline("PIXEL", 84)
}

func insetRect(rect: Math.Rectangle, left, top, right, bottom: f32)->Math.Rectangle
{
    var result = rect
    result.x      += left
    result.y      += top
    result.width  -= left + right
    result.height -= top + bottom
    return result
}

func changePage(step: s32)
{
    g_Page       = (g_Page + step + MaxPages) % MaxPages
    g_NeedsPaint = true
}

func isAnchorCap(cap: LineCapStyle)->bool
{
    return cap == .ArrowAnchor or
           cap == .ArrowAnchor2 or
           cap == .SquareAnchor or
           cap == .RoundAnchor
}

func drawPageHeader(painter: *Pixel.Painter, title, subtitle: string)
{
    painter.drawString(28, 22, title, g_TitleFont, Argb.MidnightBlue)
    drawWrappedText(painter, {30, 62, W - 60, 38}, subtitle, g_SubTitleFont, Argb.DimGray)
}

func navigationRect(index: s32)->Math.Rectangle
{
    let right = W - 28.0
    let width = NavigationWidth * 2 + NavigationGap
    return {right - width + index * (NavigationWidth + NavigationGap), H - 36, NavigationWidth, 28}
}

func drawFooter(painter: *Pixel.Painter)
{
    painter.drawString(28, H - 30, Format.toString("Page % of %", g_Page + 1, MaxPages), g_HelpFont, Argb.DimGray)
    const Labels = ["Previous · F2", "Next · F1"]
    for label, index in Labels
    {
        let rect = navigationRect(cast(s32, index))
        painter.fillRoundRect(rect, 6, 6, Argb.White)
        painter.drawRoundRect(rect, 6, 6, Color.fromArgb(72, Argb.SlateGray), 1)
        painter.drawStringCenter(rect.horzCenter(), rect.vertCenter(), label, g_HelpFont, Argb.DarkSlateGray)
    }
}

func drawPanel(painter: *Pixel.Painter, rect: Math.Rectangle, title, subtitle: string)->Math.Rectangle
{
    painter.fillRoundRect(rect.x, rect.y, rect.width, rect.height, 18, 18, Argb.White)
    painter.drawRoundRect(rect.x, rect.y, rect.width, rect.height, 18, 18, Color.fromArgb(96, Argb.SlateGray), 2)
    painter.drawString(rect.x + 18, rect.y + 12, title, g_SubTitleFont, Argb.DarkSlateBlue)
    drawWrappedText(painter,
                    Math.Rectangle{rect.x + 18, rect.y + 36, rect.width - 36, PanelHeaderHeight - 40},
                    subtitle,
                    g_HelpFont,
                    Argb.Gray)
    return insetRect(rect, 18, PanelHeaderHeight, 18, 18)
}

func drawWrappedText(painter: *Pixel.Painter,
                     rect: Math.Rectangle,
                     text: string,
                     font: *Pixel.Font,
                     color: Color)
{
    var richText: RichString = text
    var format:   RichStringFormat
    format.font.regular = font
    format.palette[0]   = color
    format.lineGap      = 0
    format.flags        = .WordWrap | .Clip
    painter.drawRichString(rect, ref richText, format)
}

func drawPreviewCaption(painter: *Pixel.Painter, preview: Math.Rectangle, text: string)
{
    let caption = Math.Rectangle{preview.x, preview.bottom() + PreviewCaptionGap, preview.width, PreviewCaptionHeight}
    drawWrappedText(painter, caption, text, g_HelpFont, Argb.DimGray)
}

func drawClosedOutline(painter: *Pixel.Painter, points: [..] const Math.Vector2, pen: Pen)
{
    if points.count < 2
    {
        return
    }

    var path: LinePath
    path.start(points[0].x, points[0].y)
    for pt, index in points where index
    {
        path.lineTo(pt.x, pt.y)
    }

    path.close()
    painter.drawPath(ref path, pen)
}

func makeStarPolygon(cx, cy, outer, inner: f32, branches: s32)->Array!{Math.Vector2}
{
    var result: #returntype
    let total = branches * 2
    for i in total
    {
        var radius = inner
        if (i & 1) == 0
        {
            radius = outer
        }

        let angle = -Math.ConstF32.Pi * 0.5 + cast(f32, i) * (Math.ConstF32.TwoPi / cast(f32, total))
        result.add(Math.Vector2{cx + Math.cos(angle) * radius, cy + Math.sin(angle) * radius})
    }

    return result
}

func makeHexPolygon(cx, cy, radius: f32)->Array!{Math.Vector2}
{
    var result: #returntype
    for i in 6
    {
        let angle = Math.ConstF32.Pi / 6 + cast(f32, i) * (Math.ConstF32.TwoPi / 6)
        result.add(Math.Vector2{cx + Math.cos(angle) * radius, cy + Math.sin(angle) * radius})
    }

    return result
}

func makeArrowPolygon(rect: Math.Rectangle)->Array!{Math.Vector2}
{
    var result: #returntype
    let left   = rect.x + 22
    let top    = rect.y + 26
    let right  = rect.right() - 26
    let bottom = rect.bottom() - 24
    let midY   = rect.vertCenter()
    let stemX  = left + rect.width * 0.42

    result.add(Math.Vector2{left, midY - 34})
    result.add(Math.Vector2{stemX, midY - 34})
    result.add(Math.Vector2{stemX, top})
    result.add(Math.Vector2{right, midY})
    result.add(Math.Vector2{stemX, bottom})
    result.add(Math.Vector2{stemX, midY + 34})
    result.add(Math.Vector2{left, midY + 34})
    result.add(Math.Vector2{left + 28, midY})
    return result
}

func makeTransparencyPath(rect: Math.Rectangle, variant: s32)->LinePath
{
    var path: #returntype
    let left  = rect.x
    let top   = rect.y
    let right = rect.right()
    let bot   = rect.bottom()

    switch variant
    {
    case 0:
        path.start(left + 34, bot - 74)
        path.lineTo(left + rect.width * 0.20, top + 38)
        path.lineTo(left + rect.width * 0.44, bot - 28)
        path.lineTo(left + rect.width * 0.68, top + 54)
        path.lineTo(right - 36, top + rect.height * 0.45)

    case 1:
        path.start(left + 90, top + 52)
        path.lineTo(left + rect.width * 0.32, bot - 52)
        path.lineTo(left + rect.width * 0.54, top + 92)
        path.lineTo(left + rect.width * 0.76, bot - 70)
        path.lineTo(right - 86, top + 58)

    case 2:
        path.start(left + 48, top + rect.height * 0.48)
        path.lineTo(left + rect.width * 0.24, top + 26)
        path.lineTo(left + rect.width * 0.48, bot - 16)
        path.lineTo(left + rect.width * 0.74, top + 84)
        path.lineTo(right - 44, bot - 86)
    }

    return path
}

func makeBlobPath(rect: Math.Rectangle)->LinePath
{
    var path: #returntype
    let left   = rect.x
    let top    = rect.y
    let width  = rect.width
    let height = rect.height

    path.start(left + width * 0.311, top + height * 0.464)
    path.bezierTo(left + width * 0.450,
                  top + height * 0.100,
                  left + width * 0.320,
                  top + height * 0.180,
                  left + width * 0.385,
                  top + height * 0.057)
    path.bezierTo(left + width * 0.676,
                  top + height * 0.446,
                  left + width * 0.534,
                  top + height * 0.162,
                  left + width * 0.671,
                  top + height * 0.218)
    path.bezierTo(left + width * 0.545,
                  top + height * 0.933,
                  left + width * 0.689,
                  top + height * 0.680,
                  left + width * 0.624,
                  top + height * 0.995)
    path.bezierTo(left + width * 0.311,
                  top + height * 0.464,
                  left + width * 0.468,
                  top + height * 0.971,
                  left + width * 0.320,
                  top + height * 0.810)
    path.close()
    return path
}

func drawScene(painter: *Pixel.Painter)
{
    // Artistic blending reads destination alpha. Establish an opaque backdrop before
    // returning to the usual RGB-only window mask used by the showcase.
    painter.setColorMaskFull()
    painter.clear(Argb.WhiteSmoke)
    painter.setColorMaskColor()
    painter.setParams(.Antialiased)

    switch g_Page
    {
    case 0:  drawCapsPage(painter)
    case 1:  drawJoinsPage(painter)
    case 2:  drawTransparencyPage(painter)
    case 3:  drawPolygonsPage(painter)
    case 4:  drawBrushesPage(painter)
    case 5:  drawGradientsPage(painter)
    case 6:  drawTextPage(painter)
    case 7:  drawCompositingPage(painter)
    case 8:  drawContrastBlendModesPage(painter)
    case 9:  drawComponentBlendModesPage(painter)
    case 10: drawRenderTargetPage(painter)
    case 11: drawTextEffectsPage(painter)
    case 12: drawLayerPipelinePage(painter)
    default: unreachable
    }

    drawFooter(painter)
}

func display()->bool fail
{
    if not (try g_WindowRenderer.begin())
    {
        return true
    }

    defer g_WindowRenderer.end()
    g_Painter.begin()
    drawScene(ref g_Painter)
    g_Painter.end()
    try g_Painter.render()
    return try g_WindowRenderer.present()
}

func onResize(window: *Env.Window, width, height: s32)
{
    // The client size is physical device pixels; the scene keeps drawing in logical
    // W x H units, so the painter maps them to device pixels on scaled displays.
    g_WindowRenderer.width  = width
    g_WindowRenderer.height = height
    g_Painter.setContentScale(window.dpiScale())
    g_NeedsPaint = true
}

func onPaint(_: *Env.Window)
{
    g_NeedsPaint = true
}

func onPointer(_: *Env.Window, event: Env.WindowPointerEvent)
{
    if event.kind != .ButtonUp or event.button != .Left
    {
        return
    }

    let scale = g_Painter.contentScale()
    let x     = event.x / scale
    let y     = event.y / scale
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
    g_Window = try Env.createWindow({identifier: "pixel4",
                                     title: "Pixel path and brush drawing showcase",
                                     width: W,
                                     height: H,
                                     flags: .Minimizable})
    defer catch g_Window.close()
    try g_Window.setClientSize(W, H)
    try g_WindowRenderer.open(ref g_Window)
    defer g_WindowRenderer.close()
    g_Render  = g_WindowRenderer.renderer()
    g_Painter = Pixel.Painter.create(g_Render)

    try loadFonts()
    loadBrushTextures()
    loadTextShowcase()

    g_Window.callbacks.onResize  = ref onResize
    g_Window.callbacks.onPointer = ref onPointer
    g_Window.callbacks.onPaint   = ref onPaint
    try g_Window.show()

    let smoke = Env.isSmokeRun()
    var loop: Env.WindowLoop
    if smoke
    {
        loop.smokeFrames = MaxPages
    }

    while loop.next()
    {
        updateShortcuts()
        if g_NeedsPaint
        {
            g_NeedsPaint = not (try display())
        }

        if smoke and not g_NeedsPaint and g_Page + 1 < MaxPages
        {
            changePage(1)
        }
        else if not smoke
        {
            Threading.Thread.sleep(Time.Duration.fromMilliseconds(8))
        }
    }
}
