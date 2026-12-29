//! Format: Joint Photographic Experts Group (JPEG) decoder component.
//! Supported: Twelve-bit frames, and the samples of lossless frames.
//! Role: This file transforms and converts samples that the eight-bit pipeline cannot hold.
//
#global namespace Jpg
#global #[Swag.StrictSafety]

using Swag, Core, Core.Errors

internal
{
    struct SamplePlane
    {
        samples: Array!{u16}
        stride:  u64
        shift:   s32      // Low bits that the file leaves out.
        ready:   bool     // Whether a scan stores the component.
    }

    // The samples of a frame, one plane per component.
    struct SamplePlanes
    {
        planes:     [MaxComponents] SamplePlane
        maxH, maxV: s32
        scale:      Array!{u16}     // The stored form of each sample value.
        color:      SampleColor
    }

    enum SampleColor
    {
        Gray
        Rgb
        Chroma          // YCbCr.
        Ink             // Ink amounts, with black last.
        InvertedInk     // The light that each ink leaves.
        InkChroma       // YCbCr of the ink amounts, with the light that black leaves last.
    }
}

private
{
    const RowsPerBatch      = 16
    const TransformPassBits = 1

    #[Swag.Inline]
    func splat8(value: s32)->Math.Simd.S32x8
    {
        return [value, value, value, value, value, value, value, value]
    }

    // One pass of the accurate integer transform of libjpeg over eight columns.
    #[Swag.Inline]
    func transformPass(v: [..] Math.Simd.S32x8, shift: s32)
    {
        using Math.Simd
        let round  = splat8(1 << (shift - 1))
        let even   = (v[2] + v[6]) * splat8(4433)
        let even2  = even - v[6] * splat8(15137)
        let even3  = even + v[2] * splat8(6270)
        let sum    = ((v[0] + v[4]) << 13) + round
        let gap    = ((v[0] - v[4]) << 13) + round
        let base0  = sum + even3
        let base3  = sum - even3
        let base1  = gap + even2
        let base2  = gap - even2
        let cross  = (v[7] + v[3] + v[5] + v[1]) * splat8(9633)
        let outer  = (v[7] + v[1]) * splat8(-7373)
        let inner  = (v[5] + v[3]) * splat8(-20995)
        let third  = (v[7] + v[3]) * splat8(-16069) + cross
        let fourth = (v[5] + v[1]) * splat8(-3196) + cross
        let odd0   = v[7] * splat8(2446) + outer + third
        let odd1   = v[5] * splat8(16819) + inner + fourth
        let odd2   = v[3] * splat8(25172) + inner + third
        let odd3   = v[1] * splat8(12299) + outer + fourth
        v[0] = (base0 + odd3) >> shift
        v[7] = (base0 - odd3) >> shift
        v[1] = (base1 + odd2) >> shift
        v[6] = (base1 - odd2) >> shift
        v[2] = (base2 + odd1) >> shift
        v[5] = (base2 - odd1) >> shift
        v[3] = (base3 + odd0) >> shift
        v[4] = (base3 - odd0) >> shift
    }

    // Reconstructs a block of twelve-bit samples. The coefficients and weights come column by column.
    func transformBlock(coefficients: [..] const s16, weights: [..] const s16, target: [..] u16, stride: u64)
    {
        const Center = 2048
        const Limit  = 4095
        var ac: s32
        for index in 1 until 64
        {
            ac |= coefficients[index]
        }

        let dc = cast(s32, coefficients[0]) * cast #bit(u16, weights[0])
        if ac == 0
        {
            let value = cast(u16, Math.clamp(((dc + 4) >> 3) + Center, 0, Limit))
            for y in 8_u64
            {
                Slice.storeAt(target, y * stride, Math.Simd.splat(value))
            }

            return
        }

        using Math.Simd
        var values: [64] s32
        var lines:  [8] S32x8
        for column in 8
        {
            for row in 8
            {
                values[row * 8 + column] = cast(s32, coefficients[column * 8 + row]) * cast #bit(u16, weights[column * 8 + row])
            }
        }

        for line in 8_u64
        {
            lines[line] = Slice.loadAt!{S32x8}(values, line * 8)
        }

        transformPass(lines, 13 - TransformPassBits)
        var columns: [64] s32
        for row in 8
        {
            for column in 8
            {
                columns[column * 8 + row] = lines[row][column]
            }
        }

        for line in 8_u64
        {
            lines[line] = Slice.loadAt!{S32x8}(columns, line * 8)
        }

        transformPass(lines, 13 + TransformPassBits + 3)
        for row in 8_u64
        {
            for column in 8_u64
            {
                target[row * stride + column] = cast(u16, Math.clamp(lines[column][row] + Center, 0, Limit))
            }
        }
    }

    // One row of the image, with the samples of each component repeated to its width.
    struct SampleRow
    {
        #[Swag.View]
        rows: [MaxComponents] [..] const u16 = [[], [], [], []]
        #[Swag.View]
        scale: [..] const u16
        limit: s32
    }
}

private impl SampleRow
{
    #[Swag.Inline]
    mtd const scaled(value: s32)->u16 => .scale[Math.clamp(value, 0, .limit)]

    // Returns the part of `light` that also passes through the black ink.
    #[Swag.Inline]
    mtd const throughBlack(light, blackLight: s32)->s32
    {
        let limit = cast(s64, .limit)
        return cast(s32, (cast(s64, light) * blackLight + limit / 2) / limit)
    }

    // Writes three channels per pixel.
    mtd const write!{T, Color: SampleColor}(target: [..] u8, count: u64)
    {
        let center = (.limit + 1) >> 1
        let first  = .rows[0][until count]
        let second = .rows[1][until count]
        let third  = .rows[2][until count]
        let fourth = Color == .Ink or Color == .InvertedInk or Color == .InkChroma ? .rows[3][until count] : third
        for x in count
        {
            var red   = cast(s32, first[x])
            var green = cast(s32, second[x])
            var blue  = cast(s32, third[x])
            #static if Color == .Chroma or Color == .InkChroma
            {
                const Half = 1_s64 << 15
                let luma = red
                let cb   = cast(s64, green - center)
                let cr   = cast(s64, blue - center)
                red   = luma + cast(s32, (cr * 91881 + Half) >> 16)
                green = luma + cast(s32, (cb * -22554 - cr * 46802 + Half) >> 16)
                blue  = luma + cast(s32, (cb * 116130 + Half) >> 16)
            }

            #static if Color == .Ink or Color == .InkChroma
            {
                red   = .limit - Math.clamp(red, 0, .limit)
                green = .limit - Math.clamp(green, 0, .limit)
                blue  = .limit - Math.clamp(blue, 0, .limit)
            }

            #static if Color == .Ink or Color == .InvertedInk or Color == .InkChroma
            {
                let black = cast(s32, fourth[x])
                let light = Color == .Ink ? .limit - black : black
                red   = .throughBlack(red, light)
                green = .throughBlack(green, light)
                blue  = .throughBlack(blue, light)
            }

            // Eight-bit rows store blue first.
            const Size = 3 * #sizeof(T)
            #static if #sizeof(T) == 1
            {
                Slice.storeAt(target, x * Size, [cast(T, .scaled(blue)), cast(T, .scaled(green)), cast(T, .scaled(red))])
            }
            else
            {
                Slice.storeAt(target, x * Size, [cast(T, .scaled(red)), cast(T, .scaled(green)), cast(T, .scaled(blue))])
            }
        }
    }

    mtd const writeGray!{T, Channels: u64}(target: [..] u8, count: u64)
    {
        for stored, x in .rows[0][until count]
        {
            let value = cast(T, .scaled(cast(s32, stored)))
            for channel in Channels
            {
                Slice.storeAt(target, (x * Channels + channel) * #sizeof(T), value)
            }
        }
    }
}

impl Decoder
{
    // The eight-bit pipeline renders every other frame.
    mtd const needsPlanes()->bool => .losslessFlag or .precision != 8

    // Fills the planes with the samples of the coefficients.
    private mtd transformPlanes(planes: *SamplePlanes) fail
        where ends planes
        where lends me
        where lends planes
    {
        for component in .compsInFrame
        {
            let plane   = ref planes.planes[component]
            let blocks  = .blocksOf(component)
            let weights = .quant[.compQuant[component]][0 to]
            let across  = cast(u64, .planes[component].blockNumX)
            plane.stride = across * 8
            plane.samples.resize(plane.stride * cast(u64, .planes[component].blockNumY) * 8)
            let blockRows = Swag.partsOf(plane.samples.toSlice(), Math.max(plane.stride, 1) * 8)
            try parallel for |blockRows, blocks, weights| row in blockRows.count()
            {
                try checkDecodeCancellation()
                let target = blockRows[row]
                let across = target.count / 64
                let stored = blocks[row * across * 64 until (row + 1) * across * 64]
                for column in across
                {
                    transformBlock(stored[column * 64 until column * 64 + 64], weights, target[column * 8 to], across * 8)
                }
            }
        }
    }

    private mtd const writePlaneRow!{T}(planes: *const SamplePlanes, source: *const SampleRow, target: [..] u8, keepGray: bool)
    {
        let count = cast(u64, .imageSizeX)
        switch planes.color
        {
        case .Gray:
            if keepGray
            {
                source.writeGray!{T, 1}(target, count)
            }
            else
            {
                source.writeGray!{T, 3}(target, count)
            }

        case .Rgb:
            source.write!{T, SampleColor.Rgb}(target, count)

        case .Chroma:
            source.write!{T, SampleColor.Chroma}(target, count)

        case .Ink:
            source.write!{T, SampleColor.Ink}(target, count)

        case .InvertedInk:
            source.write!{T, SampleColor.InvertedInk}(target, count)

        case .InkChroma:
            source.write!{T, SampleColor.InkChroma}(target, count)
        }
    }

    // Converts a batch of rows, counted from the top of the image.
    private mtd const writePlaneRows(planes: *const SamplePlanes, output: [..] u8, format: PixelFormat, first, last: s32)
    {
        var wide: Array!{u16}
        wide.resize(cast(u64, .imageSizeX) * MaxComponents)
        .writeScaledPlaneRows(planes, wide.toSlice(), output, format, first, last)
    }

    // `wide` has a row for each component that needs another width.
    private mtd const writeScaledPlaneRows(planes: *const SamplePlanes, wide: [..] u16, output: [..] u8, format: PixelFormat, first, last: s32)
    {
        let width  = cast(u64, .imageSizeX)
        let stride = output.count / cast(u64, last - first)
        var source = SampleRow{scale: planes.scale.toSlice(), limit: (1 << .precision) - 1}
        for y in first until last
        {
            for component in .compsInFrame
            {
                let plane = ref planes.planes[component]
                let start = cast(u64, y * .compSampV[component] / planes.maxV) * plane.stride
                let row   = plane.samples.toSlice()[start until start + plane.stride]
                let ratio = planes.maxH / .compSampH[component]
                source.rows[component] = row
                if ratio == 1 and plane.shift == 0
                {
                    continue
                }

                let target = wide[cast(u64, component) * width until cast(u64, component + 1) * width]
                for x in width
                {
                    target[x] = cast #wrap(u16, cast(u32, row[x / cast(u64, ratio)]) << plane.shift)
                }

                source.rows[component] = target
            }

            let keepGray = format == .Gray8 or format == .Gray16
            let start    = cast(u64, last - 1 - y) * stride
            let target   = output[start until start + stride]
            if .precision > 8
            {
                .writePlaneRow!{u16}(planes, ref source, target, keepGray)
            }
            else
            {
                .writePlaneRow!{u8}(planes, ref source, target, keepGray)
            }
        }
    }

    // Decodes a frame through complete sample planes.
    mtd renderPlanes()->Image fail
        where ends .metadata
        where ends .coefficients
        where ends .nonzeroAc
        where ends .scanLine0
        where ends .scanLine1
        where ends .sampleBuf
        where lends me
    {
        var result: #returntype
        let gray   = .compsInFrame == 1
        let format = .precision > 8 ? (gray ? PixelFormat.Gray16 : .RGB16) : gray and .decOptions.keepJpegGrayscale ? .Gray8 : .BGR8
        try .decOptions.checkImage(.imageSizeX, .imageSizeY, format)

        var planes: SamplePlanes
        planes.maxH = Math.max(.compSampH[0], .compSampH[1], .compSampH[2], .compSampH[3])
        planes.maxV = Math.max(.compSampV[0], .compSampV[1], .compSampV[2], .compSampV[3])
        for component in .compsInFrame where planes.maxH % .compSampH[component] or planes.maxV % .compSampV[component]
        {
            fail UnsupportedFormatError{"JPEG component sampling ratios must divide the MCU sampling grid"}
        }

        if .losslessFlag
        {
            try .initFrame()
            try .decodeLosslessScans(ref planes)
        }
        else
        {
            try .start()
        }

        result.init(.imageSizeX, .imageSizeY, format)
        if not .decOptions.decodePixels
        {
            result.metadata = #move .metadata
            return result
        }

        if not .losslessFlag
        {
            try .transformPlanes(ref planes)
        }

        switch .compsInFrame
        {
        case 1:  planes.color = .Gray
        case 3:  planes.color = .scanType == RGBH1V1 or .scanType == RgbGeneric ? .Rgb : .Chroma
        default: planes.color = .adobeTransform == 2 ? .InkChroma : .hasAdobeMarker ? .InvertedInk : .Ink
        }

        let limit = (1_u32 << .precision) - 1
        let range = .precision > 8 ? 65535_u32 : 255_u32
        planes.scale.resize(limit + 1)
        for ref entry, value in planes.scale
        {
            deref entry = cast(u16, (cast(u32, value) * range + limit / 2) / limit)
        }

        result.allocPixels()
        let source: *const Decoder      = me
        let shared: *const SamplePlanes = ref planes
        let parts = result.storedBands(cast(u64, RowsPerBatch))
        parallel for |source, shared, parts, format| batch in parts.count()
        {
            // An image stores its rows from the bottom, so the first part has the last rows.
            let end = source.imageSizeY - cast(s32, batch) * RowsPerBatch
            source.writePlaneRows(shared, parts[batch], format, Math.max(end - RowsPerBatch, 0), end)
        }

        result.metadata = #move .metadata
        return result
    }
}
