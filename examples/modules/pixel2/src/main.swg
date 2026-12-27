using Core, Pixel, TrueType

const W = 800
const H = 388

var g_Window:      Env.Window
var g_WindowRenderer: PixelExample.WindowRenderer
late var g_Render: Pixel.IRenderer
var g_Painter:     Pixel.Painter
var g_NeedsPaint = true

late var g_TitleFont: *Pixel.Font
late var g_BodyFont:  *Pixel.Font
late var g_InfoFont:  *Pixel.Font
var g_FontInfo:       String

func loadFonts() fail
{
    const Bytes = #include("../../../../std/modules/gui/src/theme/inter-regular.ttf")
    let face = try Face.load(Bytes)
    defer face.destroy()

    g_FontInfo = Format.toString("% %  /  % glyphs  /  % bytes",
                                 face.familyName,
                                 face.styleName,
                                 face.glyphCount,
                                 Bytes.count)

    let typeface = try TypeFace.create("Inter Regular", Bytes)
    g_TitleFont = g_Render.fontCache().createFont(typeface, 54)
    g_BodyFont  = g_Render.fontCache().createFont(typeface, 34)
    g_InfoFont  = g_Render.fontCache().createFont(typeface, 18)
}

func drawScene(painter: *Pixel.Painter)
{
    painter.setColorMaskFull()
    painter.clear(Argb.WhiteSmoke)
    painter.setColorMaskColor()
    painter.setParams(.Antialiased)

    painter.fillRoundRect(36, 36, W - 72, H - 72, 18, 18, Argb.MidnightBlue)
    painter.drawString(64, 60, "TrueType text", g_TitleFont, Argb.White)
    painter.drawString(64, 154, "Sphinx of black quartz, judge my vow.", g_BodyFont, Argb.LightCyan)

    painter.fillRect(64, 223, W - 128, 1, Argb.SlateBlue)
    painter.drawString(64, 246, "Bundled theme font  /  Inter Regular", g_InfoFont, Argb.LightSteelBlue)
    painter.drawString(64, 276, g_FontInfo, g_InfoFont, Argb.PaleGoldenrod)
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

#main
{
    g_Window = try Env.createWindow({
        identifier: "pixel2",
        title: "Pixel TrueType example",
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
