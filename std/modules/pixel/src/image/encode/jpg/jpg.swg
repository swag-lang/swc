//! Format: Joint Photographic Experts Group (JPEG) encoder component.
//! Supported: Sequential and progressive Huffman-coded output from 8-bit RGB/BGR and grayscale images.
//! Not supported: Arithmetic, lossless, CMYK/YCCK, and alpha output.
//! Role: This file owns marker emission, component metadata, and top-level encoding.
//
#global namespace Jpg
#global #[Swag.StrictSafety]

using Core, Core.Errors

private
{
    struct SOF0InfoType
    {
        marker:        u16
        length:        u16
        precision:     u8
        height:        u16
        width:         u16
        numComponents: u8

        idy:  u8
        hvy:  u8
        qty:  u8
        idcb: u8
        hvcb: u8
        qtcb: u8
        idcr: u8
        hvcr: u8
        qtcr: u8
    }

    struct SOSInfoType
    {
        marker:        u16
        length:        u16
        numComponents: u8

        idy:  u8
        hty:  u8
        idcb: u8
        htcb: u8
        idcr: u8
        htcr: u8
        ss:   u8
        se:   u8
        bf:   u8
    }

    struct DQTInfoType
    {
        marker:   u16
        length:   u16
        infoQty:  u8
        tableY:   [64] u8
        infoQtcb: u8
        tableCb:  [64] u8
    }

    struct DHTInfoType
    {
        marker:      u16
        length:      u16
        infoHTYDC:   u8
        nrcodesYDC:  [16] u8
        valuesYDC:   [12] u8
        infoHTYAC:   u8
        nrcodesYAC:  [16] u8
        valuesYAC:   [162] u8
        infoHTCbDC:  u8
        nrcodesCbDC: [16] u8
        valuesCbDC:  [12] u8
        infoHTCbAC:  u8
        nrcodesCbAC: [16] u8
        valuesCbAC:  [162] u8
    }

    internal const SOF0info = SOF0InfoType{0xFFC0, 17, 8, 0, 0, 3, 1, 0x11, 0, 2, 0x11, 1, 3, 0x11, 1}
    internal const SOSinfo  = SOSInfoType{0xFFDA, 12, 3, 1, 0, 2, 0x11, 3, 0x11, 0, 0x3F, 0}

    // Bytes the encoder stages before handing them to the output buffer.
    //
    // The entropy coder produces one byte at a time, and appending each of them to a
    // `ConcatBuffer` costs more than the coding itself; staging turns that into one append
    // per full buffer.
    internal const OutBufSize = 4096
    const MaxImageDimension   = 65_528

    // Smaller scans finish before the workers pay for their start and for joining the fragments.
    const ParallelScanPixels = 262_144

    // Components covered by one unit of a scan, and their relative resolution.
    internal enum ScanUnits
    {
        Gray        // One block of the only component.
        Full        // One block of each component.
        Half        // Two luma blocks side by side for one block of each chroma component.
        Quarter     // Four luma blocks for one block of each chroma component.
    }

    // Standard prefixes use up to 16 bits and DC amplitudes up to 11 bits.
    internal const PackedLengthShift = 27
    internal const PackedBitsMask    = (1_u32 << PackedLengthShift) - 1

    internal const ZigZag: [?] u8 = [
        0, 1, 5, 6, 14, 15, 27, 28, 2, 4, 7, 13, 16, 26, 29, 42, 3, 8, 12, 17, 25, 30,
        41, 43, 9, 11, 18, 24, 31, 40, 44, 53, 10, 19, 23, 32, 39, 45, 52, 54, 20, 22, 33, 38,
        46, 51, 55, 60, 21, 34, 37, 47, 50, 56, 59, 61, 35, 36, 48, 49, 57, 58, 62, 63]

    internal const LuminanceQt: [?] u8 = [
        16, 11, 10, 16, 24, 40, 51, 61, 12, 12, 14, 19, 26, 58, 60, 55, 14, 13, 16, 24, 40, 57, 69, 56, 14, 17, 22, 29, 51, 87, 80, 62,
        18, 22, 37, 56, 68, 109, 103, 77, 24, 35, 55, 64, 81, 104, 113, 92, 49, 64, 78, 87, 103, 121, 120, 101, 72, 92, 95, 98, 112, 100, 103, 99]

    internal const ChrominanceQt: [?] u8 = [
        17, 18, 24, 47, 99, 99, 99, 99, 18, 21, 26, 66, 99, 99, 99, 99, 24, 26, 56, 99, 99, 99, 99, 99, 47, 66, 99, 99, 99, 99, 99, 99,
        99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99]

    // Fixed-point coefficients of the colour conversion, in 16.16. The rounding of each one is
    // part of the sample the transform receives.
    internal const CoeffYR  = cast(s32, (65536.0 * 0.299 + 0.5))
    internal const CoeffYG  = cast(s32, (65536.0 * 0.587 + 0.5))
    internal const CoeffYB  = cast(s32, (65536.0 * 0.114 + 0.5))
    internal const CoeffCbR = -cast(s32, (65536.0 * 0.16874 + 0.5))
    internal const CoeffCbG = -cast(s32, (65536.0 * 0.33126 + 0.5))
    internal const CoeffCbB = 32768
    internal const CoeffCrR = 32768
    internal const CoeffCrG = -cast(s32, (65536.0 * 0.41869 + 0.5))
    internal const CoeffCrB = -cast(s32, (65536.0 * 0.08131 + 0.5))

    // Byte permutations that lift one colour channel of four pixels into four 32-bit lanes.
    const RedLanes   = cast(Math.Simd.U8x16, [2_u8, 0x80, 0x80, 0x80, 5, 0x80, 0x80, 0x80, 8, 0x80, 0x80, 0x80, 11, 0x80, 0x80, 0x80])
    const GreenLanes = cast(Math.Simd.U8x16, [1_u8, 0x80, 0x80, 0x80, 4, 0x80, 0x80, 0x80, 7, 0x80, 0x80, 0x80, 10, 0x80, 0x80, 0x80])
    const BlueLanes  = cast(Math.Simd.U8x16, [0_u8, 0x80, 0x80, 0x80, 3, 0x80, 0x80, 0x80, 6, 0x80, 0x80, 0x80, 9, 0x80, 0x80, 0x80])

    // In a three-byte layout the second read begins eight bytes into the row, so it
    // ends at the last pixel. Its first four lanes have higher byte offsets.
    const RedLanesHigh   = cast(Math.Simd.U8x16, [6_u8, 0x80, 0x80, 0x80, 9, 0x80, 0x80, 0x80, 12, 0x80, 0x80, 0x80, 15, 0x80, 0x80, 0x80])
    const GreenLanesHigh = cast(Math.Simd.U8x16, [5_u8, 0x80, 0x80, 0x80, 8, 0x80, 0x80, 0x80, 11, 0x80, 0x80, 0x80, 14, 0x80, 0x80, 0x80])
    const BlueLanesHigh  = cast(Math.Simd.U8x16, [4_u8, 0x80, 0x80, 0x80, 7, 0x80, 0x80, 0x80, 10, 0x80, 0x80, 0x80, 13, 0x80, 0x80, 0x80])

    const RedLanes4   = cast(Math.Simd.U8x16, [2_u8, 0x80, 0x80, 0x80, 6, 0x80, 0x80, 0x80, 10, 0x80, 0x80, 0x80, 14, 0x80, 0x80, 0x80])
    const GreenLanes4 = cast(Math.Simd.U8x16, [1_u8, 0x80, 0x80, 0x80, 5, 0x80, 0x80, 0x80, 9, 0x80, 0x80, 0x80, 13, 0x80, 0x80, 0x80])
    const BlueLanes4  = cast(Math.Simd.U8x16, [0_u8, 0x80, 0x80, 0x80, 4, 0x80, 0x80, 0x80, 8, 0x80, 0x80, 0x80, 12, 0x80, 0x80, 0x80])
}

// Encodes JPEG images with configurable quality.
//
// The encoder is opaque; pass [[Pixel.Jpg.EncodeOptions]] through the generic image
// encoding API to control quality.
internal struct Encoder {}

// The state of the encoding of one picture: the source, the quantization and Huffman tables, and the 8x8 block being transformed.
struct Writer
{
    private
    {
        imageX: u16
        imageY: u16
        #[Swag.View]
        pixels:         [..] const u8 = []     // Rows from the bottom one up. A block is named by the position of its top left pixel.
        pixelSize:      u32
        stride:         u64
        colorLanes:     Math.Simd.U8x16
        greenLanes:     Math.Simd.U8x16
        colorLanesHigh: Math.Simd.U8x16
        greenLanesHigh: Math.Simd.U8x16
        rightOffset:    u32

        redOffset:  u32
        blueOffset: u32

        stream: ConcatBuffer     // Output of the encoder, which it takes from its caller meanwhile.

        bitBuffer: u64     // Pending entropy bits, right-aligned in the accumulator.
        bitCount:  u32     // Number of valid bits held in 'bitBuffer'.

        outBuf:   [OutBufSize] u8     // Bytes staged before they reach 'stream'.
        outCount: u32     // Bytes currently staged in 'outBuf'.

        scaleFactor: u8 = 10     // Quality scale applied to the quantization tables.

        dqtInfo: DQTInfoType     // Quantization table segment.
        dhtInfo: DHTInfoType     // Huffman table segment.
        fdtblY:  [64] f32        // Scaled luma quantization table.
        fdtblCb: [64] f32        // Scaled chroma quantization table.

        // Samples of the current block, already level shifted.
        duY:  [64] s16     // Luma samples of the current block.
        duCb: [64] s16     // Blue-chroma samples of the current block.
        duCr: [64] s16     // Red-chroma samples of the current block.
        du:   [64] s16     // Quantized coefficients of the current block, in row order.
    }
}

impl Writer
{
    mtd setSource(image: *const Image, grayscale: bool)
        where .pixels keeps image
    {
        .imageX = cast(u16, image.width)
        .imageY = cast(u16, image.height)
        .pixels = image.pixels.toSlice()
        if grayscale
        {
            .pixelSize = 1
            .stride    = .imageX
            return
        }

        let hasAlpha = image.pixelFormat == .BGRA8 or image.pixelFormat == .RGBA8
        let redFirst = image.pixelFormat == .RGB8 or image.pixelFormat == .RGBA8
        .pixelSize = hasAlpha ? 4 : 3
        .stride    = cast(u64, .imageX) * .pixelSize
        let redLanes       = hasAlpha ? RedLanes4 : RedLanes
        let blueLanes      = hasAlpha ? BlueLanes4 : BlueLanes
        let greenLanes     = hasAlpha ? GreenLanes4 : GreenLanes
        let redLanesHigh   = hasAlpha ? RedLanes4 : RedLanesHigh
        let blueLanesHigh  = hasAlpha ? BlueLanes4 : BlueLanesHigh
        let greenLanesHigh = hasAlpha ? GreenLanes4 : GreenLanesHigh
        .colorLanes     = redFirst ? pairLanes(blueLanes, redLanes) : pairLanes(redLanes, blueLanes)
        .greenLanes     = pairLanes(greenLanes, greenLanes)
        .colorLanesHigh = redFirst ? pairLanes(blueLanesHigh, redLanesHigh) : pairLanes(redLanesHigh, blueLanesHigh)
        .greenLanesHigh = pairLanes(greenLanesHigh, greenLanesHigh)
        .rightOffset    = hasAlpha ? 16 : 8
        .redOffset      = redFirst ? 0 : 2
        .blueOffset     = 2 - .redOffset
    }

    // Gives the picture and its tables to `part`, which encodes with its own state and output.
    mtd const sharePicture(part: *Writer)
        where part.pixels keeps .pixels
    {
        part.imageX         = .imageX
        part.imageY         = .imageY
        part.pixels         = .pixels
        part.pixelSize      = .pixelSize
        part.stride         = .stride
        part.colorLanes     = .colorLanes
        part.greenLanes     = .greenLanes
        part.colorLanesHigh = .colorLanesHigh
        part.greenLanesHigh = .greenLanesHigh
        part.rightOffset    = .rightOffset
        part.redOffset      = .redOffset
        part.blueOffset     = .blueOffset
        part.fdtblY         = .fdtblY
        part.fdtblCb        = .fdtblCb
    }

    // Writes one block of each component.
    #[Swag.Inline]
    mtd writeUnit!{Units: ScanUnits, Complete: bool, Raw: bool}(at: u64, columns, rows: u32, dcy, dccb, dccr: *s16)
        where ends .stream
    {
        #static if Units == .Gray
        {
            .loadFromGray!{Complete}(at, columns, rows)
            .processDU!{true, Raw}(.duY, .fdtblY, dcy)
        }
        else
        {
            if .flatColorBlock(at, columns, rows)
            {
                let red   = cast(s32, .pixels[at + .redOffset])
                let green = cast(s32, .pixels[at + 1])
                let blue  = cast(s32, .pixels[at + .blueOffset])
                let y     = componentOf(red, green, blue, CoeffYR, CoeffYG, CoeffYB, 32_768) - 128
                let cb    = componentOf(red, green, blue, CoeffCbR, CoeffCbG, CoeffCbB, 32_767)
                let cr    = componentOf(red, green, blue, CoeffCrR, CoeffCrG, CoeffCrB, 32_767)
                .writeFlatComponent!{Raw}(y, .fdtblY[0], dcy, LumaDcCodes, LumaAcCodes)
                .writeFlatComponent!{Raw}(cb, .fdtblCb[0], dccb, ChromaDcCodes, ChromaAcCodes)
                .writeFlatComponent!{Raw}(cr, .fdtblCb[0], dccr, ChromaDcCodes, ChromaAcCodes)
                return
            }

            .loadFromRGB!{Complete}(at, columns, rows)
            .processDU!{true, Raw}(.duY, .fdtblY, dcy)
            .processDU!{false, Raw}(.duCb, .fdtblCb, dccb)
            .processDU!{false, Raw}(.duCr, .fdtblCb, dccr)
        }
    }

    // Writes the rows from `first` until `end`, starting each of them at the column `left`.
    mtd encodeUnitRows!{Units: ScanUnits, Raw: bool = false}(first, end, left: u32, dcy, dccb, dccr: *s16)
        where ends .stream
    {
        let width  = cast(u32, .imageX)
        let height = cast(u32, .imageY)
        for var y = first; y < end; y += 8
        {
            let line = (height - 1 - y) * .stride
            let rows = Math.min(8_u32, height - y)
            for var x = left; x < width; x += 8
            {
                let at      = line + cast(u64, x) * .pixelSize
                let columns = Math.min(8_u32, width - x)
                if rows == 8 and columns == 8
                {
                    .writeUnit!{Units, true, Raw}(at, 8, 8, dcy, dccb, dccr)
                }
                else
                {
                    .writeUnit!{Units, false, Raw}(at, columns, rows, dcy, dccb, dccr)
                }
            }
        }
    }

    // Encodes a scan whose components all have the resolution of the image.
    mtd encodeUnits!{Units: ScanUnits}()
        where ends .stream
    {
        if cast(u32, .imageX) * .imageY >= ParallelScanPixels and .tryEncodeFragments!{Units}()
        {
            return
        }

        var dcy, dccb, dccr: s16
        .encodeUnitRows!{Units}(0, .imageY, 0, ref dcy, ref dccb, ref dccr)
    }

    // Tells whether a complete unit of two or four luma blocks has one color.
    #[Swag.Inline]
    mtd const isFlatMcu!{HalfHeight: bool}(at: u64)->bool
    {
        let right = at + 8 * .pixelSize
        let color = .rgbWord(at)
        if .rgbWord(right + 7 * .pixelSize) != color or .rgbWord(right) != color
        {
            return false
        }

        #static if HalfHeight
        {
            let bottomLeft  = at - 8 * .stride
            let bottomRight = right - 8 * .stride
            if .rgbWord(bottomLeft) != color or .rgbWord(bottomRight) != color
            {
                return false
            }
        }

        if not .flatColorBlock(at, 8, 8) or not .flatColorBlock(right, 8, 8)
        {
            return false
        }

        #static if HalfHeight
        {
            if not .flatColorBlock(bottomLeft, 8, 8) or not .flatColorBlock(bottomRight, 8, 8)
            {
                return false
            }
        }

        return true
    }

    mtd writeFlatMcu!{HalfHeight: bool}(at: u64, dcy, dccb, dccr: *s16)->bool
        where ends .stream
    {
        if not .isFlatMcu!{HalfHeight}(at)
        {
            return false
        }

        let red   = cast(s32, .pixels[at + .redOffset])
        let green = cast(s32, .pixels[at + 1])
        let blue  = cast(s32, .pixels[at + .blueOffset])
        let y     = componentOf(red, green, blue, CoeffYR, CoeffYG, CoeffYB, 32_768) - 128
        let cb    = componentOf(red, green, blue, CoeffCbR, CoeffCbG, CoeffCbB, 32_767)
        let cr    = componentOf(red, green, blue, CoeffCrR, CoeffCrG, CoeffCrB, 32_767)
        for _ in (HalfHeight ? 4 : 2)
        {
            .writeFlatComponent(y, .fdtblY[0], dcy, LumaDcCodes, LumaAcCodes)
        }

        .writeFlatComponent(cb, .fdtblCb[0], dccb, ChromaDcCodes, ChromaAcCodes)
        .writeFlatComponent(cr, .fdtblCb[0], dccr, ChromaDcCodes, ChromaAcCodes)
        return true
    }

    mtd preferFlatMcus!{HalfHeight: bool}()->bool
    {
        const McuHeight = HalfHeight ? 16_u32 : 8_u32
        let width   = cast(u32, .imageX)
        let height  = cast(u32, .imageY)
        let columns = width / 16
        let rows    = height / McuHeight
        let count   = rows * columns
        if count < 4
        {
            return false
        }

        let samples = Math.min(16_u32, count)
        let right   = 15 * .pixelSize
        let bottom  = (McuHeight - 1) * .stride
        var matched: u32
        for i in samples
        {
            let index = i * (count - 1) / (samples - 1)
            let y     = index / columns
            let x     = index - y * columns
            let at    = (height - 1 - y * McuHeight) * .stride + cast(u64, x) * 16 * .pixelSize
            let color = .rgbWord(at)
            if .rgbWord(at + right) == color and
               .rgbWord(at - bottom) == color and
               .rgbWord(at - bottom + right) == color
            {
                matched += 1
                if matched * 4 >= samples
                {
                    return true
                }
            }
        }

        return false
    }

    // Reduce an 8×8 tile of centered samples into its part of an 8×8 chroma block.
    #[Swag.Inline]
    func reduceChroma!{HalfHeight: bool}(source: [..] const s16, destination: [..] s16)
    {
        using Math.Simd

        const LumaBlocksHigh = HalfHeight ? 2_u32 : 1_u32
        const ChromaRows     = 8 / LumaBlocksHigh
        const ChromaShift    = HalfHeight ? 2 : 1
        const ChromaBias     = 1 << (ChromaShift - 1)

        let ones = splat(1_s16)
        for row in ChromaRows
        {
            let first  = row * 8 * LumaBlocksHigh
            var values = Slice.loadAt!{S16x8}(source, first)
            #static if HalfHeight
            {
                // Centered samples can be added vertically without widening.
                values += Slice.loadAt!{S16x8}(source, first + 8)
            }

            let average = (mulAddPairs(values, ones) + ChromaBias) >> ChromaShift
            let packed  = packSigned(average, average)
            Slice.storeAt(destination, row * 8, cast #bit(U64x2, packed)[0])
        }
    }

    #[Swag.Inline]
    mtd writeMcu!{HalfHeight: bool, Complete: bool, Flat: bool = false, Raw: bool = false}(at: u64, columns, rows: u32, cb, cr: [..] s16, dcy, dccb, dccr: *s16)
        where ends .stream
    {
        const LumaBlocksHigh = HalfHeight ? 2_u32 : 1_u32
        const ChromaRows     = 8 / LumaBlocksHigh

        #static if Complete and Flat
        {
            if .writeFlatMcu!{HalfHeight}(at, dcy, dccb, dccr)
            {
                return
            }
        }

        // The scan orders luminance data units left to right, then top to bottom.
        for blockY in LumaBlocksHigh
        {
            let y         = Complete ? cast(u32, blockY) * 8 : Math.min(cast(u32, blockY) * 8, rows - 1)
            let blockRows = Complete ? 8_u32 : Math.min(8_u32, rows - y)
            let line      = at - y * .stride
            for blockX in 2
            {
                let x = Complete ? cast(u32, blockX) * 8 : Math.min(cast(u32, blockX) * 8, columns - 1)
                let blockColumns = Complete ? 8_u32 : Math.min(8_u32, columns - x)
                .loadFromRGB!{Complete}(line + cast(u64, x) * .pixelSize, blockColumns, blockRows)
                .processDU!{true, Raw}(.duY, .fdtblY, dcy)
                let chromaOffset = blockY * ChromaRows * 8 + blockX * 4
                reduceChroma!{HalfHeight}(.duCb, cb[chromaOffset to])
                reduceChroma!{HalfHeight}(.duCr, cr[chromaOffset to])
            }
        }

        .processDU!{false, Raw}(cb, .fdtblCb, dccb)
        .processDU!{false, Raw}(cr, .fdtblCb, dccr)
    }

    mtd encodeSubsampled!{HalfHeight: bool, Flat: bool = false}()
        where ends .stream
    {
        #static if not Flat
        {
            // Sample larger images before choosing a scan for uniformly colored units.
            if cast(u32, .imageX) * .imageY >= 524_288 and .preferFlatMcus!{HalfHeight}()
            {
                .encodeSubsampled!{HalfHeight, true}()
                return
            }

            if cast(u32, .imageX) * .imageY >= ParallelScanPixels and
               .tryEncodeFragments!{HalfHeight ? ScanUnits.Quarter : ScanUnits.Half}()
            {
                return
            }
        }

        var dcy, dccb, dccr: s16
        .encodeSubsampledRows!{HalfHeight, Flat}(0, .imageY, 0, ref dcy, ref dccb, ref dccr)
    }

    // Writes the rows from `first` until `end`, starting each of them at the column `left`.
    mtd encodeSubsampledRows!{HalfHeight: bool, Flat: bool = false, Raw: bool = false}(first, end, left: u32, dcy, dccb, dccr: *s16)
        where ends .stream
    {
        const McuHeight = HalfHeight ? 16_u32 : 8_u32
        var cb, cr: [64] s16
        let width     = cast(u32, .imageX)
        let height    = cast(u32, .imageY)
        let fullWidth = width & ~15_u32
        for var y = first; y < end; y += McuHeight
        {
            let line = (height - 1 - y) * .stride
            let rows = Math.min(McuHeight, height - y)
            if rows == McuHeight
            {
                for var x = left; x < fullWidth; x += 16
                {
                    .writeMcu!{HalfHeight, true, Flat, Raw}(line + cast(u64, x) * .pixelSize, 16, McuHeight,
                                                            cb, cr, dcy, dccb, dccr)
                }

                if fullWidth != width
                {
                    .writeMcu!{HalfHeight, false, false, Raw}(line + cast(u64, fullWidth) * .pixelSize, width - fullWidth, rows,
                                                              cb, cr, dcy, dccb, dccr)
                }
            }
            else
            {
                for var x = left; x < width; x += 16
                {
                    .writeMcu!{HalfHeight, false, false, Raw}(line + cast(u64, x) * .pixelSize, Math.min(16_u32, width - x), rows,
                                                              cb, cr, dcy, dccb, dccr)
                }
            }
        }
    }
}

internal impl IImageEncoder for Encoder
{
    mtd impl format()->ImageFormat => {"JPEG - Joint Photographic Experts Group", ".jpg;.jpeg;.jpe;.jfif;.jif;.jfi;.pjp;.pjpeg"}

    mtd impl encode(result: *ConcatBuffer, image: Image, options: maybe any) fail
        where ends result.firstBucket
    {
        let grayscale = image.pixelFormat == .Gray8
        if not grayscale and
           image.pixelFormat != .BGR8 and
           image.pixelFormat != .RGB8 and
           image.pixelFormat != .BGRA8 and
           image.pixelFormat != .RGBA8
        {
            fail UnsupportedFormatError{"JPEG encoder supports Gray8, BGR8, RGB8, BGRA8, and RGBA8"}
        }

        if image.width > MaxImageDimension or image.height > MaxImageDimension
        {
            fail UnsupportedFormatError{"JPEG encoder dimensions cannot exceed 65528 pixels"}
        }

        var opt: EncodeOptions
        if options.buffer != null
        {
            if Swag.kindOf(options) != EncodeOptions
            {
                fail BadParameterError{"JPEG encoder options must be Jpg.EncodeOptions"}
            }

            opt = assume cast(EncodeOptions, options)
        }

        var lumaSampling: u8
        switch opt.chroma
        {
        case .Yuv444: lumaSampling = SOF0info.hvy
        case .Yuv422: lumaSampling = 0x21
        case .Yuv420: lumaSampling = 0x22
        default:      fail BadParameterError{"JPEG chroma sampling accepts 4:4:4, 4:2:2, and 4:2:0"}
        }

        var writer: Writer
        writer.stream.allocator = result.allocator
        writer.scaleFactor      = cast(u8, (100 - Math.clamp(opt.quality, 1_u8, 100_u8)))

        writer.setSource(ref image, grayscale)

        writer.setDQTinfo()
        writer.setDHTinfo()
        writer.prepareQuantTables()

        writer.writeWord(0xFFD8)     // SOI

        try writer.writeMetadata(ref image)
        writer.writeDQTinfo()
        writer.writeFrameHeader(ref image, opt.progressive, grayscale, lumaSampling)
        if not opt.progressive
        {
            writer.writeDHTinfo()
        }

        writer.bitBuffer = 0
        writer.bitCount  = 0
        if opt.progressive
        {
            writer.encodeProgressive(opt.chroma, grayscale)
        }
        else if grayscale
        {
            writer.writeSingleScanHeader(1, 0, 0, 63)
            writer.encodeUnits!{ScanUnits.Gray}()
            writer.finishScan()
        }
        else
        {
            writer.writeSOSinfo()
            switch opt.chroma
            {
            case .Yuv444: writer.encodeUnits!{ScanUnits.Full}()
            case .Yuv422: writer.encodeSubsampled!{false}()
            case .Yuv420: writer.encodeSubsampled!{true}()
            }

            // Keep the sequential writer's existing end-of-scan padding.
            let padding = 8 - (writer.bitCount & 7)
            writer.appendEntropyBits(padding, (1_u32 << padding) - 1)
            writer.flushEntropyBytes()
        }

        writer.writeWord(0xFFD9)     // EOI
        writer.flushStaged()
        for bucket in writer.stream
        {
            result.addBytes(bucket.bytes(), false)
        }
    }
}
