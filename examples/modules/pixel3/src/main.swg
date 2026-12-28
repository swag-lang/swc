using Core, Pixel

const W = 1080
const H = 560

// Same text rendered with the three techniques, at many sizes (small sizes first).
const Sizes  = [8, 9, 10, 11, 12, 13, 14, 16, 18, 22, 28, 36]
const Sample = "Hamburg agQ 012"

const ColPx           = 28
const ColBitmap       = 112
const TextColumnWidth = (W - ColPx - ColBitmap) / 3
const ColMsdf         = ColBitmap + TextColumnWidth
const ColAuto         = ColMsdf + TextColumnWidth

struct SceneLayout
{
    scale: f32
    rect:  Math.Rectangle
}

var g_Window:      Env.Window
var g_WindowRenderer: PixelExample.WindowRenderer
late var g_Render: Pixel.IRenderer
var g_Painter:     Pixel.Painter
var g_NeedsPaint = true

late var g_TypeFace:   *const Pixel.TypeFace
late var g_HeaderFont: *Pixel.Font
late var g_TitleFont:  *Pixel.Font

func loadFonts() fail
{
    g_TypeFace   = try TypeFace.create("Inter Regular", #include("../../../../std/modules/gui/src/theme/inter-regular.ttf"))
    g_HeaderFont = g_Render.fontCache().createFont(g_TypeFace, 15)
    g_TitleFont  = g_Render.fontCache().createFont(g_TypeFace, 30)
}

// The three fonts for a given size (all cached after the first call).
func fontsFor(size: u32)->struct { bmp, msdf, auto: *Pixel.Font }
{
    var result: #returntype
    result.bmp  = g_Render.fontCache().createFont(g_TypeFace, size, .Bitmap)
    result.msdf = g_Render.fontCache().createFont(g_TypeFace, size, .Msdf)
    result.auto = g_Render.fontCache().createFont(g_TypeFace, size, .Auto)
    return result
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

func drawScene(painter: *Pixel.Painter, layout: SceneLayout)
{
    painter.setColorMaskFull()
    painter.clear(Argb.White)
    painter.setColorMaskColor()
    painter.setParams(.Antialiased)

    painter.pushClippingSurfaceRect(layout.rect)
    painter.pushTransform()
    painter.scaleTransform(layout.scale)
    painter.translateTransform(layout.rect.x, layout.rect.y)

    painter.drawString(ColPx, 22, "Text rendering", g_TitleFont, Argb.MidnightBlue)
    painter.drawString(ColPx, 62, "Compare bitmap, distance-field and automatic rendering at each size.", g_HeaderFont, Argb.DimGray)
    painter.drawString(ColPx, 103, "Size (px)", g_HeaderFont, Argb.DimGray)
    painter.drawString(ColBitmap, 103, "Bitmap", g_HeaderFont, Argb.MidnightBlue)
    painter.drawString(ColMsdf, 103, "MSDF", g_HeaderFont, Argb.MidnightBlue)
    painter.drawString(ColAuto, 103, "Auto", g_HeaderFont, Argb.MidnightBlue)
    painter.fillRect(ColPx, 126, W - 2 * ColPx, 1, Argb.Gainsboro)

    var y = 138.0
    for size in Sizes
    {
        let usize = cast(u32, size)
        let fonts = fontsFor(usize)

        painter.drawString(ColPx, y, Format.toString("%", size), g_HeaderFont, Argb.DimGray)
        painter.drawString(ColBitmap, y, Sample, fonts.bmp, Argb.Black)
        painter.drawString(ColMsdf, y, Sample, fonts.msdf, Argb.Black)
        painter.drawString(ColAuto, y, Sample, fonts.auto, Argb.Black)

        y += Math.max(cast(f32, size) + 11, 24.0)
    }

    painter.popTransform()
    painter.popClippingRect()
}

func display()->bool fail
{
    if not (try g_WindowRenderer.begin())
    {
        return true
    }

    defer g_WindowRenderer.end()
    // The render context is physical device pixels; the fit is computed in logical
    // units, and the painter maps them to device pixels on scaled displays.
    let scale         = g_Painter.contentScale()
    let logicalWidth  = cast(s32, Math.round(g_WindowRenderer.width / scale))
    let logicalHeight = cast(s32, Math.round(g_WindowRenderer.height / scale))
    let layout        = computeSceneLayout(logicalWidth, logicalHeight)
    g_Painter.begin()
    drawScene(ref g_Painter, layout)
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

#main
{
    g_Window = try Env.createWindow({
        identifier: "pixel3",
        title: "Pixel font rendering: Bitmap vs MSDF vs Auto",
        width: W,
        height: H})
    defer catch g_Window.close()
    try g_Window.setClientSize(W, H)
    try g_WindowRenderer.open(ref g_Window)
    defer g_WindowRenderer.close()
    g_Render  = g_WindowRenderer.renderer()
    g_Painter = Pixel.Painter.create(g_Render)

    try loadFonts()

    g_Window.callbacks.onResize = ref onResize
    g_Window.callbacks.onPaint  = ref onPaint

    try g_Window.show()

    let smoke = Env.isSmokeRun()
    var loop: Env.WindowLoop
    while loop.next()
    {
        if g_NeedsPaint or smoke
        {
            g_NeedsPaint = not (try display())
        }
        else
        {
            Threading.Thread.sleep(Time.Duration.fromMilliseconds(8))
        }
    }
}
