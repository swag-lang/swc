#global #[Swag.StrictSafety]

//! Shares the lossless encoder of WebP between workers.
//! Each task fills its own rows of one picture, or its own fragment, that the encoder joins after they end.
//
#global namespace Webp

using Core, Core.Math.Simd

struct EncodePackRows!{Pixel}
{
    source:       [..] const u8
    destination:  [..] Pixel     // Rows of the packed picture, from `firstRow`.
    firstRow:     s32
    width, height, stride: s32
    format:       PixelFormat
    pixelBytes:   u8
    ordinaryRows: s32
    solidColor:   u32
}

// What every fragment of a picture is written with.
struct EncodeFragmentSetup
{
    channels: EncodeChannels
    #[Swag.View]
    alphaCodes: [..] const u32
}

impl EncodePackRows
{
    // The bytes of row `y`, counted from the top of the picture.
    #[Swag.Inline]
    mtd const sourceRow(y: s32)->[..] const u8
        where result from .source
    {
        let start = cast(u64, .height - y - 1) * cast(u64, .stride)
        return .source[start until start + cast(u64, .width) * .pixelBytes]
    }

    #[Swag.Inline]
    mtd const destinationRow(y: s32)->[..] Pixel
        where result from .destination
    {
        let start = cast(u64, y - .firstRow) * cast(u64, .width)
        return .destination[start until start + cast(u64, .width)]
    }
}

impl Encoder
{
    func packCompactGrayRows(rows: *const EncodePackRows!{u8}, first, last: s32)
    {
        using Math.Simd

        let width = cast(u64, rows.width)
        for y in first until last
        {
            let input  = rows.sourceRow(y)
            let top    = rows.sourceRow(y - 1)
            let output = rows.destinationRow(y)
            var byteIndex: u64
            while byteIndex + 16 <= width
            {
                Slice.storeAt(output, byteIndex, Slice.loadAt!{U8x16}(input, byteIndex) - Slice.loadAt!{U8x16}(top, byteIndex))
                byteIndex += 16
            }

            for at in byteIndex until width
            {
                output[at] = input[at] - #wrap top[at]
            }
        }
    }

    func predictFirstCompactGrayRow(rows: *const EncodePackRows!{u8})
    {
        let input  = rows.sourceRow(0)
        let output = rows.destinationRow(0)
        output[0] = input[0]
        for at in 1 until rows.width
        {
            output[at] = input[at] - #wrap input[at - 1]
        }
    }

    func packPixelRows!{Predict: bool, Pixel}(rows: *const EncodePackRows!{Pixel}, first, last: s32)
    {
        #static if Pixel == u8
        {
            packCompactGrayRows(rows, first, last)
        }
        else
        {
            #static if Predict
            {
                let ordinaryEnd = last
            }
            else
            {
                let ordinaryEnd = Math.max(first, Math.min(last, rows.ordinaryRows))
            }

            for y in first until ordinaryEnd
            {
                let input  = rows.sourceRow(y)
                let output = rows.destinationRow(y)
                #static if Predict
                {
                    let top = rows.sourceRow(y - 1)
                    switch rows.format
                    {
                    case .RGB8:       packPredictedRow!{false, false}(output, input, top, rows.width)
                    case .BGR8:       packPredictedRow!{true, false}(output, input, top, rows.width)
                    case .RGBA8:      packPredictedRow!{false, true}(output, input, top, rows.width)
                    case .BGRA8:      packPredictedRow!{true, true}(output, input, top, rows.width)
                    case .Gray8:      packPredictedGrayRow!{false}(output, input, top, rows.width)
                    case .GrayAlpha8: packPredictedGrayRow!{true}(output, input, top, rows.width)
                    default:          unreachable
                    }
                }
                else
                {
                    switch rows.format
                    {
                    case .RGB8:       packRow!{false, false}(output, input, rows.width)
                    case .BGR8:       packRow!{true, false}(output, input, rows.width)
                    case .RGBA8:      packRow!{false, true}(output, input, rows.width)
                    case .BGRA8:      packRow!{true, true}(output, input, rows.width)
                    case .Gray8:      packGrayRow!{false}(output, input, rows.width)
                    case .GrayAlpha8: packGrayRow!{true}(output, input, rows.width)
                    default:          unreachable
                    }
                }
            }

            #static if not Predict
            {
                if ordinaryEnd < last
                {
                    let rowWidth = cast(u64, rows.width)
                    Slice.fill(rows.destination[cast(u64, ordinaryEnd - rows.firstRow) * rowWidth until cast(u64, last - rows.firstRow) * rowWidth], rows.solidColor)
                }
            }
        }
    }

    func packPixels!{Pixel, Predict: bool = false}(image: Image, target: [..] Pixel, solidRows: s32 = 0, solidColor: u32 = 0)
        where lends image
        where lends target
    {
        let count  = cast(u64, image.width) * cast(u64, image.height)
        let source = image.pixels.toSlice()
        let rows   = EncodePackRows!{Pixel}{source, target, 0,
                                            image.width, image.height, image.rowStride, image.pixelFormat, image.bytesPerPixel, image.height - solidRows, solidColor}
        #static if Pixel == u8
        {
            const FirstRow = 1
            predictFirstCompactGrayRow(ref rows)
        }
        else if Predict
        {
            const FirstRow = 1
            packPixelRows!{false, Pixel}(ref rows, 0, FirstRow)
            predictFirstRow(rows.destinationRow(0), rows.width)
        }
        else
        {
            const FirstRow = 0
        }

        var partitions = 1_u32
        if count >= 6_000_000
        {
            let allocator = Memory.workerAllocator()
            if allocator
            {
                partitions = Math.min(4_u32, Swag.workerCount())
            }
        }

        if partitions < 3
        {
            packPixelRows!{Predict, Pixel}(ref rows, FirstRow, image.height)
            return
        }

        // Each turn packs the rows of its own part.
        let rowCount = cast(u64, rows.height - FirstRow)
        let rowWidth = cast(u64, rows.width)
        let partRows = (rowCount + partitions - 1) / partitions
        let parts    = Swag.partsOf(target[FirstRow * rowWidth to], partRows * rowWidth)
        let ordinary = rows.ordinaryRows
        let (width, height, stride) = (image.width, image.height, image.rowStride)
        let (format, pixelBytes) = (image.pixelFormat, image.bytesPerPixel)
        parallel for |source, const parts, partRows, width, height, stride, format, pixelBytes, ordinary, solidColor| lane in parts.count()
        {
            let part  = parts[lane]
            let first = FirstRow + cast(s32, lane * partRows)
            let work  = EncodePackRows!{Pixel}{source, part, first, width, height, stride, format, pixelBytes, ordinary, solidColor}
            packPixelRows!{Predict, Pixel}(ref work, first, first + cast(s32, part.count / cast(u64, width)))
        }
    }

    func writePredictedPixels!{Alpha: bool, Gray: bool, Pixel, NarrowChroma: bool = false}(writer: *EncodeBitWriter, pixels: [..] const Pixel, channels: EncodeChannels, alphaCodes: [..] const u32 = [])
        where ends writer.bytes
        where lends alphaCodes
        where lends channels
        where lends pixels
    {
        const MaxPartitions      = 4
        const PixelsPerPartition = 2_000_000_u64
        const ScratchLimit       = 160_u64 * 1024 * 1024

        // An RGB literal uses up to 39 bits, a gray literal up to 15, and
        // alpha can add 15. Array growth may double the fragment capacity.
        const MaxLiteralBytes = Gray ? (Alpha ? 4_u64 : 2_u64) : (Alpha ? 7_u64 : 5_u64)

        let estimated  = Math.min(cast(u64, MaxPartitions), pixels.count / PixelsPerPartition)
        let canSplit   = estimated >= 3 and pixels.count <= ScratchLimit / (2 * MaxLiteralBytes)
        let partitions = canSplit ? Math.min(estimated, cast(u64, Swag.workerCount())) : 1
        let allocator  = Memory.workerAllocator()
        if partitions < 3 or
           not allocator or
           not preferParallelPayload!{Alpha, Gray, Pixel, NarrowChroma}(pixels, alphaCodes)
        {
            writePixels!{true, false, Pixel, Alpha, Gray, NarrowChroma}(writer, pixels, channels, predictedAlphaCodes: alphaCodes)
            return
        }

        // Cut between unequal pixels. The run before each cut ends in that partition,
        // and the first pixel after the cut has the same literal as the serial stream.
        var cuts: [MaxPartitions + 1] u64
        cuts[partitions] = pixels.count
        for partition in 1 until partitions
        {
            var end = Math.max(cuts[partition - 1], pixels.count * partition / partitions)
            if end < pixels.count and pixels[end] == pixels[end - 1]
            {
                end += repeatedPixelCount!{Pixel}(pixels[end to], pixels[end])
            }

            cuts[partition] = end
        }

        var fragments: [MaxPartitions] EncodeBitWriter
        let setup   = EncodeFragmentSetup{channels, alphaCodes}
        var outputs = Swag.lanesOf(fragments, 1, MaxPartitions)
        var tasks:     Swag.TaskGroup
        for partition in partitions
        {
            let segment = pixels[cuts[partition] until cuts[partition + 1]]
            let output  = outputs.take()
            if not segment.count
            {
                continue
            }

            tasks.spawn(func|segment, output, allocator, const setup|()
            {
                Memory.withAllocator(allocator)
                {
                    var fragment: EncodeBitWriter
                    fragment.reserve(segment.count * (Alpha ? 2 : 1))
                    writePixels!{true, false, Pixel, Alpha, Gray, NarrowChroma}(ref fragment, segment, setup.channels, predictedAlphaCodes: setup.alphaCodes)
                    output[0] = #move fragment
                }
            })
        }

        tasks.wait()

        var size = 8_u64
        for partition in partitions
        {
            size += fragments[partition].written + 1
        }

        writer.reserve(size)
        for partition in partitions
        {
            writer.appendFragment(ref fragments[partition])
            fragments[partition].bytes.free()
        }
    }
}
