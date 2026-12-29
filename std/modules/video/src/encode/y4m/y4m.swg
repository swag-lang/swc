//! Format: YUV4MPEG2 (Y4M) encoder component.
//! Supported: Progressive 8-bit 4:4:4, 4:2:2, 4:2:0, and 4:1:1 limited-range planar output from 8-bit RGB/BGR images.
//! Not supported: Audio, alpha preservation, interlacing, monochrome output, full-range output, and compression.
//! Role: This file owns stream headers, frame markers, RGB-to-planar conversion, and top-level encoding.
//
#global namespace Y4m

using Core, Core.Errors, Core.Math, Pixel

// Unpack one channel from four RGB24 or RGB32 pixels into the low lanes.
private const First24  = cast(Simd.U8x16, [0_u8, 3, 6, 9, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128])
private const Second24 = cast(Simd.U8x16, [1_u8, 4, 7, 10, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128])
private const Third24  = cast(Simd.U8x16, [2_u8, 5, 8, 11, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128])
private const First32  = cast(Simd.U8x16, [0_u8, 4, 8, 12, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128])
private const Second32 = cast(Simd.U8x16, [1_u8, 5, 9, 13, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128])
private const Third32  = cast(Simd.U8x16, [2_u8, 6, 10, 14, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128])

// Each shuffled group puts four channels in its low dword. Interleaving the two
// dwords fills all eight lanes of the widened calculation.
#[Swag.Inline]
private func widenChannel8(first, second, mask: Simd.U8x16)->Simd.U16x8
{
    let low  = cast #bit(Simd.U32x4, Simd.shuffle(first, mask))
    let high = cast #bit(Simd.U32x4, Simd.shuffle(second, mask))
    return Simd.widenLow(cast #bit(Simd.U8x16, Simd.interleaveLow(low, high)))
}

#[Swag.Inline]
private func convertPixels!{Pixels: u64}(source: [..] const u8, target: [..] u8, at, group, groupBytes: u64, redMask, greenMask, blueMask: Simd.U8x16)->struct {cb: Simd.S16x8, cr: Simd.S16x8}
{
    let first = Slice.loadAt!{Simd.U8x16}(source, at)
    var redLanes, greenLanes, blueLanes: Simd.U16x8
    #static if Pixels == 8
    {
        let second = Slice.loadAt!{Simd.U8x16}(source, at + groupBytes)
        redLanes   = widenChannel8(first, second, redMask)
        greenLanes = widenChannel8(first, second, greenMask)
        blueLanes  = widenChannel8(first, second, blueMask)
    }
    else
    {
        redLanes   = Simd.widenLow(Simd.shuffle(first, redMask))
        greenLanes = Simd.widenLow(Simd.shuffle(first, greenMask))
        blueLanes  = Simd.widenLow(Simd.shuffle(first, blueMask))
    }

    // The luma accumulator is unsigned and fits in 16 bits. Both chroma sums fit in signed lanes.
    let y    = cast #bit(Simd.S16x8, ((66 * redLanes + 129 * greenLanes + 25 * blueLanes + 128) >> 8) + 16)
    let luma = Simd.packUnsigned(y, y)
    #static if Pixels == 8
    {
        Slice.storeAt(target, group, cast #bit(Simd.U64x2, luma)[0])
    }
    else
    {
        Slice.storeAt(target, group, cast #bit(Simd.U32x4, luma)[0])
    }

    let signedRed   = cast #bit(Simd.S16x8, redLanes)
    let signedGreen = cast #bit(Simd.S16x8, greenLanes)
    let signedBlue  = cast #bit(Simd.S16x8, blueLanes)
    return {cb: ((-38 * signedRed - 74 * signedGreen + 112 * signedBlue + 128) >> 8) + 128,
            cr: ((112 * signedRed - 94 * signedGreen - 18 * signedBlue + 128) >> 8) + 128}
}

#[Swag.Inline]
private func storeChroma8!{StepX: u64, StepY: u64}(target: [..] u8, at: u64, samples: Simd.S16x8)
{
    #static if StepX == 1
    {
        Slice.storeAt(target, at, cast #bit(Simd.U64x2, Simd.packUnsigned(samples, samples))[0])
    }
    else
    {
        const Count = cast(s32, StepX * StepY)
        let pairs = Simd.mulAddPairs(samples, Simd.splat(1_s16))

        // The averages fit in a byte, so one shuffle writes four samples.
        const Bytes = cast(Simd.U8x16, [0_u8, 4, 8, 12, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128])
        const Shift = StepY == 2 ? 2_u32 : 1_u32
        let averaged = cast #bit(Simd.U8x16, (pairs + Count / 2) >> Shift)
        Slice.storeAt(target, at, cast #bit(Simd.U32x4, Simd.shuffle(averaged, Bytes))[0])
    }
}

#[Swag.Inline]
private func storeChroma4!{StepX: u64, StepY: u64}(target: [..] u8, at: u64, samples: Simd.S16x8)
{
    #static if StepX == 1
    {
        Slice.storeAt(target, at, cast #bit(Simd.U32x4, Simd.packUnsigned(samples, samples))[0])
    }
    else
    {
        let pairs = Simd.mulAddPairs(samples, Simd.splat(1_s16))
        const Count = cast(s32, StepX * StepY)
        target[at]     = cast(u8, (pairs[0] + Count / 2) / Count)
        target[at + 1] = cast(u8, (pairs[1] + Count / 2) / Count)
    }
}

// Returns the stored row `row` of `image`, which starts from the bottom.
#[Swag.Inline]
private func rowOf(image: *const Image, row: u64)->[..] const u8
{
    let stride = cast(u64, image.rowStride)
    return image.pixels.toSlice()[row * stride until (row + 1) * stride]
}

// Converts the chroma rows from `first` until `end`. The three outputs start at the first row that they get.
private func convertPlaneRows!{StepX: u64, StepY: u64}(image: *const Image, width, height, chromaWidth, first, end: u64, luma, cb, cr: [..] u8)
{
    let redIndex  = image.pixelFormat == .RGB8 or image.pixelFormat == .RGBA8 ? 0_u64 : 2_u64
    let blueIndex = 2 - redIndex
    let pixelSize = image.bytesPerPixel
    const Samples = StepX * StepY
    let firstMask = pixelSize == 4 ? First32 : First24
    let greenMask = pixelSize == 4 ? Second32 : Second24
    let thirdMask = pixelSize == 4 ? Third32 : Third24
    let redMask   = redIndex == 0 ? firstMask : thirdMask
    let blueMask  = redIndex == 0 ? thirdMask : firstMask

    // RGB24 needs at least 16 readable bytes for a packed load. The scalar tail handles
    // any complete chroma footprints left at the end of that row.
    let groups     = (pixelSize == 4 ? width : Math.max(width, 2_u64) - 2) / 4
    let wideGroups = groups / 2
    let groupBytes = pixelSize * 4

    for cy in first until end
    {
        let y      = cy * StepY
        let input  = rowOf(image, height - 1 - y)
        let output = luma[(cy - first) * StepY * width until]
        let cbRow  = cb[(cy - first) * chromaWidth until (cy - first + 1) * chromaWidth]
        let crRow  = cr[(cy - first) * chromaWidth until (cy - first + 1) * chromaWidth]
        let below: [..] const u8 = StepY == 2 ? rowOf(image, height - 2 - y) : []
        for group in wideGroups
        {
            let x      = group * 8
            var chroma = convertPixels!{8}(input, output, x * pixelSize, x, groupBytes, redMask, greenMask, blueMask)
            #static if StepY == 2
            {
                let next = convertPixels!{8}(below, output, x * pixelSize, width + x, groupBytes, redMask, greenMask, blueMask)
                chroma.cb += next.cb
                chroma.cr += next.cr
            }

            storeChroma8!{StepX, StepY}(cbRow, x / StepX, chroma.cb)
            storeChroma8!{StepX, StepY}(crRow, x / StepX, chroma.cr)
        }

        for group in wideGroups * 2 until groups
        {
            let x      = group * 4
            var chroma = convertPixels!{4}(input, output, x * pixelSize, x, groupBytes, redMask, greenMask, blueMask)
            #static if StepY == 2
            {
                let next = convertPixels!{4}(below, output, x * pixelSize, width + x, groupBytes, redMask, greenMask, blueMask)
                chroma.cb += next.cb
                chroma.cr += next.cr
            }

            storeChroma4!{StepX, StepY}(cbRow, x / StepX, chroma.cb)
            storeChroma4!{StepX, StepY}(crRow, x / StepX, chroma.cr)
        }

        for cx in groups * 4 / StepX until chromaWidth
        {
            let x = cx * StepX
            var sumCb, sumCr: s32
            for dy in StepY
            {
                let source = dy ? below : input
                for dx in StepX
                {
                    let first = (x + dx) * pixelSize
                    let pixel = source[first until first + pixelSize]
                    let r     = cast(s32, pixel[redIndex])
                    let g     = cast(s32, pixel[1])
                    let b     = cast(s32, pixel[blueIndex])

                    // The BT.601 coefficients already keep Y in 16–235 and Cb/Cr in 16–240.
                    output[dy * width + x + dx] = cast(u8, (((66 * r + 129 * g + 25 * b + 128) >> 8) + 16))
                    sumCb += ((-38 * r - 74 * g + 112 * b + 128) >> 8) + 128
                    sumCr += ((112 * r - 94 * g - 18 * b + 128) >> 8) + 128
                }
            }

            cbRow[cx] = cast(u8, ((sumCb + cast(s32, Samples / 2)) / cast(s32, Samples)))
            crRow[cx] = cast(u8, ((sumCr + cast(s32, Samples / 2)) / cast(s32, Samples)))
        }
    }
}

private func convertPlanes!{StepX: u64, StepY: u64}(image: *const Image, width, height, chromaWidth, chromaHeight: u64, luma, cb, cr: [..] u8)
{
    const MinParallelPixels = StepX == 1 ? 3840_u64 * 2160 : 1920_u64 * 1080
    let workers = width * height >= MinParallelPixels ? Swag.workerCount() : 1_u32
    let bands   = Math.min(cast(u64, workers), (chromaHeight + 47) / 48)
    if bands <= 1
    {
        convertPlaneRows!{StepX, StepY}(image, width, height, chromaWidth, 0, chromaHeight, luma, cb, cr)
        return
    }

    // Each chroma row owns its complete luma footprint, including both rows in 4:2:0.
    let lumaLanes = Swag.lanesOf(luma, width * StepY, bands)
    let cbLanes   = Swag.lanesOf(cb, chromaWidth, bands)
    let crLanes   = Swag.lanesOf(cr, chromaWidth, bands)
    parallel for |image, width, height, chromaWidth, const lumaLanes, const cbLanes, const crLanes| index in cbLanes.count()
    {
        let first = cbLanes.firstRow(index)
        let end   = cbLanes.firstRow(index + 1)
        convertPlaneRows!{StepX, StepY}(image, width, height, chromaWidth, first, end, lumaLanes[index], cbLanes[index], crLanes[index])
    }
}

// Each packed pixel uses two byte pairs: red and green, then blue and green.
private const Rgb24 = cast(Simd.U8x16, [0_u8, 1, 2, 1, 3, 4, 5, 4, 6, 7, 8, 7, 9, 10, 11, 10])
private const Bgr24 = cast(Simd.U8x16, [2_u8, 1, 0, 1, 5, 4, 3, 4, 8, 7, 6, 7, 11, 10, 9, 10])
private const Rgb32 = cast(Simd.U8x16, [0_u8, 1, 2, 1, 4, 5, 6, 5, 8, 9, 10, 9, 12, 13, 14, 13])
private const Bgr32 = cast(Simd.U8x16, [2_u8, 1, 0, 1, 6, 5, 4, 5, 10, 9, 8, 9, 14, 13, 12, 13])

// Split the luma green weight so both signed pair accumulators stay in range.
private const YWeights  = cast(Simd.S8x16, [66_s8, 60, 25, 69, 66, 60, 25, 69, 66, 60, 25, 69, 66, 60, 25, 69])
private const CbWeights = cast(Simd.S8x16, [-38_s8, -74, 112, 0, -38, -74, 112, 0, -38, -74, 112, 0, -38, -74, 112, 0])
private const CrWeights = cast(Simd.S8x16, [112_s8, -94, -18, 0, 112, -94, -18, 0, 112, -94, -18, 0, 112, -94, -18, 0])

#[Swag.Inline]
private func channelFour(packed: Simd.U8x16, weights: Simd.S8x16, bias: s32)->Simd.S32x4
{
    let pairs = Simd.mulAddPairs(packed, weights)
    let sum   = Simd.mulAddPairs(pairs, Simd.splat(1_s16))
    return ((sum + 128) >> 8) + bias
}

#[Swag.Inline]
private func convertFourPacked411(source: Simd.U8x16, luma, cb, cr: [..] u8, at: u64, pixelMask: Simd.U8x16)
{
    let packed = Simd.shuffle(source, pixelMask)
    let y      = channelFour(packed, YWeights, 16)
    let u      = channelFour(packed, CbWeights, 128)
    let v      = channelFour(packed, CrWeights, 128)
    let words  = Simd.packSigned(y, y)
    Slice.storeAt(luma, at * 4, cast #bit(Simd.U32x4, Simd.packUnsigned(words, words))[0])
    cb[at] = cast(u8, ((Swag.vecReduceAdd(u) + 2) >> 2))
    cr[at] = cast(u8, ((Swag.vecReduceAdd(v) + 2) >> 2))
}

// Converts the rows from `firstRow` until `endRow`. The three outputs start at the first row that they get.
private func convertPlaneRows411(image: *const Image, width, height, chromaWidth, firstRow, endRow: u64, luma, cb, cr: [..] u8)
{
    let redFirst  = image.pixelFormat == .RGB8 or image.pixelFormat == .RGBA8
    let pixelSize = image.bytesPerPixel
    let pixelMask = pixelSize == 4 ? (redFirst ? Rgb32 : Bgr32) : (redFirst ? Rgb24 : Bgr24)
    let groupSize = pixelSize * 4
    let complete  = pixelSize == 3 ? chromaWidth - 1 : chromaWidth
    for row in firstRow until endRow
    {
        let source = rowOf(image, height - 1 - row)
        let start  = row - firstRow
        let y      = luma[start * width until (start + 1) * width]
        let u      = cb[start * chromaWidth until (start + 1) * chromaWidth]
        let v      = cr[start * chromaWidth until (start + 1) * chromaWidth]
        for group in complete
        {
            let packed = Slice.loadAt!{Simd.U8x16}(source, group * groupSize)
            convertFourPacked411(packed, y, u, v, group, pixelMask)
        }

        if pixelSize == 3
        {
            // The final four RGB24 pixels have only twelve readable bytes.
            let end  = complete * groupSize
            let low  = Slice.loadAt!{u64}(source, end)
            let high = cast(u64, Slice.loadAt!{u32}(source, end + 8))
            let tail = cast #bit(Simd.U8x16, cast(Simd.U64x2, [low, high]))
            convertFourPacked411(tail, y, u, v, complete, pixelMask)
        }
    }
}

private func convertPlanes411(image: *const Image, width, height, chromaWidth: u64, luma, cb, cr: [..] u8)
{
    const MinParallelPixels = 1920_u64 * 1080
    let workers = width * height >= MinParallelPixels ? Swag.workerCount() : 1_u32
    let bands   = Math.min(cast(u64, workers), (height + 47) / 48)
    if bands <= 1
    {
        convertPlaneRows411(image, width, height, chromaWidth, 0, height, luma, cb, cr)
        return
    }

    let lumaLanes = Swag.lanesOf(luma, width, bands)
    let cbLanes   = Swag.lanesOf(cb, chromaWidth, bands)
    let crLanes   = Swag.lanesOf(cr, chromaWidth, bands)
    parallel for |image, width, height, chromaWidth, const lumaLanes, const cbLanes, const crLanes| index in lumaLanes.count()
    {
        let first = lumaLanes.firstRow(index)
        let end   = lumaLanes.firstRow(index + 1)
        convertPlaneRows411(image, width, height, chromaWidth, first, end, lumaLanes[index], cbLanes[index], crLanes[index])
    }
}

// Writes YUV4MPEG2 streams one frame at a time.
//
// The format carries no audio. This encoder writes progressive 8-bit limited-range BT.601 planes;
// the selected 4:2:0 or 4:2:2 layout averages chroma over its sampling footprint.
struct Encoder
{
    internal
    {
        width:    u64     // Geometry the stream was opened with.
        height:   u64
        payload:  Array!{u8}        // Scratch storage of one encoded frame.
        options:  EncodeOptions     // Chroma layout applied to every frame.
        hasFrame: bool              // Whether at least one complete frame was written.
    }
}

impl IEncoder for Encoder
{
    mtd impl format()->StreamFormat => {"Y4M - YUV4MPEG2 video", ".y4m"}

    mtd impl begin(sink: *ByteSink, info: StreamInfo, options: maybe any) fail
        where ends me
        where me apart from sink, options
        where ends any ConcatBuffer
        where ends sink
        where sink apart from me, options
    {
        .width  = cast(u64, info.width)
        .height = cast(u64, info.height)
        if options.buffer != null
        {
            Swag.assert(Swag.kindOf(options) == EncodeOptions)
            .options = assume cast(EncodeOptions, options)
        }

        if (.options.chroma == .Yuv420 or .options.chroma == .Yuv422) and info.width & 1
        {
            fail BadParameterError{"Y4M 4:2:2 and 4:2:0 output needs an even frame width"}
        }

        if .options.chroma == .Yuv420 and info.height & 1
        {
            fail BadParameterError{"Y4M 4:2:0 output needs an even frame height"}
        }

        if .options.chroma == .Yuv411 and info.width & 3
        {
            fail BadParameterError{"Y4M 4:1:1 output needs a frame width divisible by four"}
        }

        var chromaTag = "C444 XYSCSS=444"
        switch .options.chroma
        {
        case .Yuv411: chromaTag = "C411 XYSCSS=411"
        case .Yuv420: chromaTag = "C420jpeg XYSCSS=420JPEG"
        case .Yuv422: chromaTag = "C422 XYSCSS=422"
        case .Yuv444: chromaTag = "C444 XYSCSS=444"
        }

        let header = Format.toString("% W% H% F%:% Ip A0:0 % XCOLORRANGE=LIMITED\n",
                                     StreamSignature,
                                     info.width,
                                     info.height,
                                     info.frameRate.numerator(),
                                     info.frameRate.denominator(),
                                     chromaTag)
        try sink.writeText(header.toString())
    }

    mtd impl addFrame(sink: *ByteSink, image: Image) fail
        where ends me
        where me apart from sink, image
        where lends me
        where ends any ConcatBuffer
        where ends sink
        where sink apart from me, image
        where lends sink
        where waits
    {
        // The frame is read pixel by pixel as interleaved 8-bit colour: any other layout would
        // be read at the wrong stride and with the wrong channel meaning.
        switch image.pixelFormat
        {
        case .RGB8, .RGBA8, .BGR8, .BGRA8: break
        default: fail UnsupportedFormatError{"Y4M frames need an interleaved 8-bit RGB or BGR image"}
        }

        let chromaSize = .chromaWidth() * .chromaHeight()
        let pixelBytes = .width * .height + chromaSize * 2
        let headerSize = FrameMarker.count + 1
        if let reserved = try sink.reserveMemory(headerSize + pixelBytes)
        {
            Slice.copy(reserved[until FrameMarker.count], FrameMarker)
            reserved[FrameMarker.count] = '\n'
            .convert(ref image, reserved[headerSize until])
        }
        else
        {
            var payload = #move .payload
            payload.resize(pixelBytes)
            .convert(ref image, payload.toSlice())
            try sink.writeText(FrameMarker)
            try sink.writeText("\n")
            try sink.write(payload.toSlice())
            .payload = #move payload
        }

        .hasFrame = true
    }

    mtd impl end(_: *ByteSink) fail
    {
        if not .hasFrame
        {
            fail BadParameterError{"Y4M stream needs at least one frame"}
        }
    }
}

private impl Encoder
{
    mtd const chromaWidth()->u64 => .options.chroma == .Yuv444 ? .width :
                                    .options.chroma == .Yuv411 ? .width / 4 : .width / 2
    mtd const chromaHeight()->u64 => .options.chroma == .Yuv420 ? .height / 2 : .height

    // Writes the planes of `image` to `samples`, which has room for the three of them.
    mtd const convert(image: *const Image, samples: [..] u8)
        where lends samples
    {
        let width        = .width
        let height       = .height
        let chromaWidth  = .chromaWidth()
        let chromaHeight = .chromaHeight()
        let planes       = Swag.splitAt(samples, width * height)
        let chromas      = Swag.splitAt(planes.after, chromaWidth * chromaHeight)
        let luma         = planes.before
        let cb           = chromas.before
        let cr           = chromas.after
        switch .options.chroma
        {
        case .Yuv411: convertPlanes411(image, width, height, chromaWidth, luma, cb, cr)
        case .Yuv420: convertPlanes!{2, 2}(image, width, height, chromaWidth, chromaHeight, luma, cb, cr)
        case .Yuv422: convertPlanes!{2, 1}(image, width, height, chromaWidth, chromaHeight, luma, cb, cr)
        case .Yuv444: convertPlanes!{1, 1}(image, width, height, chromaWidth, chromaHeight, luma, cb, cr)
        }
    }
}
