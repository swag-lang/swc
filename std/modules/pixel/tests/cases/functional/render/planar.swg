using Swag, Core

// Builds a planar 4:2:0 or 4:4:4 picture of one flat colour in the studio range.
func flatPlanarPicture(storage: *Array!{u8}, width, height: s32, luma, chromaB, chromaR: u8, chromaShift: s32 = 1)->YuvPlanarView
{
    let divisor      = 1_s32 << chromaShift
    let chromaWidth  = cast(u64, (width / divisor + (width % divisor != 0 ? 1 : 0)))
    let chromaHeight = cast(u64, (height / divisor + (height % divisor != 0 ? 1 : 0)))
    let lumaSize     = cast(u64, width) * cast(u64, height)
    let chromaSize   = chromaWidth * chromaHeight

    storage.resize(lumaSize + chromaSize * 2)
    Memory.set(storage.storage(), luma, lumaSize)
    Memory.set(storage.storage() + lumaSize, chromaB, chromaSize)
    Memory.set(storage.storage() + lumaSize + chromaSize, chromaR, chromaSize)

    return {
        luma: storage.toSlice(),
        chromaB: storage.toSlice()[lumaSize to],
        chromaR: storage.toSlice()[lumaSize + chromaSize to],
        lumaStride: cast(u64, width),
        chromaStride: chromaWidth,
        width: width,
        height: height,
        chromaShift: chromaShift}
}

// Returns a green, blue or red sample in the full range.
func expectedPlaneSample(sample: u8, studioRange: bool)->u8
{
    let expanded = Math.max(cast(s32, sample) - 16, 0) * 298
    return studioRange ? cast(u8, Math.clamp((expanded + 128) >> 8, 0, 255)) : sample
}

// Returns what the conversion answers for one sample, which is what a drawn picture must show.
func expectedPlanarColor(luma, chromaB, chromaR: u8, matrix = YuvMatrix.Bt601, studioRange = true)->Color
{
    let c = Math.max(cast(s32, luma) - (studioRange ? 16 : 0), 0) * (studioRange ? 298 : 256)
    if matrix == .Identity
    {
        return Color.fromRgb(expectedPlaneSample(chromaR, studioRange),
                             expectedPlaneSample(luma, studioRange),
                             expectedPlaneSample(chromaB, studioRange))
    }

    let d = cast(s32, chromaB) - 128
    let e = cast(s32, chromaR) - 128
    var redCr, greenCb, greenCr, blueCb: s32
    switch #complete matrix
    {
    case .Bt601:
        if studioRange
        {
            redCr   = 409
            greenCb = -100
            greenCr = -208
            blueCb  = 516
        }
        else
        {
            redCr   = 359
            greenCb = -88
            greenCr = -183
            blueCb  = 454
        }

    case .Bt709:
        if studioRange
        {
            redCr   = 459
            greenCb = -55
            greenCr = -136
            blueCb  = 541
        }
        else
        {
            redCr   = 403
            greenCb = -48
            greenCr = -120
            blueCb  = 475
        }

    case .Bt2020:
        if studioRange
        {
            redCr   = 430
            greenCb = -48
            greenCr = -167
            blueCb  = 548
        }
        else
        {
            redCr   = 377
            greenCb = -42
            greenCr = -146
            blueCb  = 483
        }

    case .Identity:
        unreachable
    }

    return Color.fromRgb(cast(u8, Math.clamp((c + redCr * e + 128) >> 8, 0, 255)),
                         cast(u8, Math.clamp((c + greenCb * d + greenCr * e + 128) >> 8, 0, 255)),
                         cast(u8, Math.clamp((c + blueCb * d + 128) >> 8, 0, 255)))
}

// A planar format is a pixel format like any other: it names a channel set and a storage class,
// and an image refuses it because an image is one tightly packed row.
#test
{
    Swag.require(PixelFormat.RGB8.isPacked())
    Swag.require(PixelFormat.BGRA8.isPacked())
    Swag.require(not PixelFormat.Yuv420.isPacked())
    Swag.require(PixelFormat.Yuv420.channels() == 3)
    Swag.require(PixelFormat.Yuv420.bitDepth() == 8)
    Swag.require(not PixelFormat.Yuv420.hasAlpha())
    Swag.require(PixelFormat.Yuv420.bitsPerPixel() == 12)
}

// Chroma dimensions round up for even/odd luma sizes and do not overflow at s32 max.
#test
{
    var storage: Array!{u8}
    storage.resize(3)
    var view = YuvPlanarView{luma: storage.toSlice(), chromaB: storage.toSlice(), chromaR: storage.toSlice(), lumaStride: Swag.S32.Max, chromaStride: 1_073_741_824, width: 4, height: 6}
    Swag.require(view.chromaWidth() == 2 and view.chromaHeight() == 3)
    view.width  = 5
    view.height = 7
    Swag.require(view.chromaWidth() == 3 and view.chromaHeight() == 4)
    view.width  = Swag.S32.Max
    view.height = Swag.S32.Max
    Swag.require(view.chromaWidth() == 1_073_741_824)
    Swag.require(view.chromaHeight() == 1_073_741_824)
}

// A plane that misses a sample of its last row is refused. The padding after that row is not needed.
#test
{
    var samples: [16] u8
    let view = YuvPlanarView{luma: samples[until 13], chromaB: samples[until 5], chromaR: samples[until 5], lumaStride: 5, chromaStride: 3, width: 3, height: 3}
    Swag.require(view.isValidLayout())

    func requireInvalid(source: YuvPlanarView, change: func(*YuvPlanarView))
    {
        var other = source
        change(ref other)
        Swag.require(not other.isValidLayout())
    }

    requireInvalid(view, func(v) { v.luma = v.luma[until 12] })
    requireInvalid(view, func(v) { v.chromaB = v.chromaB[until 4] })
    requireInvalid(view, func(v) { v.chromaR = v.chromaR[until 4] })
    requireInvalid(view, func(v) { v.alpha = v.luma[until 12]
        v.alphaStride = 5 })
}

// Matrix and range metadata select distinct conversions, including the sixteen-pixel SIMD path.
#test
{
    const Luma    = 100_u8
    const ChromaB = 90_u8
    const ChromaR = 200_u8

    var storage: Array!{u8}
    var source = flatPlanarPicture(ref storage, 16, 2, Luma, ChromaB, ChromaR)
    source.matrix = .Bt709

    var image: Image
    source.convertToRgb(ref image)
    let studio = expectedPlanarColor(Luma, ChromaB, ChromaR, .Bt709, true)
    Swag.require(image.pixelColor(0, 0) == studio and image.pixelColor(15, 1) == studio)

    source.studioRange = false
    source.convertToRgb(ref image)
    let full = expectedPlanarColor(Luma, ChromaB, ChromaR, .Bt709, false)
    Swag.require(image.pixelColor(0, 0) == full and image.pixelColor(15, 1) == full)
    Swag.require(full != studio)
}

// Planes that already hold green, blue and red are interleaved, with their range expanded, in the
// sixteen-pixel path and in the pixels it leaves. They have no subsampled form.
#test
{
    for studioRange in [false, true]
    {
        var storage: Array!{u8}
        var source = flatPlanarPicture(ref storage, 21, 2, 100, 8, 240, chromaShift: 0)
        source.matrix      = .Identity
        source.studioRange = studioRange

        var image: Image
        source.convertToRgb(ref image)
        let expected = expectedPlanarColor(100, 8, 240, .Identity, studioRange)
        for x in 21_s32
        {
            Swag.require(image.pixelColor(x, 1) == expected)
        }

        Swag.require(studioRange or expected == Color.fromRgb(240, 100, 8))
        source.chromaShift = 1
        Swag.require(not source.isValidLayout())
    }
}

// The renderer draws those planes with the colors they name.
#test
{
    for studioRange in [false, true]
    {
        var cpu:      RenderCpu
        let renderer: IRenderer = ref cpu
        renderer.init()

        var storage: Array!{u8}
        var source = flatPlanarPicture(ref storage, 8, 6, 100, 8, 240, chromaShift: 0)
        source.matrix      = .Identity
        source.studioRange = studioRange
        var texture = renderer.addImage(ref source)
        defer renderer.removeTexture(ref texture)
        var target = renderer.createRenderTarget(8, 6)
        defer renderer.deleteRenderTarget(ref target)

        var painter = Painter.create(renderer)
        painter.begin()
        painter.bindRenderTarget(ref target)
        painter.setColorMaskFull()
        painter.setBlendingMode(.Copy)
        painter.drawTexture({0, 0, 8, 6}, texture)
        painter.unbindRenderTarget()
        painter.end()
        expect renderer.draw(ref painter)

        let actual   = renderer.readRenderTarget(ref target, 0, 0, 8, 6).pixelColor(3, 3)
        let expected = expectedPlanarColor(100, 8, 240, .Identity, studioRange)
        Swag.require(Math.abs(cast(s32, actual.r) - cast(s32, expected.r)) <= 1)
        Swag.require(Math.abs(cast(s32, actual.g) - cast(s32, expected.g)) <= 1)
        Swag.require(Math.abs(cast(s32, actual.b) - cast(s32, expected.b)) <= 1)
    }
}

// A picture handed over as planes travels as an ordinary texture and reaches the surface as the
// colour the conversion defines. The backend without shaders converts when it is uploaded.
#test
{
    const Luma    = 128_u8
    const ChromaB = 90_u8
    const ChromaR = 200_u8

    var cpu:      RenderCpu
    let renderer: IRenderer = ref cpu
    renderer.init()

    var storage: Array!{u8}
    let source  = flatPlanarPicture(ref storage, 8, 6, Luma, ChromaB, ChromaR)
    var texture = renderer.addImage(ref source)
    defer renderer.removeTexture(ref texture)
    Swag.require(texture.isValid() and texture.pixelFormat == .Yuv420)
    Swag.require(texture.width == 8 and texture.height == 6)

    var target = renderer.createRenderTarget(8, 6)
    defer renderer.deleteRenderTarget(ref target)

    var painter = Painter.create(renderer)
    painter.begin()
    painter.bindRenderTarget(ref target)
    painter.setColorMaskFull()
    painter.clear(Color.fromArgb(Argb.Zero))
    painter.setBlendingMode(.Copy)
    painter.drawTexture({0, 0, 8, 6}, texture)
    painter.unbindRenderTarget()
    painter.end()
    expect renderer.draw(ref painter)

    let image    = renderer.readRenderTarget(ref target, 0, 0, 8, 6)
    let expected = expectedPlanarColor(Luma, ChromaB, ChromaR)
    for y in 6_s32
    {
        for x in 8_s32
        {
            let actual = image.pixelColor(x, y)
            Swag.require(Math.abs(cast(s32, actual.r) - cast(s32, expected.r)) <= 1)
            Swag.require(Math.abs(cast(s32, actual.g) - cast(s32, expected.g)) <= 1)
            Swag.require(Math.abs(cast(s32, actual.b) - cast(s32, expected.b)) <= 1)
        }
    }
}

// A planar picture with an opacity shows what is under it.
#test
{
    var cpu:      RenderCpu
    let renderer: IRenderer = ref cpu
    renderer.init()
    assertPlanarOpacity(renderer)
}

// The opacity keeps the colors of the opaque conversion, and its rows must reach the width.
#test
{
    var storage: Array!{u8}
    var source = flatPlanarPicture(ref storage, 21, 3, 120, 90, 200)
    var opaque:  Image
    source.convertToImage(ref opaque)
    Swag.require(opaque.pixelFormat == .RGB8)

    source.alpha       = storage.toSlice()
    source.alphaStride = 21
    var translucent: Image
    source.convertToImage(ref translucent)
    for y in 3_s32
    {
        for x in 21_s32
        {
            let expected = opaque.pixelColor(x, y)
            Swag.require(translucent.pixelColor(x, y) == Color{a: 120, r: expected.r, g: expected.g, b: expected.b})
        }
    }

    source.alphaStride = 20
    Swag.require(not source.isValidLayout())
}

// A picture whose rows carry padding is read from its visible window alone: the planes of a
// decoder are padded so prediction can read past the edges, and none of that may reach a surface.
#test
{
    var cpu:      RenderCpu
    let renderer: IRenderer = ref cpu
    renderer.init()

    // Four luma rows of eight bytes hold a four-wide picture followed by four bytes that must
    // never be seen.
    var luma: Array!{u8}
    luma.resize(4 * 8)
    for row in 4_u64
    {
        for x in 8_u64
        {
            luma[row * 8 + x] = x < 4 ? 235 : 16
        }
    }

    var chroma: Array!{u8}
    chroma.resize(2 * 4)
    for index in 8_u64
    {
        chroma[index] = 128
    }

    let view = YuvPlanarView{
        luma: luma.toSlice(),
        chromaB: chroma.toSlice(),
        chromaR: chroma.toSlice(),
        lumaStride: 8,
        chromaStride: 2,
        width: 4,
        height: 4}

    var texture = renderer.addImage(ref view)
    defer renderer.removeTexture(ref texture)

    var target = renderer.createRenderTarget(4, 4)
    defer renderer.deleteRenderTarget(ref target)

    var painter = Painter.create(renderer)
    painter.begin()
    painter.bindRenderTarget(ref target)
    painter.setColorMaskFull()
    painter.clear(Color.fromArgb(Argb.Zero))
    painter.setBlendingMode(.Copy)
    painter.drawTexture({0, 0, 4, 4}, texture)
    painter.unbindRenderTarget()
    painter.end()
    expect renderer.draw(ref painter)

    // Studio-range 235 is white; the padding would have shown as black.
    let image = renderer.readRenderTarget(ref target, 0, 0, 4, 4)
    for y in 4_s32
    {
        for x in 4_s32
        {
            Swag.require(image.pixelColor(x, y).r >= 250)
        }
    }
}

// A raw texture upload replaces all tightly packed planar bytes, just like a planar view update.
#test
{
    var cpu:      RenderCpu
    let renderer: IRenderer = ref cpu
    renderer.init()

    for shift in [1_s32, 0]
    {
        var storage: Array!{u8}
        var source = flatPlanarPicture(ref storage, 3, 3, 16, 128, 128, shift)
        source.matrix      = .Bt709
        source.studioRange = false
        var texture = renderer.addImage(ref source)
        defer renderer.removeTexture(ref texture)

        var update: Array!{u8}
        update.resize(texture.byteCount())
        for i in 9_u64
        {
            update[i] = 100
        }

        let chromaSize = shift == 1 ? 4_u64 : 9_u64
        for i in chromaSize
        {
            update[4 + i] = 90
            update[4 + chromaSize + i] = 200
        }

        Swag.require(renderer.updateTexture(texture, update.toSlice()))

        let updatedPlanes: [..] const u8 = update.toSlice()
        source.luma         = updatedPlanes
        source.chromaB      = updatedPlanes[9 to]
        source.chromaR      = updatedPlanes[9 + chromaSize to]
        source.lumaStride   = 3
        source.chromaStride = shift == 1 ? 2 : 3
        var referenceTexture = renderer.addImage(ref source)
        defer renderer.removeTexture(ref referenceTexture)

        var target = renderer.createRenderTarget(6, 3)
        defer renderer.deleteRenderTarget(ref target)
        var painter = Painter.create(renderer)
        painter.begin()
        painter.bindRenderTarget(ref target)
        painter.setColorMaskFull()
        painter.clear(Color.fromArgb(Argb.Zero))
        painter.setBlendingMode(.Copy)
        painter.drawTexture({0, 0, 3, 3}, texture)
        painter.drawTexture({3, 0, 3, 3}, referenceTexture)
        painter.unbindRenderTarget()
        painter.end()
        expect renderer.draw(ref painter)

        let image = renderer.readRenderTarget(ref target, 0, 0, 6, 3)
        for y in 3_s32
        {
            for x in 3_s32
            {
                let actual   = image.pixelColor(x, y)
                let expected = image.pixelColor(x + 3, y)
                Swag.require(actual.r == expected.r and actual.g == expected.g and actual.b == expected.b)
            }
        }
    }
}

// A new picture replaces the one a texture holds, which is what a player does every frame.
#test
{
    var cpu:      RenderCpu
    let renderer: IRenderer = ref cpu
    renderer.init()

    var firstStorage: Array!{u8}
    let first   = flatPlanarPicture(ref firstStorage, 4, 4, 16, 128, 128)
    var texture = renderer.addImage(ref first)
    defer renderer.removeTexture(ref texture)

    var secondStorage: Array!{u8}
    let second = flatPlanarPicture(ref secondStorage, 4, 4, 235, 128, 128)
    Swag.require(renderer.updateTexture(texture, ref second))

    var target = renderer.createRenderTarget(4, 4)
    defer renderer.deleteRenderTarget(ref target)

    var painter = Painter.create(renderer)
    painter.begin()
    painter.bindRenderTarget(ref target)
    painter.setColorMaskFull()
    painter.clear(Color.fromArgb(Argb.Zero))
    painter.setBlendingMode(.Copy)
    painter.drawTexture({0, 0, 4, 4}, texture)
    painter.unbindRenderTarget()
    painter.end()
    expect renderer.draw(ref painter)

    let image = renderer.readRenderTarget(ref target, 0, 0, 4, 4)
    Swag.require(image.pixelColor(0, 0).r >= 250)
    Swag.require(image.pixelColor(3, 3).r >= 250)
}

// A tiled planar texture must repeat at the luma-plane boundary like a packed texture.
#test
{
    var cpu:      RenderCpu
    let renderer: IRenderer = ref cpu
    renderer.init()

    var storage: Array!{u8}
    let source = flatPlanarPicture(ref storage, 2, 2, 16, 128, 128)
    storage.storage()[1] = 235
    storage.storage()[3] = 235
    var texture = renderer.addImage(ref source)
    defer renderer.removeTexture(ref texture)

    var target = renderer.createRenderTarget(4, 2)
    defer renderer.deleteRenderTarget(ref target)

    var painter = Painter.create(renderer)
    painter.begin()
    painter.bindRenderTarget(ref target)
    painter.setColorMaskFull()
    painter.clear(Color.fromArgb(Argb.Zero))
    painter.setBlendingMode(.Copy)
    painter.setInterpolationMode(.Pixel)
    painter.fillRect({0, 0, 4, 2}, Brush.createTiled(texture))
    painter.unbindRenderTarget()
    painter.end()
    expect renderer.draw(ref painter)

    let image = renderer.readRenderTarget(ref target, 0, 0, 4, 2)
    for y in 2_s32
    {
        Swag.require(image.pixelColor(0, y).r <= 1)
        Swag.require(image.pixelColor(1, y).r >= 250)
        Swag.require(image.pixelColor(2, y).r <= 1)
        Swag.require(image.pixelColor(3, y).r >= 250)
    }

    painter.begin()
    painter.bindRenderTarget(ref target)
    painter.clear(Color.fromArgb(Argb.Zero))
    painter.setBlendingMode(.Copy)
    painter.setInterpolationMode(.Linear)
    painter.fillRect({0, 0, 4, 2}, Brush.createTiled(texture))
    painter.unbindRenderTarget()
    painter.end()
    expect renderer.draw(ref painter)

    let linearImage = renderer.readRenderTarget(ref target, 0, 0, 4, 2)
    for y in 2_s32
    {
        Swag.require(linearImage.pixelColor(0, y).r <= 1)
        Swag.require(linearImage.pixelColor(1, y).r >= 250)
        Swag.require(linearImage.pixelColor(2, y).r <= 1)
        Swag.require(linearImage.pixelColor(3, y).r >= 250)
    }
}

// Planar updates reject dimensions and chroma layouts incompatible with immutable texture
// storage, without changing its pixels; a compatible frame still replaces the image.
#test
{
    var cpu:      RenderCpu
    let renderer: IRenderer = ref cpu
    renderer.init()

    var firstStorage: Array!{u8}
    let first   = flatPlanarPicture(ref firstStorage, 2, 2, 16, 128, 128)
    var texture = renderer.addImage(ref first)
    defer renderer.removeTexture(ref texture)
    let original = renderer.readTexturePixels(texture, .RGB8)
    Swag.require(texture.width == 2 and texture.height == 2 and original.count == 2 * 2 * 3)

    var secondStorage: Array!{u8}
    let second = flatPlanarPicture(ref secondStorage, 4, 4, 235, 128, 128)
    Swag.require(not renderer.updateTexture(texture, ref second))
    var pixels = renderer.readTexturePixels(texture, .RGB8)
    Swag.require(pixels.count == original.count and Memory.compare(pixels.storage(), original.storage(), original.count) == 0)

    var differentChroma = flatPlanarPicture(ref secondStorage, 2, 2, 235, 128, 128, 0)
    Swag.require(differentChroma.isValidLayout())
    Swag.require(not renderer.updateTexture(texture, ref differentChroma))
    pixels = renderer.readTexturePixels(texture, .RGB8)
    Swag.require(pixels.count == original.count and Memory.compare(pixels.storage(), original.storage(), original.count) == 0)

    var compatible = flatPlanarPicture(ref secondStorage, 2, 2, 235, 128, 128)
    Swag.require(renderer.updateTexture(texture, ref compatible))
    pixels = renderer.readTexturePixels(texture, .RGB8)
    Swag.require(pixels.count == original.count and pixels[0] >= 250)

    var unsupportedLayout = flatPlanarPicture(ref firstStorage, 2, 2, 235, 128, 128)
    unsupportedLayout.chromaShift = 2
    Swag.require(not unsupportedLayout.isValidLayout())
    let rejected = renderer.addImage(ref unsupportedLayout)
    Swag.require(not rejected.isValid())
}

// Only 4:2:0 and 4:4:4 layouts may reach the plane address calculations.
#test
{
    var storage: Array!{u8}
    var view = flatPlanarPicture(ref storage, 4, 4, 120, 128, 128)
    Swag.require(view.isValidLayout())

    view.chromaShift = -1
    Swag.require(not view.isValidLayout())
    view.chromaShift = 2
    Swag.require(not view.isValidLayout())

    view.chromaShift  = 1
    view.chromaStride -= 1
    Swag.require(not view.isValidLayout())
}

// Row conversion rejects mismatched destinations and ranges before it forms plane row pointers.
#test
{
    var storage: Array!{u8}
    var view          = flatPlanarPicture(ref storage, 4, 4, 120, 128, 128)
    var target        = Image.create(4, 4, .RGB8)
    let viewPointer   = ref view
    let targetPointer = ref target

    let negativeStart = Swag.catchPanic(func|viewPointer, targetPointer|()
    {
        viewPointer.convertRowsToRgb(targetPointer, -1, 2)
    })
    let reversedRange = Swag.catchPanic(func|viewPointer, targetPointer|()
    {
        viewPointer.convertRowsToRgb(targetPointer, 3, 2)
    })
    let pastEnd = Swag.catchPanic(func|viewPointer, targetPointer|()
    {
        viewPointer.convertRowsToRgb(targetPointer, 0, 5)
    })
    Swag.require(negativeStart.raised and reversedRange.raised and pastEnd.raised)

    var wrongTarget        = Image.create(4, 4, .RGBA8)
    let wrongTargetPointer = ref wrongTarget
    let rejectedFormat     = Swag.catchPanic(func|viewPointer, wrongTargetPointer|()
    {
        viewPointer.convertRowsToRgb(wrongTargetPointer, 0, 4)
    })
    Swag.require(rejectedFormat.raised)

    wrongTarget = Image.create(2, 2, .RGB8)
    let rejectedSize = Swag.catchPanic(func|viewPointer, wrongTargetPointer|()
    {
        viewPointer.convertRowsToRgb(wrongTargetPointer, 0, 4)
    })
    Swag.require(rejectedSize.raised)

    var truncatedTarget = Image.create(4, 4, .RGB8)
    truncatedTarget.pixels.resize(3)
    let truncatedTargetPointer = ref truncatedTarget
    let rejectedStorage        = Swag.catchPanic(func|viewPointer, truncatedTargetPointer|()
    {
        viewPointer.convertRowsToRgb(truncatedTargetPointer, 0, 4)
    })
    Swag.require(rejectedStorage.raised)
}

// The two half-width chroma planes each carry one independent row per luma row.
#test
{
    const Height = 3_s32
    var cpu:      RenderCpu
    let renderer: IRenderer = ref cpu
    renderer.init()

    for width in [18_s32, 19]
    {
        let chromaWidth = width / 2 + width % 2
        let lumaSize    = cast(u64, width * Height)
        let chromaSize  = cast(u64, chromaWidth * Height)
        var storage: Array!{u8}
        storage.resize(lumaSize + chromaSize * 2)
        Memory.set(storage.storage(), 96, lumaSize)
        let cb = storage[lumaSize until lumaSize + chromaSize]
        let cr = storage[lumaSize + chromaSize to]
        for row in Height
        {
            for col in chromaWidth
            {
                let offset = cast(u64, row * chromaWidth + col)
                cb[offset] = cast(u8, 24 + row * 45 + col * 9)
                cr[offset] = cast(u8, 224 - row * 30 - col * 5)
            }
        }

        let view = YuvPlanarView{
            luma: storage.toSlice(), chromaB: cb, chromaR: cr,
            lumaStride: cast(u64, width), chromaStride: cast(u64, chromaWidth),
            width: width, height: Height, fullHeightChroma: true}
        Swag.require(view.chromaHeight() == Height)
        var image: Image
        view.convertToRgb(ref image)
        for row in Height
        {
            for col in width
            {
                // Each sample sits between two columns, for an odd width as for an even one.
                let position = Math.clamp(2 * col - 1, 0, (chromaWidth - 1) * 4)
                let first    = row * chromaWidth + position / 4
                let second   = Math.min(first + 1, (row + 1) * chromaWidth - 1)
                let weight   = position % 4
                let blue     = (cast(s32, cb[first]) * (4 - weight) + cast(s32, cb[second]) * weight + 2) / 4
                let red      = (cast(s32, cr[first]) * (4 - weight) + cast(s32, cr[second]) * weight + 2) / 4
                Swag.require(image.pixelColor(col, row) == expectedPlanarColor(96, cast(u8, blue), cast(u8, red)))
            }
        }

        var texture = renderer.addImage(ref view)
        defer renderer.removeTexture(ref texture)
        Swag.require(texture.pixelFormat == .Yuv422 and texture.byteCount() == storage.count)
        Swag.require(renderer.updateTexture(texture, storage.toSlice()))
        let pixels = renderer.readTexturePixels(texture, .RGB8)
        Swag.require(Slice.equals(pixels.toSlice(), image.pixels.toSlice()))
    }
}
