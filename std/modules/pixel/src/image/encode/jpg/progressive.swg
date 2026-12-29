//! Format: Joint Photographic Experts Group (JPEG) encoder component.
//! Supported: Progressive Huffman-coded scans with full precision in each band.
//! Role: Schedule scans and feed them the same quantized blocks as sequential encoding.
//
#global namespace Jpg
#global #[Swag.StrictSafety]

using Core

private struct ProgressiveScan
{
    writer:    Writer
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

impl Writer
{
    mtd finishScan()
        where ends .stream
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

    private mtd startProgressiveAcScan(component: u8)
        where ends .stream
    {
        .writeSingleScanHeader(component, component == 1 ? 0_u8 : 1_u8, 1, 63)
    }

    private mtd appendProgressiveScan(data: *const ConcatBuffer)
        where ends .stream
        where .stream apart from data
    {
        for bucket in data
        {
            .stream.addBytes(bucket.bytes(), false)
        }
    }

    // Ends the own stream of a scan, and appends it to the file.
    private mtd closeProgressiveScan(scan: *ProgressiveScan)
        where ends .stream
        where ends scan.writer.stream
        where .stream apart from scan
    {
        scan.writer.finishScan()
        .appendProgressiveScan(ref scan.writer.stream)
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
    private func writeProgressiveAc!{Luma: bool, Optimize: bool}(scan: *ProgressiveScan, coefficients: [..] const s16, occupied: u64)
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
    private mtd writeProgressiveBlock!{Luma: bool, Optimize: bool}(samples: [..] const s16, scale: [..] const f32, scan: *ProgressiveScan)
    {
        let occupied = quantization(samples, scale, .du)
        .writeProgressiveDc!{Luma, Optimize}(.du[0], scan)
        writeProgressiveAc!{Luma, Optimize}(scan, .du, occupied)
    }

    private mtd encodeProgressiveGray!{Optimize: bool}(scan: *ProgressiveScan)
    {
        let width  = cast(u32, .imageX)
        let height = cast(u32, .imageY)
        for var y = 0_u32; y < height; y += 8
        {
            let line = (height - 1 - y) * .stride
            let rows = Math.min(8_u32, height - y)
            for var x = 0_u32; x < width; x += 8
            {
                let columns = Math.min(8_u32, width - x)
                if rows == 8 and columns == 8
                {
                    .loadFromGray!{true}(line + x, 8, 8)
                }
                else
                {
                    .loadFromGray!{false}(line + x, columns, rows)
                }

                .writeProgressiveBlock!{true, Optimize}(.duY, .fdtblY, scan)
            }
        }
    }

    private mtd encodeProgressiveFullChroma!{Optimize: bool}(scans: [..] ProgressiveScan)
    {
        let width  = cast(u32, .imageX)
        let height = cast(u32, .imageY)
        for var y = 0_u32; y < height; y += 8
        {
            let line = (height - 1 - y) * .stride
            let rows = Math.min(8_u32, height - y)
            for var x = 0_u32; x < width; x += 8
            {
                let columns = Math.min(8_u32, width - x)
                let at      = line + cast(u64, x) * .pixelSize
                if rows == 8 and columns == 8
                {
                    .loadFromRGB!{true}(at, 8, 8)
                }
                else
                {
                    .loadFromRGB!{false}(at, columns, rows)
                }

                .writeProgressiveBlock!{true, Optimize}(.duY, .fdtblY, ref scans[0])
                .writeProgressiveBlock!{false, Optimize}(.duCb, .fdtblCb, ref scans[1])
                .writeProgressiveBlock!{false, Optimize}(.duCr, .fdtblCb, ref scans[2])
            }
        }
    }

    #[Swag.Inline]
    private mtd flatProgressiveMcuSamples(at: u64)->struct {y, cb, cr: s32}
    {
        let red   = cast(s32, .pixels[at + .redOffset])
        let green = cast(s32, .pixels[at + 1])
        let blue  = cast(s32, .pixels[at + .blueOffset])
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

    private mtd writeFlatProgressiveMcu!{HalfHeight: bool, Optimize: bool}(at: u64, lumaBlock: u32, scans: [..] ProgressiveScan, lowerLuma: [..] ProgressiveBlock)
    {
        let samples = .flatProgressiveMcuSamples(at)
        let y       = progressiveFlatDc(samples.y, .fdtblY[0])
        let cb      = progressiveFlatDc(samples.cb, .fdtblCb[0])
        let cr      = progressiveFlatDc(samples.cr, .fdtblCb[0])
        for _ in (HalfHeight ? 4 : 2)
        {
            .writeProgressiveDc!{true, Optimize}(y, ref scans[0])
        }

        .writeProgressiveDc!{false, Optimize}(cb, ref scans[1])
        .writeProgressiveDc!{false, Optimize}(cr, ref scans[2])
        writeProgressiveEnd!{true, Optimize}(ref scans[0])
        writeProgressiveEnd!{true, Optimize}(ref scans[0])
        writeProgressiveEnd!{false, Optimize}(ref scans[1])
        writeProgressiveEnd!{false, Optimize}(ref scans[2])
        #static if HalfHeight
        {
            lowerLuma[lumaBlock].occupied     = 0
            lowerLuma[lumaBlock + 1].occupied = 0
        }
    }

    private mtd writeProgressiveMcu!{HalfHeight: bool, Complete: bool, Optimize: bool}(at: u64, columns, rows, lumaBlock: u32, scans: [..] ProgressiveScan, lowerLuma: [..] ProgressiveBlock)
    {
        const LumaBlocksHigh = HalfHeight ? 2_u32 : 1_u32
        const ChromaRows     = 8 / LumaBlocksHigh
        var cb, cr: [64] s16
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
                let occupied = quantization(.duY, .fdtblY, .du)
                .writeProgressiveDc!{true, Optimize}(.du[0], ref scans[0])

                // Out-of-image blocks belong to the interleaved DC scan only.
                if Complete or (blockX * 8 < columns and blockY * 8 < rows)
                {
                    #static if HalfHeight
                    {
                        if blockY
                        {
                            // The noninterleaved AC scan finishes the upper raster row first.
                            let block = ref lowerLuma[lumaBlock + blockX]
                            block.coefficients = .du
                            block.occupied     = occupied
                        }
                        else
                        {
                            writeProgressiveAc!{true, Optimize}(ref scans[0], .du, occupied)
                        }
                    }
                    else
                    {
                        writeProgressiveAc!{true, Optimize}(ref scans[0], .du, occupied)
                    }
                }

                let chromaOffset = blockY * ChromaRows * 8 + blockX * 4
                reduceChroma!{HalfHeight}(.duCb, cb[chromaOffset to])
                reduceChroma!{HalfHeight}(.duCr, cr[chromaOffset to])
            }
        }

        .writeProgressiveBlock!{false, Optimize}(cb, .fdtblCb, ref scans[1])
        .writeProgressiveBlock!{false, Optimize}(cr, .fdtblCb, ref scans[2])
    }

    private mtd encodeProgressiveSubsampled!{HalfHeight: bool, Optimize: bool, Flat: bool = false}(scans: [..] ProgressiveScan)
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
        let width  = cast(u32, .imageX)
        let height = cast(u32, .imageY)
        var lowerRow: Array!{ProgressiveBlock}
        #static if HalfHeight
        {
            lowerRow.setAllocator(.stream.allocator)
            lowerRow.resize((width + 7) / 8)
        }

        for var y = 0_u32; y < height; y += McuHeight
        {
            let line = (height - 1 - y) * .stride
            let rows = Math.min(McuHeight, height - y)
            for var x = 0_u32; x < width; x += 16
            {
                let at      = line + cast(u64, x) * .pixelSize
                let columns = Math.min(16_u32, width - x)
                if rows == McuHeight and columns == 16
                {
                    #static if Flat
                    {
                        if .isFlatMcu!{HalfHeight}(at)
                        {
                            .writeFlatProgressiveMcu!{HalfHeight, Optimize}(at, x / 8, scans, lowerRow.toSlice())
                            continue
                        }
                    }

                    .writeProgressiveMcu!{HalfHeight, true, Optimize}(at, 16, McuHeight, x / 8, scans, lowerRow.toSlice())
                }
                else
                {
                    .writeProgressiveMcu!{HalfHeight, false, Optimize}(at, columns, rows, x / 8, scans, lowerRow.toSlice())
                }
            }

            #static if HalfHeight
            {
                if rows > 8
                {
                    for ref block in lowerRow
                    {
                        writeProgressiveAc!{true, Optimize}(ref scans[0], block.coefficients, block.occupied)
                    }
                }
            }
        }
    }

    private mtd writeOptimizedProgressive(scans: [..] ProgressiveScan, grayscale: bool, lumaBlocks: u32)
    {
        let components = grayscale ? 1 : 3
        for i in components where scans[i].endRun
        {
            flushEndRun(ref scans[i])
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
        let luma = scans[0].dc.tokens()
        if grayscale
        {
            for token in luma
            {
                .writeProgressiveToken(token, lumaDc.codes)
            }
        }
        else
        {
            let blue = scans[1].dc.tokens()
            let red  = scans[2].dc.tokens()
            var position: u64
            for i in blue.count
            {
                for _ in lumaBlocks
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
            let table = component == 0 ? ref lumaAc : ref chromaAc
            for token in scans[component].ac.tokens()
            {
                .writeProgressiveToken(token, table.codes)
            }

            .finishScan()
        }
    }

    private mtd encodeProgressiveScans!{Optimize: bool}(chroma: EncodeChromaMode, grayscale: bool, lumaBlocks: u32)
        where ends .stream
    {
        var scans: [3] ProgressiveScan
        let components = grayscale ? 1 : 3
        #static if Optimize
        {
            for component in components
            {
                scans[component].dc.values.setAllocator(.stream.allocator)
                scans[component].ac.values.setAllocator(.stream.allocator)
            }
        }
        else
        {
            .writeDHTinfo()
            .writeProgressiveDcHeader(grayscale)
            for component in components
            {
                let scan = ref scans[component]
                scan.writer.stream.allocator = .stream.allocator
                scan.writer.startProgressiveAcScan(cast(u8, (component + 1)))
            }
        }

        if grayscale
        {
            .encodeProgressiveGray!{Optimize}(ref scans[0])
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
                .closeProgressiveScan(ref scans[component])
            }
        }
    }

    mtd encodeProgressive(chroma: EncodeChromaMode, grayscale: bool)
        where ends .stream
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
