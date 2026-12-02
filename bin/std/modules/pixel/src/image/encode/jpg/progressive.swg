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
    private mtd(Luma: bool) writeProgressiveBlock(samples: [*] s16, scale: [*] f32, scan: *ProgressiveScan)
    {
        let occupied = quantization(samples, scale, .du)
        .writeDc(.du[0], &scan.predictor, Luma ? LumaDcCodes : ChromaDcCodes)
        scan.writer.writeAc!{Luma}(.du, occupied)
    }

    private mtd loadFromGray(source: const [*] u8, columns, rows: u32)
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

    mtd(Progressive: bool) encodeGrayscale(scan: *ProgressiveScan? = null)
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
                    .writeProgressiveBlock!{true}(.duY, .fdtblY, unwrap scan)
                }
                else
                {
                    .processDU!{true}(.duY, .fdtblY, &predictor)
                }
            }
        }
    }

    private mtd encodeProgressiveFullChroma(scans: [*] ProgressiveScan)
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

                .writeProgressiveBlock!{true}(.duY, .fdtblY, scans)
                .writeProgressiveBlock!{false}(.duCb, .fdtblCb, scans + 1)
                .writeProgressiveBlock!{false}(.duCr, .fdtblCb, scans + 2)
            }
        }
    }

    #[Swag.Inline]
    private mtd(HalfHeight: bool) isProgressiveFlatMcu(source: const [*] u8)->bool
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
    private mtd flatProgressiveMcuSamples(source: const [*] u8)->{y, cb, cr: s32}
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

    private mtd(HalfHeight: bool) writeFlatProgressiveMcu(source: const [*] u8, lumaBlock: u32, scans: [*] ProgressiveScan, lowerLuma: [*] ProgressiveBlock?)
    {
        let samples = .flatProgressiveMcuSamples(source)
        let y       = progressiveFlatDc(samples.y, .fdtblY[0])
        let cb      = progressiveFlatDc(samples.cb, .fdtblCb[0])
        let cr      = progressiveFlatDc(samples.cr, .fdtblCb[0])
        for (HalfHeight ? 4 : 2)
        {
            .writeDc(y, &scans[0].predictor, LumaDcCodes)
        }

        .writeDc(cb, &scans[1].predictor, ChromaDcCodes)
        .writeDc(cr, &scans[2].predictor, ChromaDcCodes)
        scans[0].writer.writePackedCode(LumaAcCodes[0])
        scans[0].writer.writePackedCode(LumaAcCodes[0])
        scans[1].writer.writePackedCode(ChromaAcCodes[0])
        scans[2].writer.writePackedCode(ChromaAcCodes[0])
        #static if HalfHeight
        {
            let lower = unwrap lowerLuma + lumaBlock
            lower[0].occupied = 0
            lower[1].occupied = 0
        }
    }

    private mtd(HalfHeight: bool, Complete: bool) writeProgressiveMcu(source: const [*] u8, columns, rows, lumaBlock: u32, scans: [*] ProgressiveScan, lowerLuma: [*] ProgressiveBlock?)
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
                .writeDc(.du[0], &scans[0].predictor, LumaDcCodes)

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
                            scans[0].writer.writeAc!{true}(.du, occupied)
                        }
                    }
                    else
                    {
                        scans[0].writer.writeAc!{true}(.du, occupied)
                    }
                }

                let chromaOffset = blockY * ChromaRows * 8 + blockX * 4
                reduceChroma!{HalfHeight}(.duCb, blue + chromaOffset)
                reduceChroma!{HalfHeight}(.duCr, red + chromaOffset)
            }
        }

        .writeProgressiveBlock!{false}(cb, .fdtblCb, scans + 1)
        .writeProgressiveBlock!{false}(cr, .fdtblCb, scans + 2)
    }

    private mtd(HalfHeight: bool, Flat: bool = false) encodeProgressiveSubsampled(scans: [*] ProgressiveScan)
    {
        #static if not Flat
        {
            if cast(u32, .imageX) * .imageY >= 524_288 and .preferFlatMcus!{HalfHeight}()
            {
                .encodeProgressiveSubsampled!{HalfHeight, true}(scans)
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
                            .writeFlatProgressiveMcu!{HalfHeight}(source, x / 8, scans, lowerRow.storage())
                            continue
                        }
                    }

                    .writeProgressiveMcu!{HalfHeight, true}(source, 16, McuHeight, x / 8, scans, lowerRow.storage())
                }
                else
                {
                    .writeProgressiveMcu!{HalfHeight, false}(source, columns, rows, x / 8, scans, lowerRow.storage())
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
                        scans[0].writer.writeAc!{true}(block.coefficients, block.occupied)
                    }
                }
            }
        }
    }

    mtd encodeProgressive(chroma: EncodeChromaMode, grayscale: bool)
    {
        .writeProgressiveDcHeader(grayscale)
        var scans: [3] ProgressiveScan
        let components = grayscale ? 1 : 3
        for component in components
        {
            let scan = &scans[component]
            scan.data.allocator = .stream!.allocator
            scan.writer.startProgressiveAcScan(&scan.data, cast(u8, (component + 1)))
        }

        if grayscale
        {
            .encodeGrayscale!{true}(&scans[0])
        }
        else
        {
            switch chroma
            {
            case .Yuv444: .encodeProgressiveFullChroma(scans)
            case .Yuv422: .encodeProgressiveSubsampled!{false}(scans)
            case .Yuv420: .encodeProgressiveSubsampled!{true}(scans)
            }
        }

        .finishScan()
        for component in components
        {
            .appendProgressiveScan(&scans[component])
        }
    }
}
