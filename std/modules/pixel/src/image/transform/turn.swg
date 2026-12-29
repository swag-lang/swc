#global #[Swag.StrictSafety]

using Core

impl Image
{
    // Clockwise rotation applied by [[Pixel.Image.rotate]] and [[Pixel.Image.rotated]].
    public enum Rotation
    {
        Clockwise90      // Rotate clockwise by 90 degrees.
        HalfTurn         // Rotate by 180 degrees.
        Clockwise270     // Rotate clockwise by 270 degrees.
    }

    private const QuarterTurnTile      = 64_u64
    private const ParallelTurnMinBytes = 8 * 1024 * 1024

    // Expand four packed 24-bit pixels into 32-bit lanes for the transpose.
    private const TurnUnpackLow  = cast(Math.Simd.U8x16, [0_u8, 1, 2, 128, 3, 4, 5, 128, 6, 7, 8, 128, 9, 10, 11, 128])
    private const TurnUnpackHigh = cast(Math.Simd.U8x16, [4_u8, 5, 6, 128, 7, 8, 9, 128, 10, 11, 12, 128, 13, 14, 15, 128])
    private const TurnPack       = cast(Math.Simd.U8x16, [0_u8, 1, 2, 4, 5, 6, 8, 9, 10, 12, 13, 14, 128, 128, 128, 128])

    #[Swag.Inline]
    private func loadTurnPixels!{ColorBytes: u64}(source: [..] const u8, offset: u64, unpack: Math.Simd.U8x16)->Math.Simd.U32x4
    {
        using Math.Simd
        let value = Slice.loadAt!{U8x16}(source, offset)
        #static if ColorBytes == 3
        {
            return cast #bit(U32x4, shuffle(value, unpack))
        }
        else
        {
            return cast #bit(U32x4, value)
        }
    }

    #[Swag.Inline]
    private func storeTurnPixels!{ColorBytes: u64}(target: [..] u8, offset: u64, value: Math.Simd.U32x4)
    {
        using Math.Simd
        #static if ColorBytes == 3
        {
            storeLow12(target[offset to][until 12], shuffle(cast #bit(U8x16, value), TurnPack))
        }
        else
        {
            Slice.storeAt(target, offset, value)
        }
    }

    #[Swag.Inline]
    private func turnPixelBlock!{ColorBytes: u64, ReverseSourceX: bool}(source: [..] const u8, target: [..] u8, offset: s64, sourceStep: s64, write: u64, targetStep: u64, unpack: Math.Simd.U8x16)
    {
        using Math.Simd
        let a      = loadTurnPixels!{ColorBytes}(source, cast(u64, offset), unpack)
        let b      = loadTurnPixels!{ColorBytes}(source, cast(u64, offset + sourceStep), unpack)
        let c      = loadTurnPixels!{ColorBytes}(source, cast(u64, offset + sourceStep * 2), unpack)
        let d      = loadTurnPixels!{ColorBytes}(source, cast(u64, offset + sourceStep * 3), unpack)
        let ab0    = cast #bit(U64x2, interleaveLow(a, b))
        let ab1    = cast #bit(U64x2, interleaveHigh(a, b))
        let cd0    = cast #bit(U64x2, interleaveLow(c, d))
        let cd1    = cast #bit(U64x2, interleaveHigh(c, d))
        let first  = cast #bit(U32x4, interleaveLow(ab0, cd0))
        let second = cast #bit(U32x4, interleaveHigh(ab0, cd0))
        let third  = cast #bit(U32x4, interleaveLow(ab1, cd1))
        let fourth = cast #bit(U32x4, interleaveHigh(ab1, cd1))
        #static if ReverseSourceX
        {
            storeTurnPixels!{ColorBytes}(target, write, fourth)
            storeTurnPixels!{ColorBytes}(target, write + targetStep, third)
            storeTurnPixels!{ColorBytes}(target, write + targetStep * 2, second)
            storeTurnPixels!{ColorBytes}(target, write + targetStep * 3, first)
        }
        else
        {
            storeTurnPixels!{ColorBytes}(target, write, first)
            storeTurnPixels!{ColorBytes}(target, write + targetStep, second)
            storeTurnPixels!{ColorBytes}(target, write + targetStep * 2, third)
            storeTurnPixels!{ColorBytes}(target, write + targetStep * 3, fourth)
        }
    }

    private mtd const turnRowBand!{ColorBytes: u64, ReverseSourceX: bool, ReverseSourceY: bool}(target: [..] u8, top: u64)
    {
        // The image and the turned one have their sides exchanged.
        let width        = cast(u64, .height)
        let sourceWidth  = cast(u64, .width)
        let sourceHeight = cast(u64, .height)
        let sourceStride = cast(u64, .rowStride)
        let targetStride = width * ColorBytes
        let source       = .pixels.toSlice()
        let step         = ReverseSourceY ? -cast(s64, sourceStride) : cast(s64, sourceStride)
        let rows         = target.count / targetStride

        // A packed 24-bit row must have room for either unaligned 16-byte load.
        let fullRows = ColorBytes == 3 and sourceWidth < 8 ? 0_u64 : rows & ~3_u64
        for tileX in (width + QuarterTurnTile - 1) / QuarterTurnTile
        {
            let left        = tileX * QuarterTurnTile
            let columns     = Math.min(QuarterTurnTile, width - left)
            let fullColumns = columns & ~3_u64
            for rowGroup in fullRows / 4
            {
                let y       = top + rowGroup * 4
                let sourceX = ReverseSourceX ? sourceWidth - y - 4 : y
                let sourceY = ReverseSourceY ? sourceHeight - 1 - left : left
                var read    = cast(s64, sourceY * sourceStride + sourceX * ColorBytes)
                var write   = rowGroup * 4 * targetStride + left * ColorBytes
                var unpack: Math.Simd.U8x16
                #static if ColorBytes == 3
                {
                    if sourceX + 6 <= sourceWidth
                    {
                        unpack = TurnUnpackLow
                    }
                    else
                    {
                        // Near the right edge, load from four bytes earlier to stay in the row.
                        unpack = TurnUnpackHigh
                        read   -= 4
                    }
                }

                for _ in fullColumns / 4
                {
                    turnPixelBlock!{ColorBytes, ReverseSourceX}(source, target, read, step, write, targetStride, unpack)
                    read  += step * 4
                    write += ColorBytes * 4
                }
            }

            if fullColumns != columns or fullRows != rows
            {
                let firstTailRow = fullColumns == columns ? fullRows : 0
                for rowOffset in rows - firstTailRow
                {
                    let row     = firstTailRow + rowOffset
                    let y       = top + row
                    let first   = row < fullRows ? fullColumns : 0
                    let sourceX = ReverseSourceX ? sourceWidth - 1 - y : y
                    let sourceY = ReverseSourceY ? sourceHeight - 1 - left - first : left + first
                    var read    = cast(s64, sourceY * sourceStride + sourceX * ColorBytes)
                    var write   = row * targetStride + (left + first) * ColorBytes
                    for _ in columns - first
                    {
                        Slice.copy(target[write to][until ColorBytes], source[cast(u64, read) to][until ColorBytes])
                        read  += step
                        write += ColorBytes
                    }
                }
            }
        }
    }

    private mtd const doQuarterTurn!{ColorBytes: u64, ReverseSourceX: bool, ReverseSourceY: bool}(dstImage: *Image)
        where lends me
        where lends dstImage
    {
        let bands = Swag.partsOf(dstImage.pixels.toSlice(), QuarterTurnTile * cast(u64, dstImage.rowStride))
        if .byteCount >= ParallelTurnMinBytes and bands.count() > 1
        {
            // Each worker owns a band of destination rows.
            let source = me
            parallel for |source, bands| band in bands.count()
            {
                source.turnRowBand!{ColorBytes, ReverseSourceX, ReverseSourceY}(bands[band], band * QuarterTurnTile)
            }
        }
        else
        {
            for band in bands.count()
            {
                .turnRowBand!{ColorBytes, ReverseSourceX, ReverseSourceY}(bands[band], band * QuarterTurnTile)
            }
        }
    }

    // A mirrored quarter turn reverses both source axes, or reads both forward.
    private mtd transposePacked!{ReverseAxes: bool}()->bool
        where ends .pixels
        where ends .workingBuffer
    {
        if .bytesPerPixel != 3 and .bytesPerPixel != 4
        {
            return false
        }

        Swag.assert(.pixels.buffer != null)
        var target = .takeWorkingImage(.height, .width, .pixelFormat)
        if .bytesPerPixel == 3
        {
            .doQuarterTurn!{3, ReverseAxes, ReverseAxes}(ref target)
        }
        else
        {
            .doQuarterTurn!{4, ReverseAxes, ReverseAxes}(ref target)
        }

        .applyWorkingImage(ref target)
        return true
    }

    #[Swag.Inline]
    private func reverseTurnPixels!{ColorBytes: u64}(source: [..] const u8, target: [..] u8)
    {
        #static if ColorBytes == 3
        {
            PackedPixel.reverseBgr24Row(source, target)
        }
        else
        {
            PackedPixel.reverseBgra32Row(source, target)
        }
    }

    private mtd const doHalfTurn!{ColorBytes: u64}(dstImage: *Image)
        where lends me
        where lends dstImage
    {
        const ChunkPixels = 64 * 1024
        let count  = .byteCount / ColorBytes * ColorBytes
        let source = .pixels.toSlice()[until count]
        let target = dstImage.pixels.toSlice()[until count]
        if .byteCount < ParallelTurnMinBytes
        {
            reverseTurnPixels!{ColorBytes}(source, target)
            return
        }

        // A half turn reverses the order of every pixel in the packed buffer.
        let chunks = Swag.partsOf(target, ChunkPixels * ColorBytes)
        parallel for |source, chunks| chunk in chunks.count()
        {
            let part = chunks[chunk]
            reverseTurnPixels!{ColorBytes}(source[source.count - chunk * ChunkPixels * ColorBytes - part.count to][until part.count], part)
        }
    }

    private mtd const doPackedTurn!{ColorBytes: u64}(dstImage: *Image, angle: Rotation)
        where lends me
        where lends dstImage
    {
        switch angle
        {
        case .Clockwise90:  .doQuarterTurn!{ColorBytes, true, false}(dstImage)
        case .HalfTurn:     .doHalfTurn!{ColorBytes}(dstImage)
        case .Clockwise270: .doQuarterTurn!{ColorBytes, false, true}(dstImage)
        }
    }

    mtd const doTurn(dstImage: *Image, angle: Rotation)
        where lends me
        where lends dstImage
    {
        switch .bytesPerPixel
        {
        case 3: .doPackedTurn!{3}(dstImage, angle)
            return

        case 4: .doPackedTurn!{4}(dstImage, angle)
            return
        }

        var f = {img: me, angle: angle}
        dstImage.transformPixels(ref f)
        {
            let data     = cast(*#decltype(f), unwrap userData)
            let srcImage = cast(*const Image, data.img)
            var nx, ny: s32
            switch data.angle
            {
            case .Clockwise90:
                nx = srcImage.width - y - 1
                ny = x

            case .HalfTurn:
                nx = srcImage.width - x - 1
                ny = srcImage.height - y - 1

            case .Clockwise270:
                nx = y
                ny = srcImage.height - x - 1
            }

            let pixSrc = srcImage.pixels.toSlice()[cast(u64, nx) * srcImage.bytesPerPixel + cast(u64, ny) * cast(u64, srcImage.rowStride) to]
            Slice.copy(pix, pixSrc[until pix.count])
        }
    }

    // Rotates the image clockwise by a predefined angle.
    public mtd rotate(angle: Rotation)
        where ends .pixels
        where ends .workingBuffer
    {
        Swag.assert(.pixels.buffer != null)
        let half   = angle == .HalfTurn
        var result = .takeWorkingImage(half ? .width : .height, half ? .height : .width, .pixelFormat)
        .doTurn(ref result, angle)
        .applyWorkingImage(ref result)
    }

    // Returns a clockwise-rotated copy of the image.
    public mtd const rotated(angle: Rotation)->Image
    {
        Swag.assert(.pixels.buffer != null)

        var result: #returntype
        if angle == .HalfTurn
        {
            result = .createSimilar(.width, .height)
        }
        else
        {
            result = .createSimilar(.height, .width)
        }

        .doTurn(ref result, angle)
        result.metadata = .metadata
        return result
    }
}
