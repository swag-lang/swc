//! Format: Joint Photographic Experts Group (JPEG) encoder component.
//! Supported: Progressive Huffman-coded scans with full precision in each band.
//! Role: Schedule scans and feed them the same quantized blocks as sequential encoding.
//
#global namespace Jpg

using Core

private struct ProgressiveScan
{
    data:      ConcatBuffer
    writer:    Encoder
    predictor: s16
    endRun:    u32
    dc:        ProgressiveTokens
    ac:        ProgressiveTokens
}

private struct ProgressiveBlock
{
    coefficients: [64] s16
    occupied:     u64
}

impl Encoder
{
    mtd finishScan()
    {
        let padding = (8 - (.bitCount & 7)) & 7
        if padding
        {
            .appendEntropyBits(padding, (1_u32 << padding) - 1)
        }

        .flushEntropyBytes()
        .flushStaged()
        .bitBuffer = 0
    }

    private mtd startProgressiveAcScan(output: *ConcatBuffer, component: u8)
    {
        .stream = output
        .writeSingleScanHeader(component, component == 1 ? 0_u8 : 1_u8, 1, 63)
    }

    private mtd appendProgressiveScan(scan: *ProgressiveScan)
    {
        scan.writer.finishScan()
        for bucket in scan.data
        {
            .stream!.addBytes(Swag.makeSlice(bucket.data, bucket.count), false)
        }
    }

    #[Swag.Inline]
    private mtd writeProgressiveDc!{Luma: bool, Optimize: bool}(dc: s16, scan: *ProgressiveScan)
    {
        #static if Optimize
        {
            let difference = cast(s32, dc) - scan.predictor
            scan.predictor = dc
            let category = magnitudeCategory(difference)
            scan.dc.add(category, withAmplitude(0, difference, category))
        }
        else
        {
            .writeDc(dc, ref scan.predictor, Luma ? LumaDcCodes : ChromaDcCodes)
        }
    }

    #[Swag.Inline]
    private func flushEndRun(scan: *ProgressiveScan)
    {
        let count = cast(u32, magnitudeCategory(cast(s32, scan.endRun))) - 1
        scan.ac.add(count << 4, scan.endRun ^ (1_u32 << count))
        scan.endRun = 0
    }

    #[Swag.Inline]
    private func writeProgressiveEnd!{Luma: bool, Optimize: bool}(scan: *ProgressiveScan)
    {
        #static if Optimize
        {
            // Successive blocks with an empty suffix share one end-of-band run.
            scan.endRun += 1
            if scan.endRun == 32767
            {
                flushEndRun(scan)
            }
        }
        else
        {
            scan.writer.writePackedCode(Luma ? LumaAcCodes[0] : ChromaAcCodes[0])
        }
    }

    #[Swag.Inline]
    private func writeProgressiveAc!{Luma: bool, Optimize: bool}(scan: *ProgressiveScan, coefficients: [*] const s16, occupied: u64)
    {
        #static if Optimize
        {
            if occupied and scan.endRun
            {
                flushEndRun(scan)
            }

            var remaining = occupied
            var next      = 1_u64
            while remaining
            {
                let index = Math.trailingZeros(remaining)
                var run   = index - next
                while run >= 16
                {
                    scan.ac.add(0xF0, 0)
                    run -= 16
                }

                let value    = cast(s32, coefficients[ZigzagToBlock[index]])
                let category = magnitudeCategory(value)
                scan.ac.add(cast(u32, (run << 4)) | category, withAmplitude(0, value, category))
                next      = index + 1
                remaining &= remaining - 1
            }

            if next < 64
            {
                writeProgressiveEnd!{Luma, true}(scan)
            }
        }
        else
        {
            scan.writer.writeAc!{Luma}(coefficients, occupied)
        }
    }

    #[Swag.Inline]
    private mtd writeProgressiveBlock!{Luma: bool, Optimize: bool}(samples: [*] s16, scale: [*] f32, scan: *ProgressiveScan)
    {
        let occupied = quantization(samples, scale, .du)
        .writeProgressiveDc!{Luma, Optimize}(.du[0], scan)
        writeProgressiveAc!{Luma, Optimize}(scan, .du, occupied)
    }

    private mtd loadFromGray(source: [*] const u8, columns, rows: u32)
    {
        for y in 8
        {
            let row = source - Math.min(y, rows - 1) * .stride
            for x in 8
            {
                .duY[y * 8 + x] = cast(s16, row[Math.min(x, columns - 1)]) - 128
            }
        }
    }

    mtd encodeGrayscale!{Progressive: bool, Optimize: bool = false}(scan: maybe *ProgressiveScan = null)
    {
        var predictor: s16
        let pixels = unwrap .pixels
        let width  = cast(u32, .imageX)
        let height = cast(u32, .imageY)
        for var y = 0_u32; y < height; y += 8
        {
            let line = pixels + (height - 1 - y) * .stride
            let rows = Math.min(8_u32, height - y)
            for var x = 0_u32; x < width; x += 8
            {
                .loadFromGray(line + x, Math.min(8_u32, width - x), rows)
                #static if Progressive
                {
                    .writeProgressiveBlock!{true, Optimize}(.duY, .fdtblY, unwrap scan)
                }
                else
                {
                    .processDU!{true}(.duY, .fdtblY, ref predictor)
                }
            }
        }
    }

    private mtd encodeProgressiveFullChroma!{Optimize: bool}(scans: [*] ProgressiveScan)
    {
        let pixels = unwrap .pixels
        let width  = cast(u32, .imageX)
        let height = cast(u32, .imageY)
        for var y = 0_u32; y < height; y += 8
        {
            let line = pixels + (height - 1 - y) * .stride
            let rows = Math.min(8_u32, height - y)
            for var x = 0_u32; x < width; x += 8
            {
                let columns = Math.min(8_u32, width - x)
                let source  = line + cast(u64, x) * .pixelSize
                if rows == 8 and columns == 8
                {
                    .loadFromRGB!{true}(source, 8, 8)
                }
                else
                {
                    .loadFromRGB!{false}(source, columns, rows)
                }

                .writeProgressiveBlock!{true, Optimize}(.duY, .fdtblY, scans)
                .writeProgressiveBlock!{false, Optimize}(.duCb, .fdtblCb, scans + 1)
                .writeProgressiveBlock!{false, Optimize}(.duCr, .fdtblCb, scans + 2)
            }
        }
    }

    #[Swag.Inline]
    private mtd isProgressiveFlatMcu!{HalfHeight: bool}(source: [*] const u8)->bool
    {
        let right = source + 8 * .pixelSize
        let color = rgbWord(source)
        if rgbWord(right + 7 * .pixelSize) != color or rgbWord(right) != color
        {
            return false
        }

        #static if HalfHeight
        {
            let bottomLeft  = source - 8 * .stride
            let bottomRight = right - 8 * .stride
            if rgbWord(bottomLeft) != color or rgbWord(bottomRight) != color
            {
                return false
            }
        }

        if not flatColorBlock(source, .stride, .pixelSize, 8, 8) or
           not flatColorBlock(right, .stride, .pixelSize, 8, 8)
        {
            return false
        }

        #static if HalfHeight
        {
            if not flatColorBlock(bottomLeft, .stride, .pixelSize, 8, 8) or
               not flatColorBlock(bottomRight, .stride, .pixelSize, 8, 8)
            {
                return false
            }
        }

        return true
    }

    #[Swag.Inline]
    private mtd flatProgressiveMcuSamples(source: [*] const u8)->{y, cb, cr: s32}
    {
        let red   = cast(s32, source[.redOffset])
        let green = cast(s32, source[1])
        let blue  = cast(s32, source[.blueOffset])
        let y     = componentOf(red, green, blue, CoeffYR, CoeffYG, CoeffYB, 32_768) - 128
        let cb    = componentOf(red, green, blue, CoeffCbR, CoeffCbG, CoeffCbB, 32_767)
        let cr    = componentOf(red, green, blue, CoeffCrR, CoeffCrG, CoeffCrB, 32_767)
        return {y, cb, cr}
    }

    #[Swag.Inline]
    private func progressiveFlatDc(sample: s32, scale: f32)->s16
    {
        // A uniform block has one DC term, scaled by eight in each AAN pass.
        let scaled = cast(f32, sample * 64) * scale
        return cast(s16, (cast(s16, (scaled + 16384.5)) - 16384))
    }

    private mtd writeFlatProgressiveMcu!{HalfHeight: bool, Optimize: bool}(source: [*] const u8, lumaBlock: u32, scans: [*] ProgressiveScan, lowerLuma: maybe [*] ProgressiveBlock)
    {
        let samples = .flatProgressiveMcuSamples(source)
        let y       = progressiveFlatDc(samples.y, .fdtblY[0])
        let cb      = progressiveFlatDc(samples.cb, .fdtblCb[0])
        let cr      = progressiveFlatDc(samples.cr, .fdtblCb[0])
        for (HalfHeight ? 4 : 2)
        {
            .writeProgressiveDc!{true, Optimize}(y, scans)
        }

        .writeProgressiveDc!{false, Optimize}(cb, scans + 1)
        .writeProgressiveDc!{false, Optimize}(cr, scans + 2)
        writeProgressiveEnd!{true, Optimize}(scans)
        writeProgressiveEnd!{true, Optimize}(scans)
        writeProgressiveEnd!{false, Optimize}(scans + 1)
        writeProgressiveEnd!{false, Optimize}(scans + 2)
        #static if HalfHeight
        {
            let lower = unwrap lowerLuma + lumaBlock
            lower[0].occupied = 0
            lower[1].occupied = 0
        }
    }

    private mtd writeProgressiveMcu!{HalfHeight: bool, Complete: bool, Optimize: bool}(source: [*] const u8, columns, rows, lumaBlock: u32, scans: [*] ProgressiveScan, lowerLuma: maybe [*] ProgressiveBlock)
    {
        const LumaBlocksHigh = HalfHeight ? 2_u32 : 1_u32
        const ChromaRows     = 8 / LumaBlocksHigh
        var cb, cr: [64] s16
        let blue = cast([*] s16, cb)
        let red  = cast([*] s16, cr)
        for blockY in LumaBlocksHigh
        {
            let y         = Complete ? cast(u32, blockY) * 8 : Math.min(cast(u32, blockY) * 8, rows - 1)
            let blockRows = Complete ? 8_u32 : Math.min(8_u32, rows - y)
            let line      = source - y * .stride
            for blockX in 2
            {
                let x = Complete ? cast(u32, blockX) * 8 : Math.min(cast(u32, blockX) * 8, columns - 1)
                let blockColumns = Complete ? 8_u32 : Math.min(8_u32, columns - x)
                .loadFromRGB!{Complete}(line + cast(u64, x) * .pixelSize, blockColumns, blockRows)
                let occupied = quantization(.duY, .fdtblY, .du)
                .writeProgressiveDc!{true, Optimize}(.du[0], scans)

                // Out-of-image blocks belong to the interleaved DC scan only.
                if Complete or (blockX * 8 < columns and blockY * 8 < rows)
                {
                    #static if HalfHeight
                    {
                        if blockY
                        {
                            // The noninterleaved AC scan finishes the upper raster row first.
                            let block = unwrap lowerLuma + lumaBlock + blockX
                            Memory.copy(block.coefficients, .du, #sizeof(block.coefficients))
                            block.occupied = occupied
                        }
                        else
                        {
                            writeProgressiveAc!{true, Optimize}(scans, .du, occupied)
                        }
                    }
                    else
                    {
                        writeProgressiveAc!{true, Optimize}(scans, .du, occupied)
                    }
                }

                let chromaOffset = blockY * ChromaRows * 8 + blockX * 4
                reduceChroma!{HalfHeight}(.duCb, blue + chromaOffset)
                reduceChroma!{HalfHeight}(.duCr, red + chromaOffset)
            }
        }

        .writeProgressiveBlock!{false, Optimize}(cb, .fdtblCb, scans + 1)
        .writeProgressiveBlock!{false, Optimize}(cr, .fdtblCb, scans + 2)
    }

    private mtd encodeProgressiveSubsampled!{HalfHeight: bool, Optimize: bool, Flat: bool = false}(scans: [*] ProgressiveScan)
    {
        #static if not Flat
        {
            if cast(u32, .imageX) * .imageY >= 524_288 and .preferFlatMcus!{HalfHeight}()
            {
                .encodeProgressiveSubsampled!{HalfHeight, Optimize, true}(scans)
                return
            }
        }

        const McuHeight = HalfHeight ? 16_u32 : 8_u32
        let pixels = unwrap .pixels
        let width  = cast(u32, .imageX)
        let height = cast(u32, .imageY)
        var lowerRow: Array!{ProgressiveBlock}
        #static if HalfHeight
        {
            lowerRow.allocator = .stream!.allocator
            lowerRow.resize((width + 7) / 8)
        }

        for var y = 0_u32; y < height; y += McuHeight
        {
            let line = pixels + (height - 1 - y) * .stride
            let rows = Math.min(McuHeight, height - y)
            for var x = 0_u32; x < width; x += 16
            {
                let source  = line + cast(u64, x) * .pixelSize
                let columns = Math.min(16_u32, width - x)
                if rows == McuHeight and columns == 16
                {
                    #static if Flat
                    {
                        if .isProgressiveFlatMcu!{HalfHeight}(source)
                        {
                            .writeFlatProgressiveMcu!{HalfHeight, Optimize}(source, x / 8, scans, lowerRow.storage())
                            continue
                        }
                    }

                    .writeProgressiveMcu!{HalfHeight, true, Optimize}(source, 16, McuHeight, x / 8, scans, lowerRow.storage())
                }
                else
                {
                    .writeProgressiveMcu!{HalfHeight, false, Optimize}(source, columns, rows, x / 8, scans, lowerRow.storage())
                }
            }

            #static if HalfHeight
            {
                if rows > 8
                {
                    let blocks = lowerRow.storage()
                    for blockIndex in lowerRow.count
                    {
                        let block = blocks + blockIndex
                        writeProgressiveAc!{true, Optimize}(scans, block.coefficients, block.occupied)
                    }
                }
            }
        }
    }

    private mtd writeOptimizedProgressive(scans: [*] ProgressiveScan, grayscale: bool, lumaBlocks: u32)
    {
        let components = grayscale ? 1 : 3
        for i in components where scans[i].endRun
        {
            flushEndRun(scans + i)
        }

        var lumaDc, lumaAc, chromaDc, chromaAc: ProgressiveHuffmanTable
        buildProgressiveHuffman!{false}(ref lumaDc, scans[0].dc.counts)
        buildProgressiveHuffman!{true}(ref lumaAc, scans[0].ac.counts)
        if not grayscale
        {
            buildProgressiveHuffman!{false}(ref chromaDc, scans[1].dc.counts, scans[2].dc.counts)
            buildProgressiveHuffman!{true}(ref chromaAc, scans[1].ac.counts, scans[2].ac.counts)
        }

        .writeOptimizedHuffmanTables(ref lumaDc, ref lumaAc, ref chromaDc, ref chromaAc, grayscale)
        .writeProgressiveDcHeader(grayscale)
        let luma = scans[0].dc.values.storage()
        if grayscale
        {
            for i in scans[0].dc.values.count
            {
                .writeProgressiveToken(luma[i], lumaDc.codes)
            }
        }
        else
        {
            let blue = scans[1].dc.values.storage()
            let red  = scans[2].dc.values.storage()
            var position: u64
            for i in scans[1].dc.values.count
            {
                for lumaBlocks
                {
                    .writeProgressiveToken(luma[position], lumaDc.codes)
                    position += 1
                }

                .writeProgressiveToken(blue[i], chromaDc.codes)
                .writeProgressiveToken(red[i], chromaDc.codes)
            }
        }

        .finishScan()

        for component in components
        {
            let selector = component == 0 ? 0_u8 : 1_u8
            .writeSingleScanHeader(cast(u8, (component + 1)), selector, 1, 63)
            let table  = component == 0 ? ref lumaAc : ref chromaAc
            let tokens = scans[component].ac.values.storage()
            for i in scans[component].ac.values.count
            {
                .writeProgressiveToken(tokens[i], table.codes)
            }

            .finishScan()
        }
    }

    private mtd encodeProgressiveScans!{Optimize: bool}(chroma: EncodeChromaMode, grayscale: bool, lumaBlocks: u32)
    {
        var scans: [3] ProgressiveScan
        let components = grayscale ? 1 : 3
        #static if Optimize
        {
            for component in components
            {
                scans[component].dc.values.allocator = .stream!.allocator
                scans[component].ac.values.allocator = .stream!.allocator
            }
        }
        else
        {
            .writeDHTinfo()
            .writeProgressiveDcHeader(grayscale)
            for component in components
            {
                let scan = ref scans[component]
                scan.data.allocator = .stream!.allocator
                scan.writer.startProgressiveAcScan(ref scan.data, cast(u8, (component + 1)))
            }
        }

        if grayscale
        {
            .encodeGrayscale!{true, Optimize}(ref scans[0])
        }
        else
        {
            switch chroma
            {
            case .Yuv444: .encodeProgressiveFullChroma!{Optimize}(scans)
            case .Yuv422: .encodeProgressiveSubsampled!{false, Optimize}(scans)
            case .Yuv420: .encodeProgressiveSubsampled!{true, Optimize}(scans)
            }
        }

        #static if Optimize
        {
            .writeOptimizedProgressive(scans, grayscale, lumaBlocks)
        }
        else
        {
            .finishScan()
            for component in components
            {
                .appendProgressiveScan(ref scans[component])
            }
        }
    }

    mtd encodeProgressive(chroma: EncodeChromaMode, grayscale: bool)
    {
        let mcuWidth   = grayscale or chroma == .Yuv444 ? 8_u32 : 16
        let mcuHeight  = grayscale or chroma != .Yuv420 ? 8_u32 : 16
        let lumaBlocks = mcuWidth / 8 * (mcuHeight / 8)
        let columns    = (cast(u32, .imageX) + mcuWidth - 1) / mcuWidth
        let rows       = (cast(u32, .imageY) + mcuHeight - 1) / mcuHeight
        let blocks     = cast(u64, columns) * rows * (grayscale ? 1_u32 : lumaBlocks + 2)

        // At most 64 four-byte symbols per block fit on the tapes. Limit them to 64 MiB of symbols.
        if blocks <= 262_144
        {
            .encodeProgressiveScans!{true}(chroma, grayscale, lumaBlocks)
        }
        else
        {
            .encodeProgressiveScans!{false}(chroma, grayscale, lumaBlocks)
        }
    }
}
