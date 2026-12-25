using Swag, Core

// Subpaths can be almost points in the source and still have visible round caps.
#test
{
    const Source = #raw """
        <svg width="32" height="32">
          <g transform="scale(72)" fill="none" stroke="black" stroke-width="0.01" stroke-linecap="round">
            <path d="M0.1 0.1 L0.100272 0.1"/>
            <path d="M0.2 0.1 L0.200272 0.1 M0.2 0.2 L0.200272 0.2"/>
          </g>
        </svg>
        """
    let drawing = expect Svg.Drawing.parse(Source, {preferScanFills: true})
    let image   = drawing.rasterizeRegion(0, 0, 192, 192, 6)
    Swag.require(image.pixelColor(43, 43).a == 255)
    Swag.require(image.pixelColor(86, 43).a == 255)
    Swag.require(image.pixelColor(86, 86).a == 255)
}

// Regions use the same device-pixel grid as the complete drawing.
#test
{
    const Source = #raw """
        <svg viewBox="10 -20 192 96">
          <path fill="#202020" fill-rule="evenodd"
                d="M12 -18H198V74H12Z M72 -8Q124 20 72 62Z"/>
        </svg>
        """
    let drawing = expect Svg.Drawing.parse(Source, {preferScanFills: true})
    let whole   = drawing.rasterize(384, 192, 1)
    for offset in [99_s32, 161]
    {
        let region = drawing.rasterizeRegion(offset, 13, 62, 140, 2)
        Swag.require(region.isValid())
        for y in 140_s32
        {
            for x in 62_s32
            {
                Swag.require(region.pixelColor(x, y) == whole.pixelColor(x + offset, y + 13))
            }
        }
    }

    let detail = drawing.rasterizeRegion(3776, 480, 128, 48, 64)
    Swag.require(detail.isValid() and detail.pixelColor(64, 24).a == 255)
    Swag.require(not drawing.rasterizeRegion(0, 0, 0, 48, 64).isValid())
}

// A cancelled regional render returns no pixels and the drawing remains reusable.
#test
{
    if Swag.jit()
    {
        return
    }

    const Source = #raw """
        <svg viewBox="0 0 32 32">
          <path d="M4 16h24" fill="none" stroke="black" stroke-width="4"/>
        </svg>
        """
    var drawing = expect Svg.Drawing.parse(Source, {preferScanFills: true})
    var started: Sync.Event
    started.init()

    // A thread of its own, so that no worker count can make the submission run here and wait for itself. The task
    // comes first, to outlive the thread that runs it.
    var task:   Swag.Task!{bool}
    var worker: Swag.Executor
    worker.start()
    task.submit(func|ref drawing, ref started|()->bool
    {
        started.signal()
        while not Swag.isCancelled()
        {
            Threading.Thread.sleep(1_ms)
        }

        let scaled = drawing.rasterizeRegion(0, 0, 32, 32, 1)
        let fitted = drawing.rasterizeRegion(0, 0, 32, 32, Math.Vector2{32, 32})
        return not scaled.isValid() and not fitted.isValid()
    },
                executor: ref worker)

    started.wait()
    task.cancel()
    Swag.require(expect task.take())
    let restored = drawing.rasterizeRegion(0, 0, 32, 32, 1)
    Swag.require(restored.pixelColor(16, 16).a == 255)
}

// A document holding one of everything the painter treats differently: filled and stroked
// shapes, a gradient, a dash pattern, round and miter joins, a clip path, a rotated text
// block, and a group transform. Its elements are spread over a tall view box so a viewport
// only ever holds a few of them.
private const ViewportSource = #raw """
<svg viewBox="0 0 200 900">
  <defs>
    <linearGradient id="g" x1="0" x2="1">
      <stop offset="0" stop-color="#204080"/>
      <stop offset="1" stop-color="#c04020"/>
    </linearGradient>
    <clipPath id="c"><rect x="10" y="120" width="120" height="80"/></clipPath>
  </defs>
  <rect x="0" y="0" width="200" height="900" fill="#f0ece4"/>
  <circle cx="60" cy="60" r="40" fill="url(#g)" stroke="#101010" stroke-width="4"/>
  <rect x="10" y="120" width="180" height="120" fill="#3080c0" clip-path="url(#c)"/>
  <path d="M10 280 L60 320 L110 270 L160 330" fill="none" stroke="#802040" stroke-width="9" stroke-linejoin="round" stroke-linecap="round"/>
  <path d="M10 380 L60 420 L110 370 L160 430" fill="none" stroke="#206040" stroke-width="9" stroke-linejoin="miter"/>
  <path d="M10 470 C60 430 140 530 190 480" fill="none" stroke="#404040" stroke-width="3" stroke-dasharray="12 6"/>
  <g transform="translate(20,560) rotate(12)">
    <text x="0" y="0" font-size="22" fill="#202020" font-family="Georgia, serif">Viewport</text>
    <text x="0" y="34" font-size="14" fill="#606060">second run</text>
  </g>
  <g transform="translate(0,660) scale(0.8)">
    <ellipse cx="120" cy="80" rx="90" ry="50" fill="#e0b040" stroke="#403010" stroke-width="6"/>
  </g>
  <text x="100" y="860" text-anchor="middle" font-size="20" fill="#104020">bottom line</text>
</svg>
"""

// Renders `width` by `height` pixels of a drawing, optionally under a clipping rectangle.
private func renderViewport(drawing: *Svg.Drawing, width, height: s32, x, y, scale: f32, clip: Math.Rectangle, useClip: bool, transform = Math.Transform2.Identity)->Image
{
    var cpu:      RenderCpu
    let renderer: IRenderer = ref cpu
    cpu.begin(width, height)

    var target  = renderer.createRenderTarget(width, height)
    var painter = Painter.create(renderer)
    painter.begin()
    painter.bindRenderTarget(ref target, paintAlpha: false)
    painter.setColorMaskFull()
    painter.clear(Color.fromArgb(Argb.Zero))
    painter.setTransform(transform)
    if useClip
    {
        painter.pushClippingSurfaceRect(clip)
    }

    drawing.paint(ref painter, x, y, scale)
    if useClip
    {
        painter.popClippingRect()
    }

    painter.unbindRenderTarget()
    painter.end()
    expect renderer.draw(ref painter)

    var result: #returntype = renderer.readRenderTarget(ref target, 0, 0, width, height)
    renderer.deleteRenderTarget(ref target)
    renderer.end()
    return result
}

// Counts the pixels of `rect` the two images disagree on.
//
// Only the colors are compared. The overlap-safe stroke pass uses the destination alpha as
// its own scratch plane and clears it across whatever the scissor allows, so the alpha a
// target is left holding depends on the clipping rectangle by construction; the document
// paints its own opaque ground, so a missing element shows in the colors.
private func differingPixels(a, b: *const Image, rect: Math.Rectangle)->u64
{
    var result = 0_u64
    for y in cast(s32, rect.y) until cast(s32, rect.bottom())
    {
        for x in cast(s32, rect.x) until cast(s32, rect.right()) where (a.pixelColor(x, y).argb & 0xFFFFFF) != (b.pixelColor(x, y).argb & 0xFFFFFF)
        {
            result += 1
        }
    }

    return result
}

// A painter told what it can reach paints exactly what an unbounded one paints there.
//
// Painting rejects an element whose bounds fall outside the clipping rectangle, so an
// element wrongly measured would go missing from the clipped render and only from it. Both
// renders below therefore have to agree pixel for pixel inside the rectangle, at a scale
// where most of the document is outside it and at one where none of it is.
#test
{
    // Viewport clipping uses the checked-in face, independent of installed system fonts.
    let fontPath = getTestFixturePath("segoeui.ttf")
    var options: Svg.ParseOptions
    options.fontFileName      = fontPath.toString()
    options.serifFontFileName = ""
    options.monoFontFileName  = ""
    var drawing = expect Svg.Drawing.parse(ViewportSource, options)

    const Width  = 200_s32
    const Height = 260_s32

    for scale in [0.28_f32, 1.0]
    {
        for offset in [0.0_f32, -180, -420, -700]
        {
            let clip    = Math.Rectangle{20, 30, 150, 190}
            let clipped = renderViewport(ref drawing, Width, Height, 0, offset, scale, clip, true)
            let whole   = renderViewport(ref drawing, Width, Height, 0, offset, scale, clip, false)
            Swag.require(differingPixels(ref clipped, ref whole, clip) == 0)
        }
    }
}

// Rejecting offscreen runs of items preserves the paint order and clip changes in a partial run.
#test
{
    var source = String.from("""\
        <svg viewBox='0 0 96 4000'><defs><clipPath id='window'>\
        <rect x='16' y='1990' width='16' height='24'/></clipPath></defs>""")
    for i in 640
    {
        source += Format.toString("<rect x='1' y='%' width='4' height='1' fill='red'/>", i * 2).toString()
    }

    source += """\
        <rect x='8' y='1984' width='56' height='40' fill='red' clip-path='url(#window)'/>\
        <rect x='22' y='1988' width='6' height='18' fill='blue'/>\
        <rect x='40' y='1990' width='16' height='10' fill='lime'/></svg>"""
    var drawing = expect Svg.Drawing.parse(source.toString())
    let image   = renderViewport(ref drawing, 96, 64, 0, -1980, 1, {0, 0, 96, 64}, true)
    Swag.require(image.pixelColor(14, 14).a == 0)
    Swag.require(image.pixelColor(18, 14) == Color.fromRgb(255, 0, 0))
    Swag.require(image.pixelColor(24, 14) == Color.fromRgb(0, 0, 255))
    Swag.require(image.pixelColor(46, 14) == Color.fromRgb(0, 255, 0))

    let clip      = Math.Rectangle{0, 0, 96, 64}
    let mirror    = Math.Transform2.createScale(-1, 1, 48, 0)
    let reflected = renderViewport(ref drawing, 96, 64, 0, -1980, 1, clip, true, mirror)
    let whole     = renderViewport(ref drawing, 96, 64, 0, -1980, 1, clip, false, mirror)
    Swag.require(differingPixels(ref reflected, ref whole, clip) == 0)
}

// Shown smaller than its own units, a document still draws the picture it draws at full
// detail.
//
// A minified pass walks a contour in steps of one tolerance and drops the joins whose wedge
// cannot reach a pixel, so what it leaves out is by construction below the grid it is drawn
// on. [[Pixel.Svg.Drawing.rasterize]] declares no scale and therefore keeps every point and
// every join; the two renders are the same picture, and only their sub-pixel edges may
// disagree.
#test
{
    // A dense document: contours whose points are far closer together than the pixels it is
    // about to be drawn on, which is the case the minified pass exists for.
    var source: String
    source += "<svg viewBox='0 0 1600 1600'><rect width='1600' height='1600' fill='#f4f1ea'/>"
    for band in 12
    {
        source.appendFormat("<path fill='none' stroke='#%{X02}3050' stroke-width='%' d='M20 %", 40 + band * 16, 2 + band, 60 + band * 128)
        for step in 700
        {
            source.appendFormat("L% %", 20 + cast(f32, step) * 2.24, 60 + band * 128 + Math.sin(cast(f32, step) * 0.09) * 44)
        }

        source += "'/>"
    }

    for ring in 40
    {
        source.appendFormat("<circle cx='%' cy='%' r='%' fill='none' stroke='#205030' stroke-width='3'/>", 60 + (ring % 10) * 160, 1560 - (ring / 10) * 26, 6 + ring % 7)
    }

    source += "</svg>"

    var drawing = expect Svg.Drawing.parse(source.toString())

    const Scale  = 0.0625_f32
    const Width  = 100_s32     // 1600 * Scale
    const Height = 100_s32

    let clip     = Math.Rectangle{0, 0, cast(f32, Width), cast(f32, Height)}
    let minified = renderViewport(ref drawing, Width, Height, 0, 0, Scale, clip, true)
    let detailed = drawing.rasterize(Width, Height, 1)

    // Rasterizing reads its target back bottom-up, and so does the viewport render, so the
    // two carry their rows the same way round.
    var total = 0_u64
    for y in Height
    {
        for x in Width
        {
            let a = minified.pixelColor(x, y)
            let b = detailed.pixelColor(x, y)
            total += cast(u64, Math.abs(cast(s32, a.r) - cast(s32, b.r)))
            total += cast(u64, Math.abs(cast(s32, a.g) - cast(s32, b.g)))
            total += cast(u64, Math.abs(cast(s32, a.b) - cast(s32, b.b)))
        }
    }

    // Averaged over every channel of every pixel, in thousandths of a level. Sub-pixel edge
    // disagreement lands well under one level; a band or a ring the minified pass had lost
    // would be worth tens of them.
    let average = total * 1000 / (cast(u64, Width) * cast(u64, Height) * 3)
    Swag.require(average < 2000)
}

// Rejecting elements does not depend on the order the viewports were painted in, and a
// drawing painted once whole still paints the same afterwards.
#test
{
    // Viewport clipping uses the checked-in face, independent of installed system fonts.
    let fontPath = getTestFixturePath("segoeui.ttf")
    var options: Svg.ParseOptions
    options.fontFileName      = fontPath.toString()
    options.serifFontFileName = ""
    options.monoFontFileName  = ""
    var drawing = expect Svg.Drawing.parse(ViewportSource, options)

    const Width  = 200_s32
    const Height = 260_s32

    let clip  = Math.Rectangle{0, 0, cast(f32, Width), cast(f32, Height)}
    let first = renderViewport(ref drawing, Width, Height, 0, -300, 1, clip, true)
    discard renderViewport(ref drawing, Width, Height, 0, 0, 0.28, clip, true)
    discard renderViewport(ref drawing, Width, Height, 0, -700, 1, clip, true)
    let again = renderViewport(ref drawing, Width, Height, 0, -300, 1, clip, true)
    Swag.require(differingPixels(ref first, ref again, clip) == 0)
}

// A text block measured outside the first viewport appears when a later viewport reaches it.
#test
{
    let fontPath = getTestFixturePath("segoeui.ttf")
    let options  = Svg.ParseOptions{fontFileName: fontPath.toString()}
    var source   = String.from("<svg viewBox='0 0 120 12000' fill='white' font-size='16'>")
    for i in 520
    {
        source.appendFormat("<text x='20' y='%'>Row %</text>", 20 + i * 22, i)
    }

    source += "</svg>"

    var drawing = expect Svg.Drawing.parse(source.toString(), options)
    let clip    = Math.Rectangle{8, 4, 104, 48}
    discard renderViewport(ref drawing, 120, 56, 0, 0, 1, clip, true)

    let clipped = renderViewport(ref drawing, 120, 56, 0, -10560, 1, clip, true)
    let whole   = renderViewport(ref drawing, 120, 56, 0, -10560, 1, clip, false)
    Swag.require(differingPixels(ref clipped, ref whole, clip) == 0)

    var covered = 0_u64
    for y in 4 until 52
    {
        for x in 8 until 112 where clipped.pixelColor(x, y).r > 32
        {
            covered += 1
        }
    }

    Swag.require(covered > 100)
}

// A scan-converted path retains its visible band when a viewport mirrors the vertical axis.
// Exercise both authored runs and contours ordered by the viewport index.
#test
{
    for shuffled in [false, true]
    {
        var source = String.from("<svg viewBox='0 0 40 12400'><path fill='red' d='")
        for i in 640
        {
            let index = shuffled ? (i * 37) % 640 : i
            source.appendFormat("M2 %h20v8h-20z ", 10 + index * 14)
        }

        source += "M2 12200h20v20h-20z'/></svg>"

        var drawing = expect Svg.Drawing.parse(source.toString())
        let clip    = Math.Rectangle{0, 0, 40, 64}
        let mirror  = Math.Transform2{m11: 1, m22: -1, ty: 12240}
        let image   = renderViewport(ref drawing, 40, 64, 0, 0, 1, clip, true, mirror)
        Swag.require(image.pixelColor(8, 30).r > 240)
        Swag.require(image.pixelColor(8, 10).r == 0)
        Swag.require(image.pixelColor(8, 50).r == 0)
    }
}

// A deferred marker outside the intersection of two clips remains invisible.
#test
{
    var drawing = expect Svg.Drawing.parse(#raw """
        <svg width="200" height="100">
          <defs>
            <clipPath id="round"><ellipse cx="105" cy="63" rx="90" ry="38"/></clipPath>
            <clipPath id="inner"><path d="M12 11h170v78H12Z M75 40h40v27H75Z"/></clipPath>
            <marker id="tip" markerWidth="4.3" markerHeight="4.9" viewBox="0 0 8 8"
                    refX="4" refY="3" orient="auto-start-reverse">
              <circle cx="3" cy="3" r="1" fill="red"/>
            </marker>
          </defs>
          <g clip-path="url(#inner)" transform="rotate(-8 100 50)">
            <g clip-path="url(#round)">
              <line x1="14.1957" y1="61.5535" x2="25.6469" y2="42.5062" marker-start="url(#tip)"/>
            </g>
          </g>
        </svg>
        """)
    let clip    = Math.Rectangle{8, 7, 184, 86}
    let mirror  = Math.Transform2.createScale(-1, 1, 100, 50)
    let image   = renderViewport(ref drawing, 200, 100, 0, 0, 1, clip, true, mirror)
    for y in image.height
    {
        for x in image.width
        {
            Swag.require(image.pixelColor(cast(s32, x), cast(s32, y)).r == 0)
        }
    }
}

// Contours outside a narrow column have no effect on the winding inside it.
#test
{
    var source = String.from("<svg viewBox='0 0 520 96'><path fill='red' fill-rule='evenodd' d='")
    for i in 768
    {
        let index = i * 137 % 768
        source.appendFormat("M% %h3v9h-3z ", 6 + index % 128 * 4, 4 + index / 128 * 14)
    }

    source += "M3 2H517V91H3Z M200 24H263V62H200Z'/></svg>"
    var drawing = expect Svg.Drawing.parse(source.toString())
    let wide    = renderViewport(ref drawing, 520, 96, 0, 0, 1, {0, 0, 520, 96}, true)
    let narrow  = renderViewport(ref drawing, 96, 96, -192, 0, 1, {0, 0, 96, 96}, true)
    Swag.require(narrow.pixelColor(40, 15).r > 0)
    for y in 96
    {
        for x in 96
        {
            let pixel     = narrow.pixelColor(cast(s32, x), cast(s32, y))
            let reference = wide.pixelColor(cast(s32, x + 192), cast(s32, y))
            Swag.require(pixel == reference)
        }
    }
}
