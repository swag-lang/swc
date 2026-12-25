using Core, Pixel

const W              = 1320
const H              = 900
const TestFrames     = 4
const Margin         = 28.0
const CardBackground = Argb.White

struct FormulaExample
{
    title:  string
    source: string
    accent: Argb
}

const Examples = [
    FormulaExample{"Quadratic formula", #raw "x = \frac{-b \pm \sqrt{b^2 - 4ac}}{2a}", .RoyalBlue},
    FormulaExample{"Gaussian integral", #raw "\int_{0}^{\infty} e^{-x^2}\,dx = \frac{\sqrt{\pi}}{2}", .MediumVioletRed},
    FormulaExample{"Finite series with limits", #raw "\sum_{k=1}^{n} k^3 = \left(\frac{n(n+1)}{2}\right)^2", .DarkOrange},
    FormulaExample{"Matrix notation", #raw "A = \begin{pmatrix}a&b\\c&d\end{pmatrix},\quad \det A = ad-bc", .SeaGreen},
    FormulaExample{"Piecewise function", #raw "f(x) = \begin{cases}x^2&x\ge0\\-x&x<0\end{cases}", .SlateBlue},
    FormulaExample{"Nested layout and accents", #raw "\vec{v}_{i+1} = \frac{\hat{u}+\sqrt[3]{1+\alpha_i^2}}{1+\lVert u\rVert}", .Crimson}]

const Subtitle = """
    Reusable LaTeX parsing, TeX atom spacing, scalable scripts, fractions, radicals, \
    limits, delimiters and matrices.
    """

struct SceneLayout
{
    scale: f32
    rect:  Math.Rectangle
}

struct FormulaPreview
{
    expression: MathExpression
    titleColor: Color
}

var g_Window:      Env.Window
var g_Renderer:    Pixel.RenderOgl
late var g_Render: Pixel.IRenderer
var g_Painter:     Pixel.Painter
var g_RC:          Pixel.RenderContext
var g_NeedsPaint = true

late var g_TitleFont:    *Pixel.Font
late var g_SubtitleFont: *Pixel.Font
late var g_LabelFont:    *Pixel.Font
late var g_SourceFont:   *Pixel.Font
late var g_MathFont:     *Pixel.Font
var g_Formulas:          [Examples.count] FormulaPreview

func initContent() fail
{
    let regular = try TypeFace.create("Inter Regular", #include("../../../../std/modules/gui/src/theme/inter-regular.ttf"))
    let bold    = try TypeFace.create("Inter Bold", #include("../../../../std/modules/gui/src/theme/inter-bold.ttf"))
    g_TitleFont    = g_Renderer.fonts.createFont(bold, 32, .Auto)
    g_SubtitleFont = g_Renderer.fonts.createFont(regular, 15, .Auto)
    g_LabelFont    = g_Renderer.fonts.createFont(bold, 15, .Auto)
    g_SourceFont   = g_Renderer.fonts.createFont(regular, 12, .Auto)
    g_MathFont     = g_Renderer.fonts.createFont(regular, 34, .Auto)

    for example, index in Examples
    {
        let titleColor = Color.fromArgb(example.accent).ensuredContrast(Color.fromArgb(CardBackground))
        g_Formulas[index] = {try MathExpression.parse(example.source), titleColor}
    }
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

func drawCard(painter: *Pixel.Painter, rect: Math.Rectangle, index: u64)
{
    let example = Examples[index]
    let formula = ref g_Formulas[index]
    let accent  = Color.fromArgb(example.accent)
    painter.fillRoundRect(rect, 12, 12, CardBackground)
    painter.drawRoundRect(rect, 12, 12, Color.fromArgb(38, Argb.SlateGray), 1)
    painter.fillRoundRect(Math.Rectangle{rect.x, rect.y, 6, rect.height}, 3, 3, accent)

    painter.drawString(rect.x + 22, rect.y + 16, example.title, g_LabelFont, formula.titleColor)
    painter.drawString(rect.x + 22, rect.bottom() - 31, example.source, g_SourceFont, Argb.DimGray)

    let formulaArea = Math.Rectangle{rect.x + 22, rect.y + 48, rect.width - 44, rect.height - 91}
    let metrics     = formula.expression.measure(g_MathFont)
    var zoom        = 1.0_f32
    if metrics.width > formulaArea.width
    {
        zoom = formulaArea.width / metrics.width
    }

    painter.pushTransform()
    painter.translateTransform(formulaArea.horzCenter(), formulaArea.vertCenter())
    painter.scaleTransform(zoom)
    painter.drawMathCenter(0, 0, ref formula.expression, g_MathFont, Argb.MidnightBlue)
    painter.popTransform()
}

func drawScene(painter: *Pixel.Painter)
{
    painter.setColorMaskFull()
    painter.clear(Color.fromArgb(255, 241, 244, 249))
    painter.setColorMaskColor()
    painter.setParams(.Antialiased)

    painter.drawString(Margin, 24, "Pixel mathematical typesetting", g_TitleFont, Argb.MidnightBlue)
    painter.drawString(Margin + 2, 67, Subtitle, g_SubtitleFont, Argb.DimGray)

    const Columns = 2
    const Rows    = (Examples.count + Columns - 1) / Columns
    let top   = 104.0
    let gap   = 18.0
    let cardW = (cast(f32, W) - Margin * 2 - gap * (Columns - 1)) / Columns
    let cardH = (cast(f32, H) - top - Margin - gap * (Rows - 1)) / Rows
    for idx in Examples.count
    {
        let column = cast(f32, idx % Columns)
        let row    = cast(f32, idx / Columns)
        let rect   = Math.Rectangle{
            Margin + column * (cardW + gap),
            top + row * (cardH + gap),
            cardW,
            cardH}
        drawCard(painter, rect, idx)
    }
}

func display() fail
{
    // The render context is physical device pixels; the fit is computed in logical
    // units, and the painter maps them to device pixels on scaled displays.
    let scale  = g_Painter.contentScale()
    let layout = computeSceneLayout(cast(s32, Math.round(g_RC.width / scale)),
                                    cast(s32, Math.round(g_RC.height / scale)))
    g_Render.begin(g_RC)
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
    g_Render.end()
}

func onResize(window: *Env.Window, width, height: s32)
{
    g_RC.width  = width
    g_RC.height = height
    g_Painter.setContentScale(window.dpiScale())
    g_NeedsPaint = true
}

func onPaint(_: *Env.Window)
{
    g_NeedsPaint = true
}

#main
{
    g_Window = try Env.createWindow({identifier: "pixel8",
                                     title: "Pixel mathematical typesetting",
                                     width: W,
                                     height: H,
                                     flags: .Minimizable})
    defer catch g_Window.close()
    try g_Window.setClientSize(W, H)
    g_Render  = ref g_Renderer
    g_Painter = Pixel.Painter.create(g_Render)
    g_RC      = try g_Render.createContext(g_Window.nativeRenderHandle(), W, H)
    defer g_Render.deleteContext(ref g_RC)
    g_Render.setCurrentContext(g_RC)
    g_Render.init()

    // RenderOgl.init clears the shared font caches, so fonts and formula layout are
    // initialized only after the renderer.
    try initContent()
    g_Window.callbacks.onResize = ref onResize
    g_Window.callbacks.onPaint  = ref onPaint
    try g_Window.show()

    let smoke = Env.isSmokeRun()
    var loop: Env.WindowLoop
    if smoke
    {
        loop.smokeFrames = TestFrames
    }

    while loop.next()
    {
        if g_NeedsPaint or smoke
        {
            g_NeedsPaint = false
            try display()
        }
        else
        {
            Threading.Thread.sleep(Time.Duration.fromMilliseconds(8))
        }
    }
}
