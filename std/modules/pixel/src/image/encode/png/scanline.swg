//! Format: Portable Network Graphics (PNG) encoder component.
//! Supported: 8- or 16-bit grayscale and RGB images with optional alpha, packed palette indexes, PNG filters, Deflate compression, and optional Adam7 interlacing.
//! Not supported: APNG animation.
//! Role: This file owns PNG scanline packing and Adam7 pass traversal.
//
// @LICENCE: BSD-2-Clause
// @ORIGIN: libspng, https://github.com/randy408/libspng
// @MODIFIED: Ported and modified for Swag.
// @NOTICE: /THIRDPARTY.md#libspng

#global namespace Png

using Core, Core.Errors

private func gatherAdam7Row!{PixelBytes: u64, Swap16: bool = false, SwapRedBlue: bool = false}(source: [*] const u8, target: [*] u8, width: u32, inputStep: u64)
{
    var src = source
    var dst = target
    for width
    {
        #static if Swap16
        {
            let input  = cast([*] const u16, src)
            let output = cast([*] u16, dst)
            for sample in PixelBytes / 2
            {
                output[sample] = Swag.byteSwap(input[sample])
            }
        }
        else if SwapRedBlue
        {
            dst[0] = src[2]
            dst[1] = src[1]
            dst[2] = src[0]
            #static if PixelBytes == 4
            {
                dst[3] = src[3]
            }
        }
        else
        {
            Memory.copy(dst, src, PixelBytes)
        }

        src += inputStep
        dst += PixelBytes
    }
}

// Packs samples stored one per byte, starting with the high bits.
private func packSamples(source: [*] const u8, target: [*] u8, width, step: u32, bitDepth: u8)
{
    let perByte = 8_u32 / bitDepth
    var x: u32
    for cell in (width + perByte - 1) / perByte
    {
        var packed: u32
        for perByte
        {
            packed = (packed << bitDepth) | (x < width ? source[x * step] : 0_u8)
            x      += 1
        }

        target[cell] = cast(u8, packed)
    }
}

impl Encoder
{
    mtd calculateScanlineWidth(width: u32)->u32 fail
    {
        if not width
        {
            fail UnsupportedFormatError{"SPNG_EINTERNAL"}
        }

        var res = cast(u64, .numChannels()) * .ihdr.bitDepth
        if res > Swag.U64.Max / width
        {
            fail UnsupportedFormatError{"SPNG_EOVERFLOW"}
        }

        res = res * width

        res += 15
        if res < 15
        {
            fail UnsupportedFormatError{"SPNG_EOVERFLOW"}
        }

        res /= 8
        if res > Swag.U32.Max
        {
            fail UnsupportedFormatError{"SPNG_EOVERFLOW"}
        }

        return cast(u32, res)
    }

    mtd numChannels()->s32
    {
        if .ihdr.colorType == .AlphaColor
        {
            return 4
        }

        if .ihdr.colorType == .Color
        {
            return 3
        }

        if .ihdr.colorType == .Alpha
        {
            return 2
        }

        return 1
    }

    mtd calculateSubImages() fail
    {
        if .ihdr.interlaceMethod == 1
        {
            .subimage[0].width  = (.ihdr.width + 7) >> 3
            .subimage[0].height = (.ihdr.height + 7) >> 3
            .subimage[1].width  = (.ihdr.width + 3) >> 3
            .subimage[1].height = (.ihdr.height + 7) >> 3
            .subimage[2].width  = (.ihdr.width + 3) >> 2
            .subimage[2].height = (.ihdr.height + 3) >> 3
            .subimage[3].width  = (.ihdr.width + 1) >> 2
            .subimage[3].height = (.ihdr.height + 3) >> 2
            .subimage[4].width  = (.ihdr.width + 1) >> 1
            .subimage[4].height = (.ihdr.height + 1) >> 2
            .subimage[5].width  = .ihdr.width >> 1
            .subimage[5].height = (.ihdr.height + 1) >> 1
            .subimage[6].width  = .ihdr.width
            .subimage[6].height = .ihdr.height >> 1
        }
        else
        {
            .subimage[0].width  = .ihdr.width
            .subimage[0].height = .ihdr.height
        }

        for i in 7
        {
            if .subimage[i].width == 0 or .subimage[i].height == 0
            {
                continue
            }

            .subimage[i].scanlineWidth = try .calculateScanlineWidth(.subimage[i].width)
            if .subimage[.widestPass].scanlineWidth < .subimage[i].scanlineWidth
            {
                .widestPass = i
            }

            .lastPass = i
        }
    }

    mtd finishIDat(deferHeader: bool) fail
        where ends any ConcatBuffer.firstBucket
    {
        var zlib: Compress.ZLib
        var packed    = #move try zlib.compressParallelChunks(.bufferToCompress.toSlice(), .userOptions.compressionLevel)
        let byteCount = packed.byteCount()

        if deferHeader
        {
            // Signature, 13-byte IHDR, and the framing of IHDR, IDAT, and IEND.
            const PngOverhead = #sizeof(PngSignature) + 13 + 3 * 12
            if byteCount <= MaxPngChunkLength
            {
                .stream!.grow(byteCount + PngOverhead)
            }

            try .writeChunksBeforeIDat()
        }

        .writePtr = try .writeHeader(TypeIDat, byteCount)
        var target = .writePtr
        for index in packed.count()
        {
            let part = #move packed.movePart(index)
            Memory.copy(target, part.storage(), part.count)
            target += part.count
        }

        .bufferToCompress.clear()

        .finishChunk()
    }

    mtd encodeRow(row: [*] u8, native16Rows: bool)->bool fail
        where .prevScanline keeps .scanline
        where .scanline keeps .prevScanline
    {
        let pass = .rowInfo.pass

        if .ihdr.bitDepth < 8
        {
            let start = .ihdr.interlaceMethod ? Adam7StartX[pass] : 0
            let step  = .ihdr.interlaceMethod ? Adam7DeltaX[pass] : 1
            packSamples(row + start, unwrap .scanline, .subimage[pass].width, step, .ihdr.bitDepth)
            return try .encodeScanLine(.scanline)
        }

        if not .ihdr.interlaceMethod or pass == 6
        {
            return try .encodeScanLine(row, native16Rows)
        }

        let inputStep = Adam7DeltaX[pass] * .pixelSize
        let source    = row + Adam7StartX[pass] * .pixelSize
        let target    = unwrap .scanline
        let width     = .subimage[pass].width
        if .encodeFlags.toBigEndian
        {
            switch .pixelSize
            {
            case 2: gatherAdam7Row!{2, true}(source, target, width, inputStep)
            case 4: gatherAdam7Row!{4, true}(source, target, width, inputStep)
            case 6: gatherAdam7Row!{6, true}(source, target, width, inputStep)
            case 8: gatherAdam7Row!{8, true}(source, target, width, inputStep)
            }
        }
        else if .swapRB
        {
            if .pixelSize == 3
            {
                gatherAdam7Row!{3, false, true}(source, target, width, inputStep)
            }
            else
            {
                gatherAdam7Row!{4, false, true}(source, target, width, inputStep)
            }
        }
        else
        {
            switch .pixelSize
            {
            case 1: gatherAdam7Row!{1}(source, target, width, inputStep)
            case 2: gatherAdam7Row!{2}(source, target, width, inputStep)
            case 3: gatherAdam7Row!{3}(source, target, width, inputStep)
            case 4: gatherAdam7Row!{4}(source, target, width, inputStep)
            }
        }

        return try .encodeScanLine(.scanline)
    }

    mtd encodeScanLine(sl: [*] u8, native16Row = false)->bool fail
        where .prevScanline keeps .scanline
        where .scanline keeps .prevScanline
    {
        let pass = .rowInfo.pass

        let scanlineWidth = .subimage[pass].scanlineWidth
        if sl != .scanline
        {
            if .encodeFlags.toBigEndian
            {
                convert16Samples(sl, unwrap .scanline, (scanlineWidth - 1) / 2)
            }
            else if .swapRB and .bytesPerPixel == 3
            {
                PackedPixel.swapRedBlue24(Swag.makeSlice(sl, ((scanlineWidth - 1) / 3) * 3), Swag.makeSlice(unwrap .scanline, ((scanlineWidth - 1) / 3) * 3))
            }
            else if .swapRB and .bytesPerPixel == 4
            {
                PackedPixel.swapRedBlue32(Swag.makeSlice(sl, ((scanlineWidth - 1) / 4) * 4), Swag.makeSlice(unwrap .scanline, ((scanlineWidth - 1) / 4) * 4))
            }
            else
            {
                Memory.copy(unwrap .scanline, sl, cast(u64, scanlineWidth) - 1)
            }
        }

        let requiresPrevious = .encodeFlags.filterChoice & (.Up | .Average | .Paeth)
        if not .rowInfo.scanlineIdx and requiresPrevious
        {
            Memory.clear(cast([*] u8, unwrap .prevScanline), cast(u64, scanlineWidth))
        }

        let rowBytes = scanlineWidth - 1
        let output   = .bufferToCompress.storage() + .bufferToCompress.count
        let filter   = .getBestFilter(rowBytes)
        output[0] = cast(u8, filter)
        if native16Row
        {
            // Every predictor sees the same byte position in its neighbors.
            // Swapping bytes within a native sample only permutes the residuals.
            let source = unwrap .scanline
            let target = output + 1
            switch filter
            {
            case .None:
                convert16Samples(source, target, rowBytes / 2)

            case .Sub:
                filterSubRow!{true}(source, target, rowBytes, .bytesPerPixel)

            case .Up:
                filterUpRow!{true}(source, unwrap .prevScanline, target, rowBytes)

            default:
                .filterScanline(target, rowBytes, filter)
                convert16Samples(target, target, rowBytes / 2)
            }
        }
        else if filter == .None
        {
            Memory.copy(output + 1, unwrap .scanline, rowBytes)
        }
        else
        {
            .filterScanline(output + 1, rowBytes, filter)
        }

        .bufferToCompress.resizeUninitialized(.bufferToCompress.count + scanlineWidth)

        swap(ref .prevScanline, ref .scanline)
        return .updateRowInfo()
    }

    mtd updateRowInfo()->bool
    {
        let interlacing = .ihdr.interlaceMethod
        let ri          = ref .rowInfo
        var sub         = .subimage

        if ri.scanlineIdx == sub[ri.pass].height - 1
        {
            if ri.pass == .lastPass
            {
                return true
            }

            ri.scanlineIdx = 0
            ri.pass        += 1

            while (not sub[ri.pass].width or not sub[ri.pass].height) and (ri.pass < .lastPass)
            {
                ri.pass += 1
            }
        }
        else
        {
            ri.rowNum      += 1
            ri.scanlineIdx += 1
        }

        if interlacing
        {
            ri.rowNum = Adam7StartY[ri.pass] + ri.scanlineIdx * Adam7DeltaY[ri.pass]
        }

        return false
    }
}
