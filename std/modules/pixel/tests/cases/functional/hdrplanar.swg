#global #[Swag.StrictSafety]

#global private

using Core, Core.Errors

// Each color is the definition of the curves, encoded for sRGB: the full range of every component, over
// samples that need no matrix.
#test
{
    const Side = 33_s32
    let primaries = expect ColorPrimaries.fromCicp(9)
    var display: HdrDisplay
    var image:   Image
    for transfer in [HdrTransfer.Pq, .Hlg]
    {
        let color = expect HdrColor.create(transfer, primaries)
        var planes: Array!{u16}
        let size  = cast(u64, Side * Side * Side)
        planes.resize(size * 3)
        for at in size
        {
            const Step = 1023_u64 / cast(u64, Side - 1)
            planes[at]            = cast(u16, at / cast(u64, Side * Side) * Step)
            planes[size + at]     = cast(u16, at / cast(u64, Side) % cast(u64, Side) * Step)
            planes[size * 2 + at] = cast(u16, at % cast(u64, Side) * Step)
        }

        let view = HdrPlanarView{
            luma: planes.toSlice(),
            chromaB: planes[size to],
            chromaR: planes[size * 2 to],
            lumaStride: cast(u64, Side),
            chromaStride: cast(u64, Side),
            width: Side,
            height: Side * Side,
            chromaShift: 0,
            matrix: .Identity,
            studioRange: false,
            transfer: transfer,
            primaries: primaries}
        expect display.convertToImage(ref view, ref image)
        Swag.require(image.pixelFormat == .RGB8)
        for at in size
        {
            let light = color.toLinear(Math.Vector3{cast(f32, planes[size * 2 + at]), cast(f32, planes[at]), cast(f32, planes[size + at])} * (1_f32 / 1023))
            let shown = image.pixelColor(cast(s32, at) % Side, cast(s32, at) / Side)
            for pair in [[shown.r, linearToSrgbByte(light.x)], [shown.g, linearToSrgbByte(light.y)], [shown.b, linearToSrgbByte(light.z)]]
            {
                Swag.require(Math.abs(cast(s32, pair[0]) - cast(s32, pair[1])) <= 1)
            }
        }
    }
}

#test
{
    var cpu:      RenderCpu
    let renderer: IRenderer = ref cpu
    renderer.init()
    assertHdrPlanarConversion(renderer)
}

// Tasks that each have the bytes of one row give the picture that `storeRow` gives.
#test
{
    const Width  = 19
    const Height = 7
    let color = expect HdrColor.create(.Pq, expect ColorPrimaries.fromCicp(9))
    for format in [PixelFormat.RGBF16, .GrayF16]
    {
        var expected = Image.create(Width, Height, format)
        var written  = Image.create(Width, Height, format)
        let rows     = Swag.partsOf(written.pixels.toSlice()[until written.byteCount], cast(u64, written.rowStride))
        let layout   = written.layout()
        Swag.require(rows.count() == Height)

        func samples(y, plane: u64)->[Width] f32
        {
            var result: [Width] f32
            for ref value, x in result
            {
                deref value = cast(f32, (x * 7 + y * 13 + plane * 5) % 32) / 31
            }

            return result
        }

        for y in Height
        {
            let red   = samples(y, 0)
            let green = samples(y, 1)
            let blue  = samples(y, 2)
            color.storeRow(ref expected, cast(s32, y), red[0 to], green[0 to], blue[0 to])
        }

        parallel for |rows, const layout, const color| y in rows.count()
        {
            let red   = samples(y, 0)
            let green = samples(y, 1)
            let blue  = samples(y, 2)
            color.writeRow(rows.fromEnd(y), ref layout, red[0 to], green[0 to], blue[0 to])
        }

        Swag.require(Slice.equals(written.pixels.toSlice(), expected.pixels.toSlice()))
    }
}

// Layouts whose samples would lie outside their rows are refused, and primaries on one line have no colors.
#test
{
    var samples: [12] u16
    let view = HdrPlanarView{
        luma: samples[0 to],
        chromaB: samples[0 to],
        chromaR: samples[0 to],
        lumaStride: 3,
        chromaStride: 2,
        width: 3,
        height: 3,
        transfer: .Pq,
        primaries: expect ColorPrimaries.fromCicp(9)}
    Swag.require(view.isValidLayout() and view.chromaWidth() == 2 and view.chromaHeight() == 2)

    #[Swag.Macro]
    func requireInvalid(source: HdrPlanarView, change: #code(layout: *HdrPlanarView))
    {
        var other = source
        #inject(change, layout = ref other)
        Swag.require(not other.isValidLayout())
    }

    requireInvalid(view)
    {
        layout.lumaStride = 2
    }
    requireInvalid(view)
    {
        layout.chromaStride = 1
    }
    requireInvalid(view)
    {
        layout.bitDepth = 7
    }
    requireInvalid(view)
    {
        layout.chromaBitDepth = 17
    }
    requireInvalid(view)
    {
        layout.chromaShift = 2
    }
    requireInvalid(view)
    {
        layout.matrix = .Identity
    }
    requireInvalid(view)
    {
        layout.width = 0
    }
    requireInvalid(view)
    {
        layout.luma = layout.luma[until 8]
    }
    requireInvalid(view)
    {
        layout.chromaB = layout.chromaB[until 3]
    }
    requireInvalid(view)
    {
        layout.chromaR = layout.chromaR[until 3]
    }
    requireInvalid(view)
    {
        layout.alpha = layout.luma[until 8]
        layout.alphaStride = 3
    }
    requireInvalid(view)
    {
        layout.alpha = layout.luma
        layout.alphaStride = 2
    }
    requireInvalid(view)
    {
        layout.alpha = layout.luma
        layout.alphaStride = 3
        layout.alphaBitDepth = 4
    }

    var flat = view
    flat.primaries = {[0.1, 0.2, 0.3, 0.3127], [0.1, 0.2, 0.3, 0.3290]}
    var display: HdrDisplay
    var image:   Image
    requireError(try display.convertToImage(ref flat, ref image))
}
