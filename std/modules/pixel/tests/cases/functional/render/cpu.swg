using Swag, Core

private struct FontGammaThreadRun
{
    gate:     *Sync.Event
    rendered: bool
}

private func renderCpuFontOnThread(thread: *const Threading.Thread)
{
    let run = cast(*FontGammaThreadRun, unwrap thread.userParam)
    run.gate.wait()

    var cache:  FontCache
    let font = makeTextTestFont(ref cache, 16, .Bitmap)
    var text:   RichString = "A"
    var format: RichStringFormat
    format.font.regular = font

    var painter: Painter
    painter.begin()
    painter.drawRichString({0, 0, 32, 32}, ref text, format)
    painter.end()

    var renderer: RenderCpu
    renderer.begin(32, 32)
    let render: IRenderer = ref renderer
    discard expect render.draw(ref painter)
    render.end()
    run.rendered = true
}

// Separate CPU renderers can initialize their bitmap-font lookup table concurrently.
#test
{
    var gate: Sync.Event
    gate.init(manual: true)

    var runA:    FontGammaThreadRun = {gate: ref gate}
    var runB:    FontGammaThreadRun = {gate: ref gate}
    var threadA: Threading.Thread
    var threadB: Threading.Thread
    expect threadA.init(ref renderCpuFontOnThread, ref runA)
    expect threadB.init(ref renderCpuFontOnThread, ref runB)
    expect threadA.start()
    expect threadB.start()
    gate.signal()
    threadA.wait()
    threadB.wait()

    Swag.require(runA.rendered and runB.rendered)
}

// Solid geometry reaches deterministic surface pixels without a graphics context.
#test
{
    var painter: Painter
    painter.begin()
    painter.setColorMaskFull()
    painter.clear(Color.fromArgb(Argb.Zero))
    painter.fillRect({2, 3, 8, 6}, Color.fromArgb(255_u8, 230_u8, 40_u8, 20_u8))
    painter.end()

    let image = renderCpu(16, 16, ref painter)
    assertImage(image, 16, 16, .BGRA8)
    assertPixel(image, 1, 3, Argb.Zero)
    assertPixel(image, 2, 3, Color.fromArgb(255_u8, 230_u8, 40_u8, 20_u8))
    assertPixel(image, 9, 8, Color.fromArgb(255_u8, 230_u8, 40_u8, 20_u8))
    assertPixel(image, 10, 8, Argb.Zero)
}

// Beginning with a background fills both fresh and reused pixel storage.
#test
{
    var cpu:      RenderCpu
    let renderer: IRenderer = ref cpu
    let first = Color.fromArgb(255, 17, 35, 91)
    let next  = Color.fromArgb(90, 29, 11, 144)
    cpu.begin(7, 5, first)
    assertPixel(cpu.surfaceImage(), 0, 0, first)
    assertPixel(cpu.surfaceImage(), 6, 4, first)
    renderer.end()

    cpu.begin(7, 5, next)
    assertPixel(cpu.surfaceImage(), 0, 0, next)
    assertPixel(cpu.surfaceImage(), 6, 4, next)
    renderer.end()
}

// A transferred surface retains its pixels after the renderer starts a fresh frame.
#test
{
    var cpu: RenderCpu
    cpu.begin(8, 8)
    let renderer: IRenderer = ref cpu
    var painter:  Painter
    painter.begin()
    painter.setColorMaskFull()
    painter.clear(Color.fromArgb(Argb.Red))
    painter.end()
    expect renderer.draw(ref painter)
    renderer.end()

    let image = cpu.takeSurfaceImage()
    assertImage(image, 8, 8, .BGRA8)
    Swag.require(renderer.targetSize().width == 0)

    cpu.begin(8, 8)
    assertPixel(cpu.surfaceImage(), 0, 0, Argb.Zero)
    assertPixel(image, 0, 0, Argb.Red)
    renderer.end()
}

// Alpha is an exact byte-weighted average, including integral results at float rounding boundaries.
#test
{
    const Sources = [Color.fromArgb(85_u8, 110_u8, 110_u8, 110_u8),
                     Color.fromArgb(165_u8, 96_u8, 96_u8, 106_u8),
                     Color.fromArgb(127_u8, 132_u8, 132_u8, 144_u8),
                     Color.fromArgb(85_u8, 110_u8, 110_u8, 110_u8),
                     Color.fromArgb(0_u8, 255_u8, 255_u8, 255_u8),
                     Color.fromArgb(255_u8, 3_u8, 5_u8, 7_u8),
                     Color.fromArgb(18_u8, 200_u8, 200_u8, 200_u8),
                     Color.fromArgb(128_u8, 0_u8, 255_u8, 0_u8),
                     Color.fromArgb(127_u8, 115_u8, 115_u8, 115_u8)]
    const Destinations = [Color.fromArgb(255_u8, 53_u8, 53_u8, 53_u8),
                          Color.fromArgb(255_u8, 32_u8, 32_u8, 38_u8),
                          Color.fromArgb(255_u8, 132_u8, 132_u8, 144_u8),
                          Color.fromArgb(70_u8, 53_u8, 53_u8, 53_u8),
                          Color.fromArgb(68_u8, 17_u8, 18_u8, 19_u8),
                          Color.fromArgb(68_u8, 17_u8, 18_u8, 19_u8),
                          Color.fromArgb(70_u8, 20_u8, 20_u8, 20_u8),
                          Color.fromArgb(255_u8, 255_u8, 0_u8, 255_u8),
                          Color.fromArgb(255_u8, 115_u8, 115_u8, 115_u8)]

    // Independent rational results: 110/3 + 2*53/3 = 72; 106*11/17 + 38*6/17 = 82.
    // The 18/255 case has a fractional result and keeps truncation, while equal colors are fixed.
    const Expected = [Color.fromArgb(255_u8, 72_u8, 72_u8, 72_u8),
                      Color.fromArgb(255_u8, 73_u8, 73_u8, 82_u8),
                      Color.fromArgb(255_u8, 132_u8, 132_u8, 144_u8),
                      Color.fromArgb(131_u8, 72_u8, 72_u8, 72_u8),
                      Color.fromArgb(68_u8, 17_u8, 18_u8, 19_u8),
                      Color.fromArgb(255_u8, 3_u8, 5_u8, 7_u8),
                      Color.fromArgb(83_u8, 32_u8, 32_u8, 32_u8),
                      Color.fromArgb(255_u8, 127_u8, 128_u8, 127_u8),
                      Color.fromArgb(255_u8, 115_u8, 115_u8, 115_u8)]

    for mask in 3
    {
        for source, index in Sources
        {
            var painter: Painter
            painter.begin()
            painter.setColorMaskFull()
            painter.clear(Destinations[index])
            if mask == 0
            {
                painter.setColorMaskColor()
            }
            else if mask == 2
            {
                painter.setColorMask(true, false, false, true)
            }

            painter.setAntialiased(false)
            painter.fillRect(0, 0, 7, 2, source)
            painter.end()

            var expected = Expected[index]
            if mask == 0
            {
                expected.a = Destinations[index].a
            }
            else if mask == 2
            {
                expected.g = Destinations[index].g
                expected.b = Destinations[index].b
            }

            let image = renderCpu(7, 2, ref painter)
            for x in 7
            {
                assertPixel(image, x, 0, expected)
            }
        }
    }
}

// Overlap-safe strokes use the same exact byte weights as ordinary Alpha rendering.
#test
{
    const Sources = [Color.fromArgb(85_u8, 110_u8, 110_u8, 110_u8),
                     Color.fromArgb(165_u8, 96_u8, 96_u8, 106_u8),
                     Color.fromArgb(127_u8, 132_u8, 132_u8, 144_u8)]
    const Destinations = [Color.fromArgb(255_u8, 53_u8, 53_u8, 53_u8),
                          Color.fromArgb(255_u8, 32_u8, 32_u8, 38_u8),
                          Color.fromArgb(255_u8, 132_u8, 132_u8, 144_u8)]
    const Expected = [Color.fromRgb(72, 72, 72), Color.fromRgb(73, 73, 82), Color.fromRgb(132, 132, 144)]
    for source, index in Sources
    {
        var painter: Painter
        painter.begin()
        painter.setColorMaskFull()
        painter.clear(Destinations[index])
        painter.setColorMaskColor()
        painter.setAntialiased(false)
        painter.drawLine(1, 2, 7, 2, Pen.createSolid(source, 2))
        painter.end()

        let image = renderCpu(8, 4, ref painter)
        let value = image.pixelColor(4, 2)
        Swag.require(value.r == Expected[index].r and
                     value.g == Expected[index].g and
                     value.b == Expected[index].b)
    }
}

// A nearly collinear viewport-wide polygon must not corrupt the geometry recorded after it.
#test
{
    let strip = [Math.Vector2{0, 100}, Math.Vector2{1400, 100}, Math.Vector2{1398, 102}, Math.Vector2{2, 102}]

    var painter: Painter
    painter.begin()
    painter.setColorMaskFull()
    painter.clear(Color.fromArgb(Argb.Zero))
    painter.fillPolygon(strip, Brush.createSolid(Color.fromArgb(Argb.Red)))
    painter.fillRect({100, 800, 120, 24}, Color.fromArgb(Argb.DodgerBlue))
    painter.end()

    let image = renderCpu(1400, 1000, ref painter)
    assertPixel(image, 700, 101, Argb.Red)
    assertPixel(image, 700, 150, Argb.Zero)
    assertPixel(image, 120, 810, Argb.DodgerBlue)
    assertPixel(image, 120, 110, Argb.Zero)
}

// The fringe of a narrow closed rectangle stays between its short end edges.
#test
{
    let strip = [Math.Vector2{16, 20.45}, Math.Vector2{48, 20.45},
                 Math.Vector2{48, 20.517}, Math.Vector2{16, 20.517}]

    var painter: Painter
    painter.begin()
    painter.setColorMaskFull()
    painter.clear(Argb.Zero)
    painter.setAntialiased(true)
    painter.fillPolygon(strip, Brush.createSolid(Argb.Red))
    painter.end()

    let image = renderCpu(64, 40, ref painter)
    assertPixel(image, 14, 20, Argb.Zero)
    Swag.require(image.pixelColor(32, 20).a > 0)
    assertPixel(image, 50, 20, Argb.Zero)
}

// Constant vertex colors produce a uniform blend across both triangles of a filled rectangle.
#test
{
    const Dst = Color.fromArgb(255_u8, 64_u8, 128_u8, 192_u8)
    const Src = Color.fromArgb(128_u8, 192_u8, 64_u8, 128_u8)

    var cpu:      RenderCpu
    let renderer: IRenderer = ref cpu
    renderer.init()
    var target = renderer.createRenderTarget(72, 12)
    defer renderer.deleteRenderTarget(ref target)

    var painter = Painter.create(renderer)
    painter.begin()
    painter.bindRenderTarget(ref target)
    painter.setColorMaskFull()
    painter.clear(Color.fromArgb(Argb.Zero))
    painter.setBlendingMode(.Copy)
    painter.fillRect({60, 0, 12, 12}, Dst)
    painter.setBlendingMode(.ColorDodge)
    painter.fillRect({60, 0, 12, 12}, Src)
    painter.unbindRenderTarget()
    painter.end()
    expect renderer.draw(ref painter)

    let image    = renderer.readRenderTarget(ref target, 0, 0, 72, 12)
    let expected = image.pixelColor(60, 0)
    for y in 12
    {
        for x in 60 until 72
        {
            assertPixel(image, x, y, expected)
        }
    }
}

// The half-open triangle rule draws a rectangle's shared diagonal exactly once.
#test
{
    var painter: Painter
    painter.begin()
    painter.setColorMaskFull()
    painter.clear(Color.fromArgb(255_u8, 0_u8, 0_u8, 0_u8))
    painter.fillRect({2, 2, 8, 8}, Color.fromArgb(128_u8, 255_u8, 0_u8, 0_u8))
    painter.end()

    let image    = renderCpu(12, 12, ref painter)
    let diagonal = image.pixelColor(5, 5)
    let regular  = image.pixelColor(5, 4)
    Swag.require(diagonal == regular)
    Swag.require(diagonal.r >= 127 and diagonal.r <= 129)
}

// The separable modes follow the standard per-channel blend functions, then apply source-over
// coverage. The source is translucent so this distinguishes them from raw component equations.
#test
{
    const modes:    [11] BlendingMode = [.Multiply, .Screen, .Overlay, .Darken, .Lighten, .ColorDodge, .ColorBurn, .HardLight, .SoftLight, .Difference, .Exclusion]
    const expected: [11] Color        = [Color.fromArgb(255_u8, 56_u8, 79_u8, 144_u8),
                                         Color.fromArgb(255_u8, 136_u8, 143_u8, 207_u8),
                                         Color.fromArgb(255_u8, 80_u8, 96_u8, 192_u8),
                                         Color.fromArgb(255_u8, 64_u8, 95_u8, 159_u8),
                                         Color.fromArgb(255_u8, 128_u8, 128_u8, 192_u8),
                                         Color.fromArgb(255_u8, 159_u8, 149_u8, 223_u8),
                                         Color.fromArgb(255_u8, 32_u8, 63_u8, 160_u8),
                                         Color.fromArgb(255_u8, 112_u8, 96_u8, 192_u8),
                                         Color.fromArgb(255_u8, 80_u8, 112_u8, 192_u8),
                                         Color.fromArgb(255_u8, 96_u8, 95_u8, 127_u8),
                                         Color.fromArgb(255_u8, 111_u8, 127_u8, 159_u8)]

    const Dst = Color.fromArgb(255_u8, 64_u8, 128_u8, 192_u8)
    const Src = Color.fromArgb(128_u8, 192_u8, 64_u8, 128_u8)

    var painter: Painter
    painter.begin()
    painter.setColorMaskFull()
    for mode, idx in modes
    {
        let x = cast(f32, idx) * 2.0
        painter.setBlendingMode(.Copy)
        painter.fillRect(x, 0, 2, 2, Dst)
        painter.setBlendingMode(mode)
        painter.fillRect(x, 0, 2, 2, Src)
    }

    painter.end()

    let image = renderCpu(22, 2, ref painter)
    for value, idx in expected
    {
        assertPixel(image, cast(s32, idx) * 2, 0, value)
    }
}

// The non-separable modes transfer hue, saturation, or luminosity across the complete color,
// then use the same source-over coverage as the separable modes.
#test
{
    const modes:    [4] BlendingMode = [.Hue, .Saturation, .Color, .Luminosity]
    const expected: [4] Color        = [Color.fromArgb(255_u8, 148_u8, 74_u8, 119_u8),
                                        Color.fromArgb(255_u8, 37_u8, 117_u8, 189_u8),
                                        Color.fromArgb(255_u8, 135_u8, 80_u8, 123_u8),
                                        Color.fromArgb(255_u8, 44_u8, 134_u8, 214_u8)]

    const Dst = Color.fromArgb(255_u8, 30_u8, 120_u8, 200_u8)
    const Src = Color.fromArgb(160_u8, 220_u8, 80_u8, 100_u8)

    var painter: Painter
    painter.begin()
    painter.setColorMaskFull()
    for mode, idx in modes
    {
        let x = cast(f32, idx) * 2.0
        painter.setBlendingMode(.Copy)
        painter.fillRect(x, 0, 2, 2, Dst)
        painter.setBlendingMode(mode)
        painter.fillRect(x, 0, 2, 2, Src)
    }

    painter.end()

    let image = renderCpu(8, 2, ref painter)
    for value, idx in expected
    {
        assertPixel(image, cast(s32, idx) * 2, 0, value)
    }
}

// Each transient texture gets a cleanup command after the frame consumes it.
#test
{
    var cpu: RenderCpu
    cpu.begin(4, 2)
    let renderer: IRenderer = ref cpu
    let source   = Image.create(2, 2, .RGBA8)
    let textures = [renderer.addImage(source), renderer.addImage(source)]
    var painter  = Painter.create(renderer)
    painter.begin()
    for texture, index in textures
    {
        painter.drawTexture({cast(f32, index * 2), 0, 2, 2}, texture)
        painter.releaseTexture(texture)
    }

    painter.end()
    var released: u64
    for command in painter.commandBuffer where command.op is .ReleaseTexture
    {
        Swag.require(released < textures.count)
        Swag.require(command.texture0.texture.handle == textures[released].handle)
        released += 1
    }

    Swag.require(released == textures.count)
    discard expect renderer.draw(ref painter)
    renderer.end()
}

// Nearest-neighbor texture sampling preserves the source quadrants.
#test
{
    const pixels: [16] u8 = [
        255, 0, 0, 255, 0, 255, 0, 255,
        0, 0, 255, 255, 255, 255, 255, 255]
    let source = Image.create(2, 2, .RGBA8, pixels)

    var renderer: RenderCpu
    renderer.begin(8, 8)
    let render: IRenderer = ref renderer
    var texture = render.addImage(source)
    defer render.removeTexture(ref texture)
    defer render.end()

    var painter: Painter
    painter.begin()
    painter.setColorMaskFull()
    painter.clear(Color.fromArgb(Argb.Zero))
    painter.setInterpolationMode(.Pixel)
    painter.drawTexture({0, 0, 8, 8}, texture)
    painter.end()
    expect render.draw(ref painter)

    let image = renderer.surfaceImage()
    assertPixel(image, 1, 1, Color.fromArgb(255_u8, 0_u8, 0_u8, 255_u8))
    assertPixel(image, 6, 1, Color.fromArgb(255_u8, 255_u8, 255_u8, 255_u8))
    assertPixel(image, 1, 6, Color.fromArgb(255_u8, 255_u8, 0_u8, 0_u8))
    assertPixel(image, 6, 6, Color.fromArgb(255_u8, 0_u8, 255_u8, 0_u8))
}

// Integer translation keeps a one-to-one textured Alpha blend identical to its direct placement.
#test
{
    var source = Image.create(4, 4, .BGRA8)
    for y in source.height
    {
        for x in source.width
        {
            let pixel = source.pixels.storage() + cast(u64, y * source.rowStride + x * 4)
            pixel[0] = cast(u8, 13 + x * 19)
            pixel[1] = cast(u8, 29 + y * 23)
            pixel[2] = cast(u8, 47 + x * 11 + y * 7)
            pixel[3] = x == 0 and y == 0 ? 0_u8 : cast(u8, 17 + x * 31 + y * 13)
        }
    }

    var renderer: RenderCpu
    renderer.begin(12, 12)
    let render: IRenderer = ref renderer
    var texture = render.addImage(source)
    defer render.removeTexture(ref texture)
    defer render.end()

    var images: [2] Image
    for index in images.count
    {
        var painter = Painter.create(render)
        painter.begin()
        painter.setColorMaskFull()
        painter.clear(Color.fromArgb(255_u8, 41_u8, 53_u8, 67_u8))
        painter.setColorMaskColor()
        painter.setInterpolationMode(.Pixel)
        if index == 0
        {
            painter.translateTransform(3, 2)
            painter.drawTexture({0, 0, 4, 4}, texture)
        }
        else
        {
            painter.drawTexture({3, 2, 4, 4}, texture)
        }

        painter.end()
        expect render.draw(ref painter)
        images[index] = renderer.surfaceImage()
    }

    for y in 12
    {
        for x in 12
        {
            Swag.require(images[0].pixelColor(x, y) == images[1].pixelColor(x, y))
        }
    }
}

// Linear sampling quantizes each interpolation and clamps to the edge texels in each packed color format.
#test
{
    const pixels: [16] u8 = [
        247, 3, 56, 100, 84, 106, 121, 181,
        161, 78, 199, 27, 23, 244, 12, 239]
    let source = Image.create(2, 2, .BGRA8, pixels)

    const formats = [PixelFormat.BGRA8, PixelFormat.RGBA8, PixelFormat.BGR8, PixelFormat.RGB8]
    for format in formats
    {
        var renderer: RenderCpu
        renderer.begin(5, 5)
        let render: IRenderer = ref renderer
        var texture = render.addImage(source.convertedTo(format))
        defer render.removeTexture(ref texture)
        defer render.end()

        var painter: Painter
        painter.begin()
        painter.setColorMaskFull()
        painter.setBlendingMode(.Copy)
        painter.setInterpolationMode(.Linear)
        painter.drawTexture({0, 0, 5, 5}, {0, 0, 2, 2}, texture)
        painter.end()
        expect render.draw(ref painter)

        let image    = renderer.surfaceImage()
        let hasAlpha = format.hasAlpha()
        assertPixel(image, 0, 0, Color{a: hasAlpha ? 27 : 255, r: 199, g: 78, b: 161})
        assertPixel(image, 2, 2, Color{a: hasAlpha ? 136 : 255, r: 96, g: 107, b: 128})
        assertPixel(image, 4, 4, Color{a: hasAlpha ? 181 : 255, r: 121, g: 106, b: 84})
    }
}

// A one-to-one BGRA sub-rectangle copy preserves every source byte and its destination offset.
#test
{
    var source = Image.create(6, 4, .BGRA8)
    for y in source.height
    {
        for x in source.width
        {
            let pixel = source.pixels.storage() + cast(u64, ((source.height - y - 1) * source.rowStride + x * 4))
            pixel[0] = cast(u8, (20 + x * 17))
            pixel[1] = cast(u8, (30 + y * 31))
            pixel[2] = cast(u8, (40 + x * 7 + y * 5))
            pixel[3] = cast(u8, (80 + x * 11 + y * 13))
        }
    }

    var renderer: RenderCpu
    renderer.begin(8, 6)
    let render: IRenderer = ref renderer
    var texture = render.addImage(source)
    defer render.removeTexture(ref texture)
    defer render.end()

    var painter: Painter
    painter.begin()
    painter.setColorMaskFull()
    painter.clear(Color.fromArgb(Argb.Zero))
    painter.setInterpolationMode(.Pixel)
    painter.setBlendingMode(.Copy)
    painter.drawTexture({2, 2, 4, 3}, {1, 0, 4, 3}, texture)
    painter.end()
    expect render.draw(ref painter)

    let image = renderer.surfaceImage()
    for y in 3_s32
    {
        for x in 4_s32
        {
            Swag.require(image.pixelColor(x + 2, y + 2) == source.pixelColor(x + 1, y))
        }
    }

    assertPixel(image, 1, 2, Argb.Zero)
    assertPixel(image, 6, 4, Argb.Zero)
}

// Copy blits preserve clipping and source offsets when the direct path clips their rectangle.
#test
{
    var source = Image.create(6, 6, .BGRA8)
    for y in source.height
    {
        for x in source.width
        {
            let pixel = source.pixels.storage() + cast(u64, (source.height - y - 1) * source.rowStride + x * 4)
            pixel[0] = cast(u8, 11 + x * 23)
            pixel[1] = cast(u8, 17 + y * 29)
            pixel[2] = cast(u8, 31 + x * 7 + y * 13)
            pixel[3] = 255
        }
    }

    var cpu: RenderCpu
    cpu.begin(10, 8)
    let renderer: IRenderer = ref cpu
    defer renderer.end()
    var texture = renderer.addImage(source)
    defer renderer.removeTexture(ref texture)

    for scenario in 2
    {
        var images: [2] Image
        for path in images.count
        {
            var painter = Painter.create(renderer)
            painter.begin()
            painter.setColorMaskFull()
            painter.clear(Color.fromRgb(73, 21, 131))
            painter.setBlendingMode(.Copy)
            painter.setInterpolationMode(.Pixel)
            if scenario == 0
            {
                if path == 0
                {
                    painter.setClippingRect({3, 2, 2, 3})
                    painter.drawTexture({1, 1, 6, 6}, {0, 0, 6, 6}, texture)
                }
                else
                {
                    painter.drawTexture({3, 2, 2, 3}, {2, 1, 2, 3}, texture)
                }
            }
            else if path == 0
            {
                painter.drawTexture({-2, 0, 6, 6}, {0, 0, 6, 6}, texture)
            }
            else
            {
                painter.drawTexture({0, 0, 4, 6}, {2, 0, 4, 6}, texture)
            }

            painter.end()
            expect renderer.draw(ref painter)
            images[path] = cpu.surfaceImage()
        }

        for byte, index in images[0].pixels
        {
            Swag.require(byte == images[1].pixels[index])
        }
    }
}

// RGBA copy blits reorder packed channels and retain alpha through a clipped span.
#test
{
    var source = Image.create(5, 3, .RGBA8)
    for y in source.height
    {
        for x in source.width
        {
            let pixel = source.pixels.storage() + cast(u64, (source.height - y - 1) * source.rowStride + x * 4)
            pixel[0] = cast(u8, 19 + x * 37)
            pixel[1] = cast(u8, 23 + y * 61)
            pixel[2] = cast(u8, 29 + x * 11 + y * 17)
            pixel[3] = cast(u8, 41 + x * 13 + y * 31)
        }
    }

    var cpu: RenderCpu
    cpu.begin(7, 5)
    let renderer: IRenderer = ref cpu
    defer renderer.end()
    var texture = renderer.addImage(source)
    defer renderer.removeTexture(ref texture)

    var painter = Painter.create(renderer)
    painter.begin()
    painter.setColorMaskFull()
    painter.setBlendingMode(.Copy)
    painter.setInterpolationMode(.Pixel)
    painter.setClippingRect({2, 1, 2, 2})
    painter.drawTexture({1, 1, 5, 3}, {0, 0, 5, 3}, texture)
    painter.end()
    expect renderer.draw(ref painter)

    let image = cpu.surfaceImage()
    for y in image.height
    {
        for x in image.width
        {
            if x >= 2 and x < 4 and y >= 1 and y < 3
            {
                let sourceColor = source.pixelColor(x - 1, y - 1)
                Swag.require(image.pixelColor(x, y) == sourceColor)
            }
            else
            {
                assertPixel(image, x, y, Argb.Zero)
            }
        }
    }
}

// RGB, BGR and gray copy blits expand directly into the BGRA8 render target.
#test
{
    const formats = [PixelFormat.RGB8, PixelFormat.BGR8, PixelFormat.Gray8]
    for format in formats
    {
        var bgra = Image.create(5, 3, .BGRA8)
        for y in bgra.height
        {
            for x in bgra.width
            {
                let pixel = bgra.pixels.storage() + cast(u64, (bgra.height - y - 1) * bgra.rowStride + x * 4)
                pixel[0] = cast(u8, 11 + x * 19)
                pixel[1] = cast(u8, 37 + y * 31)
                pixel[2] = cast(u8, 53 + x * 7 + y * 13)
                pixel[3] = 255
            }
        }

        let source = bgra.convertedTo(format)
        var cpu: RenderCpu
        cpu.begin(7, 5)
        let renderer: IRenderer = ref cpu
        defer renderer.end()
        var texture = renderer.addImage(source)
        defer renderer.removeTexture(ref texture)

        var painter = Painter.create(renderer)
        painter.begin()
        painter.setColorMaskFull()
        painter.setBlendingMode(.Copy)
        painter.setInterpolationMode(.Pixel)
        painter.setClippingRect({2, 1, 2, 2})
        painter.drawTexture({1, 1, 5, 3}, {0, 0, 5, 3}, texture)
        painter.end()
        expect renderer.draw(ref painter)

        let image = cpu.surfaceImage()
        for y in image.height
        {
            for x in image.width
            {
                if x >= 2 and x < 4 and y >= 1 and y < 3
                {
                    Swag.require(image.pixelColor(x, y) == source.pixelColor(x - 1, y - 1))
                }
                else
                {
                    assertPixel(image, x, y, Argb.Zero)
                }
            }
        }
    }
}

// Nearest-neighbor copy blits preserve pixel-center mapping when scaling under a scissor.
#test
{
    var source = Image.create(3, 2, .BGRA8)
    for y in source.height
    {
        for x in source.width
        {
            let pixel = source.pixels.storage() + cast(u64, (source.height - y - 1) * source.rowStride + x * 4)
            pixel[0] = cast(u8, 17 + x * 51)
            pixel[1] = cast(u8, 23 + y * 83)
            pixel[2] = cast(u8, 31 + x * 29 + y * 13)
            pixel[3] = cast(u8, 41 + x * 37 + y * 19)
        }
    }

    var cpu: RenderCpu
    cpu.begin(7, 5)
    let renderer: IRenderer = ref cpu
    defer renderer.end()
    var texture = renderer.addImage(source)
    defer renderer.removeTexture(ref texture)

    var painter = Painter.create(renderer)
    painter.begin()
    painter.setColorMaskFull()
    painter.setBlendingMode(.Copy)
    painter.setInterpolationMode(.Pixel)
    painter.setClippingRect({1, 1, 5, 3})
    painter.drawTexture({0, 0, 7, 5}, {0, 0, 3, 2}, texture)
    painter.end()
    expect renderer.draw(ref painter)

    let image = cpu.surfaceImage()
    for y in image.height
    {
        for x in image.width
        {
            if x >= 1 and x < 6 and y >= 1 and y < 4
            {
                let sourceX = cast(s32, Math.floor(Math.round((cast(f32, x) + 0.5) * 3.0 / 7.0 * 256.0) / 256.0))
                let sourceY = cast(s32, Math.floor(Math.round((cast(f32, y) + 0.5) * 2.0 / 5.0 * 256.0) / 256.0))
                Swag.require(image.pixelColor(x, y) == source.pixelColor(sourceX, sourceY))
            }
            else
            {
                assertPixel(image, x, y, Argb.Zero)
            }
        }
    }
}

// Scaled nearest copies gather RGBA/BGRA, 24-bit RGB/BGR and gray rows in groups of four.
#test
{
    var source = Image.create(5, 3, .BGRA8)
    for y in source.height
    {
        for x in source.width
        {
            let pixel = source.pixels.storage() + cast(u64, (source.height - y - 1) * source.rowStride + x * 4)
            pixel[0] = cast(u8, 17 + x * 31 + y * 11)
            pixel[1] = cast(u8, 29 + x * 7 + y * 43)
            pixel[2] = cast(u8, 47 + x * 19 + y * 17)
            pixel[3] = cast(u8, 61 + x * 23 + y * 31)
        }
    }

    for format in [PixelFormat.RGBA8, .RGB8, .BGR8, .Gray8]
    {
        let expected = source.convertedTo(format)
        var cpu: RenderCpu
        cpu.begin(11, 7)
        let renderer: IRenderer = ref cpu
        defer renderer.end()
        var texture = renderer.addImage(expected)
        defer renderer.removeTexture(ref texture)

        var painter = Painter.create(renderer)
        painter.begin()
        painter.setColorMaskFull()
        painter.setBlendingMode(.Copy)
        painter.setInterpolationMode(.Pixel)
        painter.setClippingRect({2, 1, 7, 5})
        painter.drawTexture({0, 0, 11, 7}, {0, 0, 5, 3}, texture)
        painter.end()
        expect renderer.draw(ref painter)

        let image = cpu.surfaceImage()
        for y in image.height
        {
            for x in image.width
            {
                if x >= 2 and x < 9 and y >= 1 and y < 6
                {
                    let sourceX = cast(s32, Math.floor(Math.round((cast(f32, x) + 0.5) * 5.0 / 11.0 * 256.0) / 256.0))
                    let sourceY = cast(s32, Math.floor(Math.round((cast(f32, y) + 0.5) * 3.0 / 7.0 * 256.0) / 256.0))
                    Swag.require(image.pixelColor(x, y) == expected.pixelColor(sourceX, sourceY))
                }
                else
                {
                    assertPixel(image, x, y, Argb.Zero)
                }
            }
        }
    }
}

// Scaled nearest Alpha blends preserve channel-mask results and the active scissor.
#test
{
    var source = Image.create(3, 2, .RGBA8)
    for y in source.height
    {
        for x in source.width
        {
            let pixel = source.pixels.storage() + cast(u64, (source.height - y - 1) * source.rowStride + x * 4)
            pixel[0] = cast(u8, 19 + x * 61)
            pixel[1] = cast(u8, 27 + y * 93)
            pixel[2] = cast(u8, 41 + x * 23 + y * 17)
            pixel[3] = cast(u8, x * 93 + y * 69)
        }
    }

    var cpu: RenderCpu
    cpu.begin(7, 5)
    let renderer: IRenderer = ref cpu
    defer renderer.end()
    var texture = renderer.addImage(source)
    defer renderer.removeTexture(ref texture)

    var images: [2] Image
    for index in images.count
    {
        var painter = Painter.create(renderer)
        painter.begin()
        painter.setColorMaskFull()
        painter.clear(Color.fromRgb(73, 21, 131))
        painter.setBlendingMode(.Alpha)
        painter.setInterpolationMode(.Pixel)
        if index
        {
            painter.setColorMaskColor()
        }

        painter.setClippingRect({1, 1, 5, 3})
        painter.drawTexture({0, 0, 7, 5}, texture)
        painter.end()
        expect renderer.draw(ref painter)
        images[index] = cpu.surfaceImage()
    }

    for byte, index in images[0].pixels
    {
        Swag.require(byte == images[1].pixels[index])
    }
}

// Horizontal two-stop gradients preserve Alpha blending and clipping on the direct row path.
#test
{
    let brush = Brush.createLinearGradient(2, 0, 5, 0, Color.fromArgb(96_u8, Argb.Red), Color.fromArgb(192_u8, Argb.Blue), .Repeat)
    var cpu: RenderCpu
    cpu.begin(7, 5)
    let renderer: IRenderer = ref cpu
    defer renderer.end()

    var images: [2] Image
    for index in images.count
    {
        var painter = Painter.create(renderer)
        painter.begin()
        painter.setColorMaskFull()
        painter.clear(Color.fromRgb(73, 21, 131))
        painter.setBlendingMode(.Alpha)
        if index
        {
            painter.setColorMaskColor()
        }

        painter.setClippingRect({1, 1, 5, 3})
        painter.fillRect({0, 0, 7, 5}, brush)
        painter.end()
        expect renderer.draw(ref painter)
        images[index] = cpu.surfaceImage()
    }

    for y in images[0].height
    {
        for x in images[0].width
        {
            let expected = images[0].pixelColor(x, y)
            let actual   = images[1].pixelColor(x, y)
            Swag.require(actual.r == expected.r and
                         actual.g == expected.g and
                         actual.b == expected.b and
                         actual.a == 255)
        }
    }
}

// Vertical two-stop gradients sample once per row while preserving Alpha blending and clipping.
#test
{
    let brush = Brush.createLinearGradient(0, 1, 0, 4, Color.fromArgb(96_u8, Argb.Red), Color.fromArgb(192_u8, Argb.Blue), .Repeat)
    var cpu: RenderCpu
    cpu.begin(7, 5)
    let renderer: IRenderer = ref cpu
    defer renderer.end()

    var images: [2] Image
    for index in images.count
    {
        var painter = Painter.create(renderer)
        painter.begin()
        painter.setColorMaskFull()
        painter.clear(Color.fromRgb(73, 21, 131))
        painter.setBlendingMode(.Alpha)
        if index
        {
            painter.setColorMaskColor()
        }

        painter.setClippingRect({1, 1, 5, 3})
        painter.fillRect({0, 0, 7, 5}, brush)
        painter.end()
        expect renderer.draw(ref painter)
        images[index] = cpu.surfaceImage()
    }

    for y in images[0].height
    {
        for x in images[0].width
        {
            let expected = images[0].pixelColor(x, y)
            let actual   = images[1].pixelColor(x, y)
            Swag.require(actual.r == expected.r and
                         actual.g == expected.g and
                         actual.b == expected.b and
                         actual.a == 255)
        }
    }
}

// An aligned RGBA texture must blend the same bytes under a scissor as the full-mask path.
#test
{
    var source = Image.create(7, 5, .RGBA8)
    for y in source.height
    {
        for x in source.width
        {
            let pixel = source.pixels.storage() + cast(u64, ((source.height - y - 1) * source.rowStride + x * 4))
            pixel[0] = cast(u8, x * 37)
            pixel[1] = cast(u8, y * 51)
            pixel[2] = 29
            pixel[3] = cast(u8, (x * 255 / 6))
        }
    }

    var cpu: RenderCpu
    cpu.begin(11, 9)
    let renderer: IRenderer = ref cpu
    defer renderer.end()
    var texture = renderer.addImage(source)
    defer renderer.removeTexture(ref texture)

    var images: [2] Image
    for i in images.count
    {
        var painter = Painter.create(renderer)
        painter.begin()
        painter.setColorMaskFull()
        painter.clear(Color.fromRgb(73, 21, 131))
        if i
        {
            painter.setColorMaskColor()
        }

        painter.setClippingRect({3, 2, 6, 5})
        painter.drawTexture({2, 2, 7, 5}, texture)
        painter.end()
        expect renderer.draw(ref painter)
        images[i] = cpu.surfaceImage()
    }

    for byte, index in images[0].pixels
    {
        Swag.require(byte == images[1].pixels[index])
    }
}

// Scissor and stencil clipping both reject pixels outside their active region.
#test
{
    var painter: Painter
    painter.begin()
    painter.setColorMaskFull()
    painter.clear(Color.fromArgb(Argb.Zero))
    painter.setClippingRect({2, 2, 8, 8})
    painter.startClippingRegion()
    painter.fillRect({4, 0, 4, 12}, Color.fromArgb(Argb.White))
    painter.endClippingRegion()
    painter.fillRect({0, 0, 12, 12}, Color.fromArgb(Argb.DodgerBlue))
    painter.resetClippingRegion()
    painter.resetClippingRect()
    painter.end()

    let image = renderCpu(12, 12, ref painter)
    assertPixel(image, 1, 5, Argb.Zero)
    assertPixel(image, 3, 5, Argb.Zero)
    assertPixel(image, 5, 5, Argb.DodgerBlue)
    assertPixel(image, 9, 5, Argb.Zero)
}

// A borrowed texture draws and reads the caller's bytes without allowing updates.
#test
{
    let source = Image.create(1, 1, .RGBA8, [34_u8, 79, 212, 255])
    var cpu: RenderCpu
    cpu.begin(4, 4)
    let render: IRenderer = ref cpu
    defer render.end()
    var texture = cpu.addBorrowedImage(ref source)
    const Other = [99_u8, 85, 76, 255]
    Swag.require(texture.isValid() and not render.updateTexture(texture, Other))
    let pixels = render.readTexturePixels(texture, .RGBA8)
    Swag.require(Slice.equals(pixels.toSlice(), source.pixels.toSlice()))

    var painter = Painter.create(render)
    painter.begin()
    painter.setColorMaskFull()
    painter.clear(Color.fromArgb(Argb.Black))
    painter.setColorMaskColor()
    painter.drawTexture({0, 0, 4, 4}, texture)
    painter.end()
    expect render.draw(ref painter)
    assertPixel(cpu.surfaceImage(), 2, 2, Color.fromRgb(34, 79, 212))

    render.removeTexture(ref texture)
    Swag.require(source.pixelColor(0, 0) == Color.fromRgb(34, 79, 212))
}

// Removing a texture can move the last entry. Each surviving handle keeps its pixels.
#test
{
    let red    = Image.create(1, 1, .RGBA8, [255_u8, 0, 0, 255])
    let green  = Image.create(1, 1, .RGBA8, [0_u8, 255, 0, 255])
    let blue   = Image.create(1, 1, .RGBA8, [0_u8, 0, 255, 255])
    var cpu:      RenderCpu
    let renderer: IRenderer = ref cpu
    var first  = cpu.addBorrowedImage(ref red)
    let second = cpu.addBorrowedImage(ref green)
    let third  = cpu.addBorrowedImage(ref blue)
    renderer.removeTexture(ref first)
    let fourth = cpu.addBorrowedImage(ref red)

    let secondPixels = renderer.readTexturePixels(second, .RGBA8)
    let thirdPixels  = renderer.readTexturePixels(third, .RGBA8)
    let fourthPixels = renderer.readTexturePixels(fourth, .RGBA8)
    Swag.require(Slice.equals(secondPixels.toSlice(), green.pixels.toSlice()))
    Swag.require(Slice.equals(thirdPixels.toSlice(), blue.pixels.toSlice()))
    Swag.require(Slice.equals(fourthPixels.toSlice(), red.pixels.toSlice()))
}

// The grayscale downscaler keeps the same quantized RGB interpolation.
#test
{
    var gray = Image.create(201, 149, .Gray8)
    for y in gray.height
    {
        for x in gray.width
        {
            gray.pixels[y * gray.width + x] = cast(u8, (x * 13 + y * 37 + x * y) & 255)
        }
    }

    let rgb = gray.convertedTo(.RGB8)
    var cpu: RenderCpu
    cpu.begin(121, 83)
    let render: IRenderer = ref cpu
    defer render.end()

    var results: [2] Image
    for index in results.count
    {
        let source  = index == 0 ? ref gray : ref rgb
        var texture = cpu.addBorrowedImage(source)
        var painter = Painter.createScanline(ref cpu)
        painter.begin()
        painter.setColorMaskFull()
        painter.clear(Color.fromRgb(81, 90, 45))
        painter.setColorMaskColor()
        painter.setInterpolationMode(.Linear)
        painter.drawTexture({0.375, 0.25, 119.75, 81.625}, texture)
        painter.end()
        expect render.draw(ref painter)
        results[index] = cpu.surfaceImage()
        render.removeTexture(ref texture)
    }

    Swag.require(Slice.equals(results[0].pixels.toSlice(), results[1].pixels.toSlice()))
}

// Each SIMD bilinear lane selects and quantizes its own four texels.
#test
{
    const Samples = [11_u8, 25, 40, 21, 90, 45, 67, 76, 220, 78, 109, 205,
                     7, 14, 30, 55, 72, 46, 63, 125, 195, 101, 54, 240]
    let image    = Image.create(3, 2, .BGRA8, Samples)
    let x        = cast(Math.Simd.F32x4, [-0.5_f32, 0.375, 1.5, 2.5])
    let y        = cast(Math.Simd.F32x4, [0.25_f32, 0.875, 0.0, 1.5])
    let actual   = cast #bit(Math.Simd.U32x4, RasterState.sampleBilinearTexels4(ref image, x, y))
    let expected = cast(Math.Simd.U32x4, [0x2E201008, 0x2E311F26, 0xB63A4985, 0xCD6D4EDC])
    Swag.require(Math.Simd.allTrue(actual == expected))
}

// Wide RGB-only blend spans keep the same texel and compositing rounding as narrow spans.
#test
{
    const Pixels = [255_u8, 131, 43, 0, 79, 45, 205, 127, 198, 158, 36, 255,
                    31, 206, 210, 0, 90, 43, 89, 46, 156, 71, 240, 218]
    let source     = Image.create(3, 2, .RGBA8, Pixels)
    let background = Color.fromArgb(231_u8, 140, 70, 193)
    var cpu: RenderCpu
    cpu.begin(47, 29)
    let renderer: IRenderer = ref cpu
    var texture = cpu.addBorrowedImage(ref source)
    defer renderer.removeTexture(ref texture)
    defer renderer.end()

    for mode in [BlendingMode.Multiply, .Screen, .Hue, .Saturation, .Color, .Luminosity]
    {
        var images: [2] Image
        for index in images.count
        {
            var painter = Painter.createScanline(ref cpu)
            painter.begin()
            painter.setColorMaskFull()
            painter.clear(background)
            painter.setColorMaskColor()
            painter.setAntialiased(false)
            painter.setInterpolationMode(.Linear)
            painter.setBlendingMode(mode)
            let placement = Math.Rectangle{0.375, 0.25, 45.75, 27.125}
            if index == 0
            {
                painter.drawTexture(placement, texture)
            }
            else
            {
                for x in 47
                {
                    painter.pushClippingRect({cast(f32, x), 0, 1, 29})
                    painter.drawTexture(placement, texture)
                    painter.popClippingRect()
                }
            }

            painter.end()
            expect renderer.draw(ref painter)
            images[index] = cpu.surfaceImage()
        }

        Swag.require(Slice.equals(images[0].pixels.toSlice(), images[1].pixels.toSlice()))
        Swag.require(images[0].pixelColor(1, 10) == background)
        Swag.require(images[0].pixelColor(31, 10).a == background.a)
    }
}

// A linearly sampled texture multiplies its source alpha by stencil coverage.
#test
{
    const Texels = [240_u8, 120, 80, 128, 240, 120, 80, 128,
                    240, 120, 80, 128, 240, 120, 80, 128]
    let source = Image.create(2, 2, .RGBA8, Texels)
    var cpu: RenderCpu
    cpu.begin(16, 12)
    let render: IRenderer = ref cpu
    var texture = render.addImage(source)
    defer render.removeTexture(ref texture)
    defer render.end()

    var painter = Painter.createScanline(ref cpu)
    painter.begin()
    painter.setColorMaskFull()
    painter.clear(Color.fromArgb(Argb.Black))
    painter.setColorMaskColor()
    painter.setAntialiased(false)
    painter.startClippingRegion()
    painter.fillRect({4, 0, 8, 12}, Color.fromArgb(128_u8, 255, 255, 255))
    painter.endClippingRegion()
    painter.setInterpolationMode(.Linear)
    painter.drawTexture({0, 0, 16, 12}, texture)
    painter.resetClippingRegion()
    painter.end()
    expect render.draw(ref painter)

    let image = cpu.surfaceImage()
    assertPixel(image, 1, 3, Argb.Black)
    assertPixel(image, 6, 3, Color.fromRgb(60, 30, 20))
    assertPixel(image, 6, 9, Color.fromRgb(60, 30, 20))
    assertPixel(image, 14, 9, Argb.Black)
}

// A replacement region clears the old footprint even when the new scissor excludes it.
#test
{
    var painter: Painter
    painter.begin()
    painter.setColorMaskFull()
    painter.clear(Color.fromArgb(Argb.Zero))
    painter.startClippingRegion()
    painter.fillRect({1, 1, 4, 8}, Color.fromArgb(Argb.White))
    painter.endClippingRegion()

    painter.setClippingRect({6, 0, 6, 10})
    painter.startClippingRegion()
    painter.fillRect({7, 2, 4, 6}, Color.fromArgb(Argb.White))
    painter.endClippingRegion()
    painter.resetClippingRect()
    painter.fillRect({0, 0, 12, 10}, Color.fromArgb(Argb.Red))
    painter.end()

    let image = renderCpu(12, 10, ref painter)
    assertPixel(image, 2, 5, Argb.Zero)
    assertPixel(image, 8, 5, Argb.Red)
}

// The CPU backend executes nested targets with stable texture handles.
#test
{
    var renderer: RenderCpu
    let render:   IRenderer = ref renderer
    var outer = render.createRenderTarget(12, 12)
    defer render.deleteRenderTarget(ref outer)
    var inner = render.createRenderTarget(4, 4)
    defer render.deleteRenderTarget(ref inner)

    var painter: Painter
    painter.begin()
    painter.bindRenderTarget(ref outer)
    painter.setColorMaskFull()
    painter.clear(Color.fromArgb(Argb.Black))
    painter.bindRenderTarget(ref inner)
    painter.setColorMaskFull()
    painter.clear(Color.fromArgb(Argb.Red))
    painter.unbindRenderTarget()
    painter.setBlendingMode(.Copy)
    painter.drawTexture({4, 4, 4, 4}, inner.colorBuffer)
    painter.unbindRenderTarget()
    painter.end()
    expect render.draw(ref painter)

    let image = render.readRenderTarget(ref outer, 0, 0, 12, 12)
    assertPixel(image, 2, 2, Argb.Black)
    assertPixel(image, 5, 5, Argb.Red)
}

// paintAlpha replays geometry into alpha after overlap-safe color rendering.
#test
{
    var renderer: RenderCpu
    let render:   IRenderer = ref renderer
    var target = render.createRenderTarget(32, 32)
    defer render.deleteRenderTarget(ref target)

    var path: LinePath
    path.start(4, 16)
    path.lineTo(28, 16)
    var pen = Pen.createSolid(Color.fromArgb(Argb.Gold), 8)
    pen.begCapStyle = .Round
    pen.endCapStyle = .Round

    var painter: Painter
    painter.begin()

    // Geometry recorded before the target bind belongs to the parent surface. Replaying it
    // into the target's alpha pass would turn untouched transparent pixels opaque.
    painter.fillRect(0, 0, 32, 32, Color.fromArgb(Argb.White))
    painter.bindRenderTarget(ref target, true)
    painter.setColorMaskFull()
    painter.clear(Color.fromArgb(Argb.Zero))
    painter.setColorMaskColor()
    painter.setAntialiased(true)
    painter.drawPath(ref path, pen)
    painter.unbindRenderTarget()
    painter.end()
    expect render.draw(ref painter)

    let image = render.readRenderTarget(ref target, 0, 0, 32, 32)
    let hit   = image.pixelColor(16, 16)
    Swag.require(hit.r == 255 and hit.g > 200 and hit.a == 255)
    Swag.require(image.pixelColor(16, 2).a == 0)
}

// Alpha replay preserves translucent coverage rather than multiplying it by itself.
#test
{
    var renderer: RenderCpu
    let render:   IRenderer = ref renderer
    var target = render.createRenderTarget(8, 8)
    defer render.deleteRenderTarget(ref target)
    var painter = Painter.create(render)
    painter.begin()
    painter.bindRenderTarget(ref target, paintAlpha: true)
    painter.setColorMaskFull()
    painter.clear(Argb.Zero)
    painter.setColorMaskColor()
    painter.setBlendingMode(.Alpha)
    painter.fillRect(0, 0, 8, 8, Color.fromArgb(128_u8, Argb.White))
    painter.unbindRenderTarget()
    painter.end()
    expect render.draw(ref painter)
    let image = render.readRenderTarget(ref target, 0, 0, 8, 8)
    Swag.require(image.pixelColor(4, 4).a == 128)
}

// Alpha replay honours the clipping rectangle the color pass was cut by: a clipped mark leaves
// neither color nor coverage, or a fading layer composites a dark rim where the clip fell.
#test
{
    var renderer: RenderCpu
    let render:   IRenderer = ref renderer
    var target = render.createRenderTarget(8, 8)
    defer render.deleteRenderTarget(ref target)
    var painter = Painter.create(render)
    painter.begin()
    painter.bindRenderTarget(ref target, paintAlpha: true)
    painter.setColorMaskFull()
    painter.clear(Argb.Zero)
    painter.setColorMaskColor()
    painter.setBlendingMode(.Alpha)
    painter.setClippingRect({2, 2, 4, 4})
    painter.fillRect(0, 0, 8, 8, Color.fromArgb(Argb.White))
    painter.resetClippingRect()
    painter.unbindRenderTarget()
    painter.end()
    expect render.draw(ref painter)
    let image = render.readRenderTarget(ref target, 0, 0, 8, 8)
    Swag.require(image.pixelColor(4, 4).a == 255)
    Swag.require(image.pixelColor(0, 0).a == 0)
    Swag.require(image.pixelColor(7, 4).a == 0)
}

// The built-in blur program is interpreted directly by the CPU backend.
#test
{
    var source = Image.create(9, 9, .BGRA8)
    source.clear()
    let white = source.pixels.storage() + cast(u64, ((source.height - 4 - 1) * source.rowStride + 4 * source.bytesPerPixel))
    white[0], white[1], white[2], white[3] = 255

    var renderer: RenderCpu
    let render:   IRenderer = ref renderer
    var texture = render.addImage(source)
    defer render.removeTexture(ref texture)
    var target = render.createRenderTarget(9, 9)
    defer render.deleteRenderTarget(ref target)

    var painter: Painter
    painter.begin()
    painter.bindRenderTarget(ref target)
    painter.setBlurShader(0, 2)
    painter.setBlendingMode(.Copy)
    painter.setColorMaskFull()
    painter.clear(Color.fromArgb(Argb.Zero))
    painter.drawTexture({0, 0, 9, 9}, texture)
    painter.setDefaultShader()
    painter.unbindRenderTarget()
    painter.end()
    expect render.draw(ref painter)

    let image = render.readRenderTarget(ref target, 0, 0, 9, 9)
    Swag.require(image.pixelColor(4, 4).a > 0)
    Swag.require(image.pixelColor(3, 4).a > 0)
    Swag.require(image.pixelColor(4, 3).a == 0)
}

// Clear obeys the command-stream scissor and channel mask, as glClear does.
#test
{
    var painter: Painter
    painter.begin()
    painter.setColorMaskFull()
    painter.clear(Color.fromArgb(Argb.Blue))
    painter.setClippingRect({2, 2, 4, 4})
    painter.setColorMask(true, false, false, false)
    painter.clear(Color.fromArgb(Argb.Yellow))
    painter.resetClippingRect()
    painter.end()

    let image = renderCpu(8, 8, ref painter)
    assertPixel(image, 1, 3, Argb.Blue)
    assertPixel(image, 3, 3, Color.fromArgb(255_u8, 255_u8, 0_u8, 255_u8))
}

// Packed clear and solid spans preserve masked channels through their non-vector tail.
#test
{
    var painter: Painter
    painter.begin()
    painter.setColorMaskFull()
    painter.clear(Color.fromArgb(37_u8, 10_u8, 20_u8, 30_u8))
    painter.setColorMaskColor()
    painter.clear(Color.fromArgb(200_u8, 90_u8, 80_u8, 70_u8))
    painter.setColorMaskAlpha()
    painter.fillRect({1, 0, 7, 3}, Color.fromArgb(Argb.White))
    painter.end()

    let image = renderCpu(9, 3, ref painter)
    for y in 3
    {
        assertPixel(image, 0, y, Color.fromArgb(37_u8, 90_u8, 80_u8, 70_u8))
        for var x = 1; x < 8; x += 1
        {
            assertPixel(image, x, y, Color.fromArgb(255_u8, 90_u8, 80_u8, 70_u8))
        }

        assertPixel(image, 8, y, Color.fromArgb(37_u8, 90_u8, 80_u8, 70_u8))
    }
}

// Gradients stay in painter space while geometry follows the model transform.
#test
{
    let brush = Brush.createLinearGradient(0, 0, 8, 0, Color.fromArgb(Argb.Red), Color.fromArgb(Argb.Blue))
    var painter: Painter
    painter.begin()
    painter.setColorMaskFull()
    painter.clear(Color.fromArgb(Argb.Zero))
    painter.translateTransform(2, 1)
    painter.fillRect({0, 0, 8, 4}, brush)
    painter.end()

    let image = renderCpu(12, 8, ref painter)
    assertPixel(image, 1, 2, Argb.Zero)
    let left  = image.pixelColor(2, 2)
    let right = image.pixelColor(9, 2)
    Swag.require(left.r > left.b)
    Swag.require(right.b > right.r)
}

// Long stop lists retain the first color at a hard stop and the last color immediately after it.
#test
{
    var short = Brush.createLinearGradient(0.5, 0, 64.5, 0, Argb.Red, Argb.Blue)
    short.addGradientStop(0.5, Argb.Red)
    short.addGradientStop(0.5, Argb.Blue)

    var long = short
    for _ in 32
    {
        long.addGradientStop(0.5, Argb.Blue)
    }

    var unsorted = long
    unsorted.gradientStops.add({0.375, Color.fromArgb(Argb.Green)})

    for paint in [short, long, unsorted]
    {
        var painter: Painter
        painter.begin()
        painter.setColorMaskFull()
        painter.clear(Color.fromArgb(Argb.Zero))
        painter.fillRect({0, 0, 64, 4}, deref paint)
        painter.end()

        let image = renderCpu(64, 4, ref painter)
        for x in 33
        {
            assertPixel(image, cast(s32, x), 1, Argb.Red)
        }

        for x in 33 until 64
        {
            assertPixel(image, cast(s32, x), 1, Argb.Blue)
        }
    }
}

// Two unsorted gradient stops preserve the search path's endpoint colors.
#test
{
    var paint = Brush.createLinearGradient(0.5, 0, 4.5, 0, Argb.Red, Argb.Blue)
    paint.gradientStops[0].offset = 0.75
    paint.gradientStops[1].offset = 0.25

    var painter: Painter
    painter.begin()
    painter.setColorMaskFull()
    painter.clear(Color.fromArgb(Argb.Zero))
    painter.fillRect({0, 0, 5, 2}, paint)
    painter.end()

    let image = renderCpu(5, 2, ref painter)
    for x in 4
    {
        assertPixel(image, cast(s32, x), 0, Argb.Red)
    }

    assertPixel(image, 4, 0, Argb.Blue)
}

// A zero-length linear gradient uses its first stop across packed spans and their tails.
#test
{
    let paint = Brush.createLinearGradient(7, 5, 7, 5, Argb.Red, Argb.Blue, .Mirror)
    var painter: Painter
    painter.begin()
    painter.setColorMaskFull()
    painter.clear(Color.fromArgb(Argb.Black))
    painter.setColorMaskColor()
    painter.fillRect({1, 2, 23, 9}, paint)
    painter.end()

    let image = renderCpu(26, 13, ref painter)
    for y in 2 until 11
    {
        for x in 1 until 24
        {
            assertPixel(image, cast(s32, x), cast(s32, y), Argb.Red)
        }
    }
}

// Parallel color-only gradient spans match scalar blending over an opaque target.
#[Swag.TestTag("parallel")]
#test
{
    let workers = Swag.workerCount()
    Swag.setWorkerCount(4)
    defer Swag.setWorkerCount(workers)

    let first = Color.fromArgb(0x4267_B431_u32)
    let last  = Color.fromArgb(0xC80E_2DDE_u32)
    var paints: [3] Brush = [
        Brush.createLinearGradient(6.25, 4.75, 24.5, 15.25, first, last, .Repeat),
        Brush.createRadialGradient(33.75, 10.25, 9.125, first, last, .Mirror),
        Brush.createSweepGradient(45.625, 17.375, first, last, .Clamp)]
    for ref paint in paints
    {
        paint.setOpacity(173)
        paint.addGradientStop(0.375, Color.fromArgb(0xA018_A884_u32))

        if paint.type == .RadialGradient
        {
            paint.multiplyTint(Color.fromArgb(0xE8B2_D584_u32))
        }
    }

    var images: [2] Image
    for scalar in 2
    {
        var painter: Painter
        painter.begin()
        painter.setColorMaskFull()
        painter.clear(Color.fromArgb(0xFF20_3040_u32))
        if not scalar
        {
            painter.setColorMaskColor()
        }

        painter.setClippingRect({9, 15, 195, 96})
        painter.scaleTransform(3)
        painter.translateTransform(0.25, 0.375)
        for ref paint, index in paints
        {
            let y = 5.125 + cast(f32, index) * 6.5
            painter.fillRect({4.125, y, 63.375, 9.25}, deref paint)

            var path: LinePath
            path.start(7.125, y + 2.25)
            path.bezierTo(61.125, y + 11.125, 21.25, y - 4, 51.625, y + 24.75)
            path.lineTo(8.375, y + 12.625)
            path.close()
            painter.fillPath(ref path, deref paint)
        }

        painter.end()
        images[scalar] = renderCpu(219, 129, ref painter)
    }

    Swag.require(images[0].isValid() and images[1].isValid())
    Swag.require(images[0].pixelColor(60, 30).argb != 0xFF20_3040)
    Swag.require(images[0].pixelColor(0, 30).argb == 0xFF20_3040)
    Swag.require(Memory.compare(images[0].pixels.storage(), images[1].pixels.storage(), images[0].pixels.count) == 0)
}

// Consecutive overlapping gradient draws keep painter order on both sides of a clip change.
#[Swag.TestTag("parallel")]
#test
{
    let workers = Swag.workerCount()
    defer Swag.setWorkerCount(workers)

    let red   = Color.fromArgb(0x60E3_3C34_u32)
    let blue  = Color.fromArgb(0x800C_58C8_u32)
    let green = Color.fromArgb(0x48B4_E66B_u32)
    let fills = [Brush.createLinearGradient(5, 3, 95, 55, red, blue, .Repeat),
                 Brush.createRadialGradient(73, 37, 59, blue, green, .Mirror),
                 Brush.createSweepGradient(53, 40, green, red, .Clamp)]
    var painter: Painter
    painter.begin()
    painter.setColorMaskFull()
    painter.clear(Color.fromArgb(Argb.Black))
    painter.setColorMaskColor()

    for layer in 2
    {
        if layer
        {
            painter.setClippingRect(10, 17, 109, 68)
        }

        for i in 37
        {
            let x = 6.0 + cast(f32, i % 7) * 4.0
            let y = 3.0 + cast(f32, i % 11) * 3.0
            painter.fillRect(x, y, 101, 54, fills[(layer + i) % fills.count])
        }
    }

    painter.resetClippingRect()
    painter.fillRect(0, 0, 5, 5, Color.fromArgb(Argb.White))
    painter.end()

    let commands = painter.commandBuffer.toSlice()
    var index, pairs, longest: u64
    while index + 1 < commands.count
    {
        if commands[index].op is .BindTexture0 and commands[index + 1].op is .DrawTriangles
        {
            index   += 2
            pairs   += 1
            longest = Math.max(longest, pairs)
        }
        else
        {
            index += 1
            pairs = 0
        }
    }

    Swag.require(longest == 37)

    Swag.setWorkerCount(1)
    let serial = renderCpu(137, 94, ref painter)
    Swag.setWorkerCount(4)
    let parallelImage = renderCpu(137, 94, ref painter)
    assertPixel(parallelImage, 2, 2, Argb.White)
    Swag.require(parallelImage.pixelColor(60, 55).argb != Argb.Black)
    Swag.require(Memory.compare(parallelImage.pixels.storage(), serial.pixels.storage(), serial.byteCount) == 0)
}

// Replaying successive strokes across row bands preserves blending order and clip changes.
#[Swag.TestTag("parallel")]
#test
{
    let workers = Swag.workerCount()
    defer Swag.setWorkerCount(workers)

    let colors = [Color.fromArgb(0x26E3_3C34_u32), Color.fromArgb(0x300C_58C8_u32),
                  Color.fromArgb(0x18B4_E66B_u32)]
    var painter: Painter
    painter.begin()
    painter.setColorMaskFull()
    painter.clear(Color.fromArgb(Argb.Black))
    painter.setColorMaskColor()
    for layer in 2
    {
        if layer
        {
            painter.setClippingRect(28, 19, 83, 87)
        }

        for i in 72
        {
            let x = 8.0 + cast(f32, i % 13) * 0.375
            var path: LinePath
            path.start(x, 6.25)
            for segment in 20
            {
                let y = 11.5 + cast(f32, segment) * 4.875
                path.bezierTo(x + 2.5, y, 132.25, y - 6, 132.25, y + 6)
            }

            painter.drawPath(ref path, colors[(layer + i) % colors.count], 2.25)
        }
    }

    painter.end()
    let commands = painter.commandBuffer.toSlice()
    var index, draws, vertices, qualifyingGroups: u64
    while index + 2 < commands.count
    {
        let draw = ref commands[index + 1]
        if commands[index].op is .StartNoOverlap and
           draw.op is .DrawTriangles and
           commands[index + 2].op is .StopNoOverlap
        {
            index    += 3
            draws    += 1
            vertices += draw.drawTriangles.count
            continue
        }

        if draws >= 64 and vertices >= 24 * 1024
        {
            qualifyingGroups += 1
        }

        index    += 1
        draws    = 0
        vertices = 0
    }

    if draws >= 64 and vertices >= 24 * 1024
    {
        qualifyingGroups += 1
    }

    Swag.require(qualifyingGroups == 2)

    Swag.setWorkerCount(1)
    let serial = renderCpu(160, 128, ref painter)
    Swag.setWorkerCount(4)
    let parallelImage = renderCpu(160, 128, ref painter)
    assertPixel(parallelImage, 150, 124, Argb.Black)
    Swag.require(parallelImage.pixelColor(70, 53).argb != Argb.Black)
    Swag.require(Memory.compare(parallelImage.pixels.storage(), serial.pixels.storage(), serial.byteCount) == 0)
}

// A zero scale collapses geometry instead of being treated as an identity transform.
#test
{
    var painter: Painter
    painter.begin()
    painter.setColorMaskFull()
    painter.clear(Color.fromArgb(Argb.Zero))

    painter.scaleTransform(0)
    painter.fillRect({1, 1, 2, 2}, Color.fromArgb(Argb.Red))
    painter.resetTransform()

    painter.scaleTransform(0, 0)
    painter.fillRect({5, 5, 2, 2}, Color.fromArgb(Argb.Blue))
    painter.end()

    let image = renderCpu(8, 8, ref painter)
    assertPixel(image, 1, 1, Argb.Zero)
    assertPixel(image, 5, 5, Argb.Zero)
}

// mapOver keeps one gradient continuous across separately painted shapes.
#test
{
    var brush = Brush.createLinearGradient(0, 0, 16, 0, Color.fromArgb(Argb.Red), Color.fromArgb(Argb.Blue))
    brush.mapOver({0, 0, 16, 8})

    var joinedPainter: Painter
    joinedPainter.begin()
    joinedPainter.setColorMaskFull()
    joinedPainter.clear(Color.fromArgb(Argb.Zero))
    joinedPainter.fillRect({0, 0, 8, 8}, brush)
    joinedPainter.fillRect({8, 0, 8, 8}, brush)
    joinedPainter.end()

    var wholePainter: Painter
    wholePainter.begin()
    wholePainter.setColorMaskFull()
    wholePainter.clear(Color.fromArgb(Argb.Zero))
    wholePainter.fillRect({0, 0, 16, 8}, brush)
    wholePainter.end()

    let joined = renderCpu(16, 8, ref joinedPainter)
    let whole  = renderCpu(16, 8, ref wholePainter)
    for y in 8
    {
        for x in 16
        {
            Swag.require(joined.pixelColor(x, y) == whole.pixelColor(x, y))
        }
    }
}

// The built-in resolve shader averages each supersampling block and returns straight alpha.
#test
{
    var source = Image.create(4, 4, .BGRA8)
    for y in 4
    {
        for x in 4
        {
            let pixel = source.pixels.storage() + cast(u64, ((3 - y) * source.rowStride + x * source.bytesPerPixel))
            if x < 2
            {
                let value: u8 = ((x + y) & 1) != 0 ? 255 : 0
                pixel[0], pixel[1], pixel[2] = value
            }
            else
            {
                pixel[0] = 255
                pixel[1] = 0
                pixel[2] = 0
            }

            pixel[3] = 255
        }
    }

    var renderer: RenderCpu
    let render:   IRenderer = ref renderer
    var texture = render.addImage(source)
    defer render.removeTexture(ref texture)
    var target = render.createRenderTarget(2, 2)
    defer render.deleteRenderTarget(ref target)

    var painter: Painter
    painter.begin()
    painter.bindRenderTarget(ref target)
    painter.setResolveShader(2)
    painter.setColorMaskFull()
    painter.setBlendingMode(.Copy)
    painter.drawTexture({0, 0, 2, 2}, {0, 0, 4, 4}, texture)
    painter.setDefaultShader()
    painter.unbindRenderTarget()
    painter.end()
    expect render.draw(ref painter)

    let image = render.readRenderTarget(ref target, 0, 0, 2, 2)
    let gray  = image.pixelColor(0, 0)
    Swag.require(gray.r >= 127 and gray.r <= 128 and gray.g == gray.r and gray.b == gray.r and gray.a == 255)
    assertPixel(image, 1, 0, Argb.Blue)
}

// A band-split rasterization stays seamless.
//
// A draw whose bounds are large enough is rasterized in horizontal row bands spread over the
// job pool, so the same scene must come out identical whether or not it was split. A target
// narrow enough to stay under the band threshold gives the serial reference at the same
// height, so the comparison spans every band boundary: a dropped seam row, a doubly blended
// one, or an overlap scratch plane reset over the wrong rows all break it.
#test
{
    // Compile-time execution keeps every partition on the calling thread, so the band split
    // is only reachable in a process that actually runs workers.
    let savedWorkers = Swag.workerCount()
    defer Swag.setWorkerCount(savedWorkers)
    Swag.setWorkerCount(4)
    if Swag.workerCount() < 2
    {
        return
    }

    const Height = 512
    const Narrow = 8     // Columns the two renders have in common, and the serial width.
    const Wide   = 1024

    // Drawn once, rasterized into both targets: the geometry is in device pixels, so a pixel
    // of one render addresses the very same shape samples as that pixel of the other. The
    // rounded corners and the two overlapping translucent paths make the shared columns carry
    // per-row coverage rather than one flat color.
    var painter: Painter
    painter.begin()
    painter.setColorMaskFull()
    painter.clear(Color.fromArgb(255_u8, 0_u8, 0_u8, 0_u8))
    painter.fillRect(0, 0, 1024.0, 512.0, Color.fromArgb(128_u8, 255_u8, 0_u8, 0_u8))
    painter.fillRoundRect(0, 0, 960.0, 480.0, 24, 24, Color.fromArgb(128_u8, 0_u8, 255_u8, 0_u8))
    painter.fillRoundRect(0, 16, 900.0, 460.0, 40, 40, Color.fromArgb(96_u8, 0_u8, 0_u8, 255_u8))
    for i in 160
    {
        painter.fillRect(1, cast(f32, (i * 79) % Height), 12, 5, Color.fromArgb(80_u8, 153_u8, 222_u8, 118_u8))
    }

    var path: LinePath
    path.start(3.25, 4)
    path.lineTo(7, 490)
    path.lineTo(920, 18)
    path.lineTo(4.1, 300)
    painter.drawPath(ref path, Pen.createSolid(Color.fromArgb(176_u8, 239_u8, 152_u8, 52_u8), 9))
    painter.end()

    let serial = renderCpu(Narrow, Height, ref painter)
    let banded = renderCpu(Wide, Height, ref painter)
    assertImage(serial, Narrow, Height, .BGRA8)
    assertImage(banded, Wide, Height, .BGRA8)

    for y in Height
    {
        for x in Narrow
        {
            Swag.require(serial.pixelColor(x, y) == banded.pixelColor(x, y))
        }
    }
}

// A circle about (50, 50) of radius 40, walked clockwise or anticlockwise in page space.
func circlePathList(anticlockwise: bool)->LinePathList
{
    var result: #returntype
    with let path = result.newPath()
    {
        .start(90, 50)
        if anticlockwise
        {
            .bezierTo(50, 10, 90, 27.908, 72.092, 10)
            .bezierTo(10, 50, 27.908, 10, 10, 27.908)
            .bezierTo(50, 90, 10, 72.092, 27.908, 90)
            .bezierTo(90, 50, 72.092, 90, 90, 72.092)
        }
        else
        {
            .bezierTo(50, 90, 90, 72.092, 72.092, 90)
            .bezierTo(10, 50, 27.908, 90, 10, 72.092)
            .bezierTo(50, 10, 10, 27.908, 27.908, 10)
            .bezierTo(90, 50, 72.092, 10, 90, 27.908)
        }

        .close()
    }

    return result
}

// A ruled fill does not depend on the direction its contour runs: a lone anticlockwise contour
// gets the same antialiased edge as the clockwise one, not a hard edge a band further out.
#test
{
    var images: [2] Image
    for anticlockwise, index in [false, true]
    {
        var circle = circlePathList(anticlockwise)
        var painter: Painter
        painter.begin()
        painter.setColorMaskFull()
        painter.clear(Color.fromArgb(Argb.White))
        painter.fillPath(ref circle, Color.fromArgb(Argb.Blue), PathFillRule.NonZero)
        painter.end()
        images[index] = renderCpu(100, 100, ref painter)
    }

    // The edge, where the circle runs diagonally, is a ramp on both.
    var soft = 0
    for y in 21 to 23
    {
        for x in 77 to 79
        {
            let clockwise     = images[0].pixelColor(x, y)
            let anticlockwise = images[1].pixelColor(x, y)
            Swag.require(Math.abs(cast(s32, clockwise.r) - cast(s32, anticlockwise.r)) <= 1)
            if anticlockwise.r > 20 and anticlockwise.r < 235
            {
                soft += 1
            }
        }
    }

    Swag.require(soft >= 2)
}

// Captured device-space f32 coordinates freeze the one-ulp asymmetry independently of
// transforms, tessellation, SVG parsing, and the compiler's floating-point policy.
const SharedEdgeA = Math.Vector2{cast #bit (f32, 1096403587_u32), cast #bit (f32, 1096403585_u32)}
const SharedEdgeB = Math.Vector2{cast #bit (f32, 1099362556_u32), cast #bit (f32, 1093586878_u32)}
const SharedEdgeC = Math.Vector2{cast #bit (f32, 1106488610_u32), cast #bit (f32, 1106488610_u32)}
const SharedEdgeD = Math.Vector2{cast #bit (f32, 1093586879_u32), cast #bit (f32, 1099362556_u32)}

private func checkSharedEdge(mode: s32)
{
    const Source   = Color.fromArgb(128_u8, 255_u8, 0_u8, 0_u8)
    const Expected = Color.fromArgb(255_u8, 128_u8, 0_u8, 0_u8)
    var cpu:      RenderCpu
    let renderer: IRenderer = ref cpu
    renderer.init()
    cpu.begin(40, 40)
    defer renderer.end()

    var texel = Image.create(1, 1, .RGBA8)
    texel.fill(Source)
    var texture = renderer.addImage(texel)
    defer renderer.removeTexture(ref texture)

    var brush = Brush.createSolid(Source)
    if mode >= 3
    {
        brush = Brush.createTexture(texture)
        if mode == 3
        {
            brush.uvMode = .FillSubRect
            brush.uvRect = {0, 0, 1, 1}
        }
    }

    var painter = Painter.create(renderer)
    painter.begin()
    painter.setColorMaskFull()
    painter.clear(Color.fromRgb(0, 0, 0))
    painter.setBlendingMode(.Alpha)
    if mode != 2 and mode != 4
    {
        painter.setColorMaskColor()
    }

    painter.setAntialiased(false)
    painter.setInterpolationMode(.Pixel)
    if mode == 1
    {
        painter.setClippingRect({0, 0, 22, 40})
    }

    // Two public triangle fills keep the shared diagonal A-C fixed. Its orientation is
    // reversed in the second triangle; no mutable access to recorded vertices is used.
    let firstTriangle  = [SharedEdgeA, SharedEdgeB, SharedEdgeC]
    let secondTriangle = [SharedEdgeA, SharedEdgeC, SharedEdgeD]
    painter.fillPolygon(firstTriangle, brush)
    painter.fillPolygon(secondTriangle, brush)
    painter.end()

    expect renderer.draw(ref painter)
    let image = cpu.surfaceImage()
    let last  = mode == 1 ? 22 : 28
    for coordinate in 17 until last
    {
        let actual = image.pixelColor(coordinate, coordinate)
        Swag.require(actual == Expected, "the shared diagonal must receive one half-alpha blend")
    }

    Swag.require(image.pixelColor(20, 21) == Expected)
    Swag.require(image.pixelColor(21, 20) == Expected)
}

// Both triangles use four-pixel coverage spans at the disputed pixel.
#test { checkSharedEdge(0) }

// Clipping makes x=21 a scalar tail in one triangle and a packed lane in its neighbor.
#test { checkSharedEdge(1) }

// Writing alpha takes the general scalar rasterizer rather than the solid-color span path.
#test { checkSharedEdge(2) }

// The single straight-alpha texel exercises the direct nearest-neighbor texture branch.
#test { checkSharedEdge(3) }

// Full-mask texturing exercises the general textured scalar branch.
#test { checkSharedEdge(4) }

// A captured MSDF footprint keeps its texel-space alpha at 111 after atlas-coordinate rounding is removed.
// Static descriptor storage is retained by the shaped run; the test only reads it.
private var g_MsdfRoundingGlyph: GlyphDesc = {uv: Math.Rectangle{0.1640625, 0, 0.1484375, 0.15625}, atlasIndex: 0, shiftX: cast #bit (f32, 0x41F73800_u32), shiftY: cast #bit (f32, 0xC21844A5_u32), width: cast #bit (f32, 0x424D3334_u32), height: 54}

#test
{
    var cache: FontCache
    let face = expect TypeFace.load(getTestFixturePath("segoeui.ttf"))
    let font = cache.createFont(face, 40, .Msdf)
    var run  = Painter.shapeRun("e", font)

    // Shaping only measures the glyph. The descriptor below stands in an atlas that must exist.
    discard font.getGlyphDesc('e')
    run.glyphs[0].desc = ref g_MsdfRoundingGlyph

    // Only these nine RGBA texels feed the four taps at the checked pixel.
    const Texels: [36] u8 = [
        125, 34, 125, 125, 138, 34, 138, 138, 150, 34, 150, 150,
        116, 19, 116, 116, 127, 19, 127, 127, 138, 19, 138, 138,
        105, 3, 105, 105, 116, 3, 116, 116, 126, 3, 126, 126]
    let atlas = ref font.cache.atlases[0]
    Swag.require(atlas.width == 1024 and atlas.height == 256 and atlas.bytesPerPixel == 4)
    Memory.clear(atlas.data.storage(), atlas.data.count)
    for y in 3
    {
        for x in 3
        {
            let destination = cast(u64, (255 - (27 + y))) * atlas.width + cast(u64, (52 + x)) * 4
            let source      = cast(u64, (y * 3 + x)) * 4
            for channel in 4_u32
            {
                atlas.data[destination + channel] = Texels[source + channel]
            }
        }
    }

    var painter: Painter
    painter.begin()
    painter.setColorMaskFull()
    painter.clear(Argb.Zero)
    painter.setBlendingMode(.Copy)
    painter.translateTransform(50, 195)
    painter.drawShapedRun(0, -font.ascent, ref run, font, {color: Color.fromArgb(0xFFE9E9ED)})
    painter.end()

    let image = renderCpu(160, 320, ref painter)
    Swag.require(image.pixelColor(96, 271).a == 111)
}

// A scanline fill blends covered pixels against the RGB backdrop and leaves alpha intact.
#test
{
    let background = Color.fromRgb(192, 128, 64)
    var path: LinePathList
    let shape      = path.newPath()
    shape.start(2.25, 2)
    shape.lineTo(12, 2)
    shape.lineTo(12, 8)
    shape.lineTo(2.25, 8)
    shape.close()

    var renderer: RenderCpu
    renderer.begin(16, 10)
    let backend: IRenderer = ref renderer
    var painter = Painter.createScanline(ref renderer)
    painter.begin()
    painter.setColorMaskFull()
    painter.clear(background)
    painter.setColorMaskColor()
    painter.setBlendingMode(.Multiply)
    painter.fillPath(ref path, Color.fromArgb(128_u8, 128_u8, 255_u8, 0_u8), .NonZero)
    painter.end()

    discard expect backend.draw(ref painter)
    backend.end()
    let image = renderer.surfaceImage()
    assertPixel(image, 1, 3, background)
    assertPixel(image, 6, 3, Color.fromRgb(144, 128, 31))
    assertPixel(image, 2, 3, Color.fromRgb(156, 128, 39))
    assertPixel(image, 12, 3, background)
}

// An upload of bytes takes a slice: one that does not hold the whole texture changes nothing.
#test
{
    let source = Image.create(2, 1, .RGBA8, [34_u8, 79, 212, 255, 1, 2, 3, 255])
    var cpu: RenderCpu
    cpu.begin(4, 4)
    let render: IRenderer = ref cpu
    defer render.end()
    var texture = render.addImage(source)
    const Short = [99_u8, 85, 76, 255]
    Swag.require(texture.isValid() and not render.updateTexture(texture, Short))
    let pixels = render.readTexturePixels(texture, .RGBA8)
    Swag.require(Slice.equals(pixels.toSlice(), source.pixels.toSlice()))
}
