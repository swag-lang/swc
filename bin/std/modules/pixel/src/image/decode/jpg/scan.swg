//! Format: Joint Photographic Experts Group (JPEG) decoder component.
//! Supported: Sequential, progressive and lossless grayscale, YCbCr, directly sampled RGB, and CMYK or YCCK images.
//! Not supported: Arithmetic-coded lossless and hierarchical JPEG, and unsupported chroma sampling layouts.
//! Role: This file owns scan parsing, entropy decode, sampling, and color conversion.
//
#global namespace Jpg

using Swag, Core, Core.Errors

private struct ProgressiveRowBlock
{
    coefficients:    maybe [*] const s16
    quantization:    maybe [*] const s16
    coefficientStep: u64
}

impl Decoder
{
    func coeffBufGetp(cb: CoeffBuf, blkX, blkY: s32)->[*] s16
    {
        Swag.assert(blkX < cb.blockNumX)
        Swag.assert(blkY < cb.blockNumY)
        let block = cast(u64, blkY) * cast(u64, cb.blockNumX) + cast(u64, blkX)
        return cb.values.storage() + block * 64
    }

    mtd decodeProgressiveRow()
    {
        // Every MCU in this row uses the same component layout and quantization tables.
        let source: *const Decoder = .rowSource orelse me
        var blocks: [MaxBlocksPerMcu] ProgressiveRowBlock
        var blockCount             = 0
        let singleComponent        = .compsInScan == 1
        for componentNum in .compsInScan
        {
            let component  = .compList[componentNum]
            let horizontal = singleComponent ? 1 : .compSampH[component]
            let vertical   = singleComponent ? 1 : .compSampV[component]
            let weights    = source.quant[.compQuant[component]].storage()
            let blockY     = .blockMcuY[component]
            .blockMcuY[component] += vertical
            for y in vertical
            {
                let coefficients = coeffBufGetp(source.coefficients[component], 0, blockY + y)
                for x in horizontal
                {
                    blocks[blockCount] = {coefficients + 64 * x, weights, cast(u64, horizontal) * 64}
                    blockCount         += 1
                }
            }
        }

        var dequantized: [64] s16
        let output = cast([*] s16, dequantized)
        var sample = .safeSampleBuf()
        for mcu in .mcusPerRow
        {
            for i in blockCount
            {
                let block        = ref blocks[i]
                let coefficients = (unwrap block.coefficients) + cast(u64, mcu) * block.coefficientStep
                let quantization = unwrap block.quantization
                for row in 8
                {
                    let offset  = row * 8
                    let weights = Math.Simd.load(quantization + offset)
                    let samples = Math.Simd.load(coefficients + offset)
                    Math.Simd.store(output + offset, samples * weights)
                }

                idct(output, sample)
                sample += 64
            }
        }
    }

    mtd restartProcess() fail
    {
        var i = 1536
        while i > 0
        {
            if .getChar() == 0xFF
            {
                break
            }

            i -= 1
        }

        if i == 0
        {
            fail InvalidFormatError{"bad restart marker"}
        }

        var c = 0
        while i > 0
        {
            c = .getChar()
            if c != 0xFF
            {
                break
            }

            i -= 1
        }

        if i == 0
        {
            fail InvalidFormatError{"bad restart marker"}
        }

        if c != (.nextRestartNum + cast(u32, Marker.M_RST0))
        {
            fail InvalidFormatError{"bad restart marker"}
        }

        Memory.clear(ref .lastDcVal, cast(u64, .compsInFrame) * #sizeof(u32))

        .eobRun         = 0
        .restartsLeft   = .restartInterval
        .nextRestartNum = (.nextRestartNum + 1) & 7
        .primeEntropyBits()
    }

    #[Swag.Inline]
    mtd huffDecode(ph: *HuffTables)->s32
    {
        // A short code carries its own length in the look-ahead table.
        let symbol = ph.lookUp[.entropyBits >> (64 - HuffLookupBits)]
        if symbol < 0
        {
            return .decodeLongHuffCode(ph, symbol, HuffLookupBits)
        }

        .skipEntropyBits(symbol >> 8)
        return symbol & 0xFF
    }

    #[Swag.NoInline]
    private mtd decodeLongHuffCode(ph: *HuffTables, prefix, prefixBits: s32)->s32
    {
        .skipEntropyBits(prefixBits)
        var symbol = prefix
        for
        {
            symbol = ph.tree[~symbol + (1 - .readEntropyBits(1))]
            if symbol >= 0
            {
                break
            }
        }

        return symbol
    }

    // Baseline scans keep their bit cursor in locals between entropy words.
    #[Swag.Inline]
    mtd skipLocalEntropyBits(bits: *u64, count: *s32, consumed: s32)
    {
        deref bits  <<= consumed
        deref count -= consumed
        if deref count < 16
        {
            deref bits  |= cast(u64, .readBaselineEntropyWord()) << (32 - deref count)
            deref count += 32
        }
    }

    #[Swag.Inline]
    mtd readLocalEntropyBits(bits: *u64, count: *s32, consumed: s32)->u32
    {
        let value = cast(u32, deref bits >> (64 - consumed))
        .skipLocalEntropyBits(bits, count, consumed)
        return value
    }

    #[Swag.NoInline]
    mtd readLocalLongCode(table: *HuffTables, prefix, prefixBits: s32, bits: *u64, count: *s32)->s32
    {
        .skipLocalEntropyBits(bits, count, prefixBits)
        var value = prefix
        for
        {
            value = table.tree[~value + (1 - .readLocalEntropyBits(bits, count, 1))]
            if value >= 0
            {
                return value
            }
        }
    }

    mtd decodeNextRow!{Factor: u32, Render422: bool = false, Rgb: bool = false}(output: maybe [*] u8 = null, rows: s32 = 0) fail
    {
        try checkDecodeCancellation()
        let missing = .maxBlocksPerRow - .mcusPerRow * cast(s32, .blocksPerMcu)
        if missing < 0
        {
            fail InvalidFormatError{"decode error"}
        }

        const BlockBytes = (8 / Factor) * (8 / Factor)

        var coefficients: [64] s16
        let p      = cast([*] s16, ref coefficients[0])
        var sample = .safeSampleBuf()
        var bits   = .entropyBits
        var count  = .entropyCount
        for mcu in .mcusPerRow
        {
            if .restartInterval and (.restartsLeft == 0)
            {
                try .restartProcess()
                bits  = .entropyBits
                count = .entropyCount
            }

            for mcuBlock in .blocksPerMcu
            {
                let block      = ref .baselineBlocks[mcuBlock]
                let q          = unwrap block.quant
                let previousDc = unwrap block.previousDc

                let dc   = unwrap block.dc
                let code = dc.lookUp[bits >> (64 - HuffLookupBits)]
                var s: s32
                if code < 0
                {
                    s = .readLocalLongCode(dc, code, HuffLookupBits, ref bits, ref count)
                }
                else
                {
                    .skipLocalEntropyBits(ref bits, ref count, code >> 8)
                    s = code & 255
                }

                if s != 0
                {
                    s = extendSign(.readLocalEntropyBits(ref bits, ref count, s), s)
                }

                s += #wrap deref previousDc
                deref previousDc = s

                p[0] = cast #wrap(s16, s * #wrap q[0])
                let ph     = unwrap block.ac
                let lookup = ph.baselineAc.storage()

                var k  = 1
                var ac = 0_s16
                while k < 64
                {
                    let entry = lookup[bits >> (64 - BaselineAcLookupBits)]
                    var run, amplitude: s32
                    if entry >= 1 << 24
                    {
                        // This prefix includes both the code and the amplitude bits.
                        .skipLocalEntropyBits(ref bits, ref count, entry >> 24)
                        run       = (entry >> 4) & 0x0F
                        amplitude = (entry << 8) >> 24
                    }
                    else
                    {
                        if entry < 0
                        {
                            s = .readLocalLongCode(ph, entry, BaselineAcLookupBits, ref bits, ref count)
                        }
                        else
                        {
                            .skipLocalEntropyBits(ref bits, ref count, entry >> 8)
                            s = entry & 0xFF
                        }

                        run = s >> 4
                        s   &= 0x0F
                        if not s
                        {
                            if run != 15
                            {
                                break
                            }

                            if k + 15 > 63
                            {
                                fail InvalidFormatError{"decode error"}
                            }

                            k += 16
                            continue
                        }

                        amplitude = extendSign(.readLocalEntropyBits(ref bits, ref count, s), s)
                    }

                    k += run
                    if k > 63
                    {
                        fail InvalidFormatError{"decode error"}
                    }

                    #static if Factor != 8
                    {
                        let value = cast #wrap(s16, amplitude * q[k])
                        p[ZigzagToTransposed[k]] = value
                        ac |= value
                    }

                    k += 1
                }

                #static if Factor == 1
                {
                    // Keep the current coefficients hot and reuse their storage for the next block.
                    if ac
                    {
                        // The first ten zigzag positions lie in the low-frequency 4x4 corner.
                        if k <= 10
                        {
                            idctFull!{true}(p, sample)
                        }
                        else
                        {
                            idctFull!{false}(p, sample)
                        }

                        Memory.clear(p, 64_u64 * #sizeof(s16))
                    }
                    else
                    {
                        idctFlat(p[0], sample)
                    }
                }
                else
                {
                    reducedBlock!{Factor}(p, sample, ac != 0)
                    if ac
                    {
                        Memory.clear(p, 64_u64 * #sizeof(s16))
                    }
                }

                sample += BlockBytes
            }

            #static if Render422
            {
                // Reuse the same four sample blocks after writing the current unit to the image.
                sample = .safeSampleBuf()
                let columns = Math.min(16, .imageSizeX - mcu * 16)
                convert422Mcu!{Rgb}((unwrap output) + mcu * 48, sample, rows, columns, .realDestBytesPerScanLine)
            }
            else
            {
                discard mcu, output, rows
            }

            .restartsLeft -= 1
        }

        .entropyBits  = bits
        .entropyCount = count

        // Blocks omitted by a partial scan had zero coefficients in the row buffer.
        if missing
        {
            Memory.set(sample, 128, cast(u64, missing) * BlockBytes)
        }
    }

    mtd decodeScanLine!{Rgb: bool}(destination: maybe [*] u8 = null)->[*] u8 fail
    {
        if .mcuLinesLeft == 0
        {
            if .progressiveFlag
            {
                try checkDecodeCancellation()
                if let lanes = .rowLanes
                {
                    .renderLaneRow(lanes, unwrap .rowSource)
                }
                else
                {
                    .decodeProgressiveRow()
                }
            }
            else
            {
                try .decodeNextRow!{1}()
            }

            if .totalLinesLeft <= .maxMcuSizeY
            {
                try .findEoi()
            }

            .mcuLinesLeft = .maxMcuSizeY
        }

        let first  = destination orelse .scanLine0.storage()
        var output = first
        switch .scanType
        {
        case YH2V2, YH1V2:
            if (.mcuLinesLeft & 1) == 0
            {
                let second = destination and .totalLinesLeft > 1 ?
                             first - cast(u64, .realDestBytesPerScanLine) : .scanLine1.storage()
                if .scanType == YH2V2
                {
                    .convertH2V2!{Rgb}(first, second, destination and .realDestBytesPerScanLine != .destBytesPerScanLine)
                }
                else
                {
                    .convertH1V2!{Rgb}(first, second)
                }
            }
            else
            {
                output = destination orelse .scanLine1.storage()
            }

        case YH2V1:
            .convertH2V1!{Rgb}(first)

        case YH1V1:
            .convertH1V1!{Rgb}(first, destination and .realDestBytesPerScanLine != .destBytesPerScanLine)

        case RGBH1V1:
            .convertRgbH1V1!{Rgb}(first)

        case CmykH1V1:
            .convertCmykH1V1!{Rgb}(first)

        case CmykGeneric:
            .convertCmykGeneric!{Rgb}(first)

        case YGeneric:
            .convertGeneric!{Rgb, false}(first)

        case RgbGeneric:
            .convertGeneric!{Rgb, true}(first)

        case GrayScale:
            .convertGrayscale(first)
        }

        .mcuLinesLeft   -= 1
        .totalLinesLeft -= 1
        return output
    }

    mtd initThreeComponentGrid() fail
    {
        let maxSamplingH = Math.max(.compSampH[0], .compSampH[1], .compSampH[2])
        let maxSamplingV = Math.max(.compSampV[0], .compSampV[1], .compSampV[2])
        for component in 3
        {
            if maxSamplingH % .compSampH[component] or maxSamplingV % .compSampV[component]
            {
                fail UnsupportedFormatError{"JPEG component sampling ratios must divide the MCU sampling grid"}
            }

            .maxBlocksPerMcu += .compSampH[component] * .compSampV[component]
        }

        .maxMcuSizeX = maxSamplingH * 8
        .maxMcuSizeY = maxSamplingV * 8
    }

    mtd initFrame() fail
    {
        if .compsInFrame == 1
        {
            .scanType        = GrayScale
            .maxBlocksPerMcu = 1
            .maxMcuSizeX     = 8
            .maxMcuSizeY     = 8
        }
        else if .compsInFrame == 3
        {
            let directRgb = (.hasAdobeMarker and .adobeTransform == 0) or
                            (not .hasAdobeMarker and
                             not .hasJfifMarker and
                             .compIdent[0] == 'R' and
                             .compIdent[1] == 'G' and
                             .compIdent[2] == 'B')
            if .decOptions.keepJpegRgbSamples and not .hasAdobeMarker
            {
                try .initThreeComponentGrid()
                .scanType = .maxMcuSizeX == 8 and .maxMcuSizeY == 8 ? RGBH1V1 : RgbGeneric
            }
            else if directRgb
            {
                for i in 3
                {
                    if .compSampH[i] != 1 or .compSampV[i] != 1
                    {
                        fail UnsupportedFormatError{"JPEG direct RGB only supports 1x1 component sampling"}
                    }
                }

                .scanType        = RGBH1V1
                .maxBlocksPerMcu = 3
                .maxMcuSizeX     = 8
                .maxMcuSizeY     = 8
            }
            else
            {
                if (.compSampH[0] == 1) and
                   (.compSampH[1] == 1) and
                   (.compSampH[2] == 1) and
                   (.compSampV[1] == .compSampV[0]) and
                   (.compSampV[2] == .compSampV[0])
                {
                    .scanType        = YH1V1
                    .maxBlocksPerMcu = 3 * .compSampV[0]
                    .maxMcuSizeX     = 8
                    .maxMcuSizeY     = 8 * .compSampV[0]
                }
                else if (.compSampH[0] == 2) and
                        (.compSampH[1] == 1) and
                        (.compSampH[2] == 1) and
                        (.compSampV[1] == .compSampV[0]) and
                        (.compSampV[2] == .compSampV[0])
                {
                    // Some encoders group two vertical block rows without subsampling them.
                    .scanType        = YH2V1
                    .maxBlocksPerMcu = 4 * .compSampV[0]
                    .maxMcuSizeX     = 16
                    .maxMcuSizeY     = 8 * .compSampV[0]
                }
                else if (.compSampH[0] == 1) and
                        (.compSampV[0] == 2) and
                        (.compSampH[1] == 1) and
                        (.compSampV[1] == 1) and
                        (.compSampH[2] == 1) and
                        (.compSampV[2] == 1)
                {
                    .scanType        = YH1V2
                    .maxBlocksPerMcu = 4
                    .maxMcuSizeX     = 8
                    .maxMcuSizeY     = 16
                }
                else if (.compSampH[0] == 2) and
                        (.compSampV[0] == 2) and
                        (.compSampH[1] == 1) and
                        (.compSampV[1] == 1) and
                        (.compSampH[2] == 1) and
                        (.compSampV[2] == 1)
                {
                    .scanType        = YH2V2
                    .maxBlocksPerMcu = 6
                    .maxMcuSizeX     = 16
                    .maxMcuSizeY     = 16
                }
                else
                {
                    try .initThreeComponentGrid()
                    .scanType = YGeneric
                }
            }
        }
        else if .compsInFrame == 4
        {
            let maxSamplingH = Math.max(.compSampH[0], .compSampH[1], .compSampH[2], .compSampH[3])
            let maxSamplingV = Math.max(.compSampV[0], .compSampV[1], .compSampV[2], .compSampV[3])
            for component in 4
            {
                if maxSamplingH % .compSampH[component] or maxSamplingV % .compSampV[component]
                {
                    fail UnsupportedFormatError{"JPEG component sampling ratios must divide the MCU sampling grid"}
                }

                .maxBlocksPerMcu += .compSampH[component] * .compSampV[component]
            }

            // Adobe writers store the light that each ink leaves, and the others store its amount.
            if not .mapCmyk
            {
                let mask = .hasAdobeMarker ? 0_u8 : 255_u8
                .simpleCmyk = true
                .cmykMasks  = [mask, mask, mask, mask]
            }

            .scanType = maxSamplingH == 1 and
                        maxSamplingV == 1 and
                        .adobeTransform != 2 and
                        not .hasCmykColorKey ? CmykH1V1 : CmykGeneric
            .maxMcuSizeX = maxSamplingH * 8
            .maxMcuSizeY = maxSamplingV * 8
        }
        else
        {
            fail UnsupportedFormatError{"unsupported color space"}
        }

        if .maxBlocksPerMcu > MaxBlocksPerMcu
        {
            fail UnsupportedFormatError{"JPEG MCU has too many blocks"}
        }

        .maxMcusPerRow = (.imageSizeX + (.maxMcuSizeX - 1)) / .maxMcuSizeX
        .maxMcusPerCol = (.imageSizeY + (.maxMcuSizeY - 1)) / .maxMcuSizeY

        if .scanType == GrayScale
        {
            .destBytesPerPixel = 1
        }
        else if .hasCmykColorKey
        {
            .destBytesPerPixel = 4
        }
        else
        {
            .destBytesPerPixel = 3
        }

        // Conversion writes whole MCUs, including padding at the right edge.
        .destBytesPerScanLine     = .maxMcusPerRow * .maxMcuSizeX * .destBytesPerPixel
        .realDestBytesPerScanLine = (.imageSizeX * .destBytesPerPixel)

        .maxBlocksPerRow = .maxMcusPerRow * .maxBlocksPerMcu
        .totalLinesLeft  = .imageSizeY
        .mcuLinesLeft    = 0
        if not .decOptions.decodePixels
        {
            return
        }

        .scanLine0.resize(cast(u64, .destBytesPerScanLine) + 8)
        let scanLine0 = .scanLine0.storage()
        Memory.clear(scanLine0, cast(u64, .destBytesPerScanLine))

        .scanLine1.resize(cast(u64, .destBytesPerScanLine) + 8)
        let scanLine1 = .scanLine1.storage()
        Memory.clear(scanLine1, cast(u64, .destBytesPerScanLine))

        // The conversions read whole vectors, so the last sample of a row is followed by enough
        // slack for a sixteen-byte read that starts on it.
        .sampleBuf.resize(cast(u64, .maxBlocksPerRow) * 64 + 64)
        .pSampleBuf = .sampleBuf.buffer
    }

    mtd initScan()->bool fail
    {
        if .scanHeaderReady
        {
            .scanHeaderReady = false
        }
        else if not try .locateSosMarker()
        {
            return false
        }

        if .progressiveFlag and not .sequentialFlag
        {
            try .validateProgressiveScan()
        }

        .calcMcuBlockOrder()
        if not .arithmeticFlag
        {
            try .checkHuffTables()
        }

        try .checkQuantTables()

        if not .progressiveFlag and .decOptions.decodePixels
        {
            for index in .blocksPerMcu
            {
                let component = .mcuOrg[index]
                .baselineBlocks[index] = BaselineBlock{
                    dc: ref .h[.compDcTab[component]],
                    ac: ref .h[.compAcTab[component]],
                    quant: .quant[.compQuant[component]].storage(),
                    previousDc: ref .lastDcVal[component]}
            }
        }

        Memory.clear(.lastDcVal, cast(u64, .compsInFrame) * #sizeof(u32))

        .eobRun = 0
        if .restartInterval
        {
            .restartsLeft   = .restartInterval
            .nextRestartNum = 0
        }

        .fixInBuffer()
        return true
    }

    mtd stuffChar(q: u8)
    {
        .inBufOfs -= 1
        let inBufOfs = unwrap .inBufOfs
        deref inBufOfs = q
        .inBufLeft     += 1
    }

    mtd fixInBuffer()
    {
        if .bitsLeft == 16
        {
            .stuffChar(cast(u8, ((.bitBuf >> 16) & 0xFF)))
        }

        if .bitsLeft >= 8
        {
            .stuffChar(cast(u8, ((.bitBuf >> 24) & 0xFF)))
        }

        .stuffChar(cast(u8, (.bitBuf & 0xFF)))
        .stuffChar(cast(u8, ((.bitBuf >> 8) & 0xFF)))
        .entropyStart = .streamSeek - .inBufLeft
        .primeEntropyBits()
    }

    mtd checkQuantTables() fail
    {
        for i in .compsInScan
        {
            if .quant[.compQuant[.compList[i]]].isEmpty()
            {
                fail InvalidFormatError{"undefined quant table"}
            }
        }
    }

    // Lookup ranges are powers of two, so vector fills never have a partial group.
    #[Swag.Inline]
    func repeatHuffEntry(destination: [*] s32, count, value: s32)
    {
        if count >= 4
        {
            let entry = Math.Simd.splat(value)
            for group in count / 4
            {
                Math.Simd.store(destination + group * 4, entry)
            }
        }
        else
        {
            for i in count
            {
                destination[i] = value
            }
        }
    }

    mtd makeHuffTable(idx: s32, hs: *HuffTables)
    {
        let packAmplitude = idx >= MaxHuffTables / 2 and (.decOptions.decodePixels or (.progressiveFlag and .decOptions.decodeMetadata))
        let wideAc        = packAmplitude and not .progressiveFlag and .decOptions.decodePixels
        let lookupBits    = wideAc ? BaselineAcLookupBits : HuffLookupBits
        var lookup        = cast([*] s32, ref hs.lookUp[0])
        if wideAc
        {
            hs.baselineAc.resize(BaselineAcLookupCount)
            lookup = hs.baselineAc.storage()
        }

        let counts  = .huffNum[idx].storage()
        let symbols = .huffVal[idx].storage()
        if not .progressiveFlag
        {
            let standard = standardHuffMap(idx, counts, symbols)
            if standard.lookup.count
            {
                Memory.copy(lookup, (unwrap standard.lookup).buffer, standard.lookup.count * #sizeof(s32))
                Memory.copy(hs.tree, (unwrap standard.tree).buffer, #sizeof(hs.tree))
                return
            }
        }

        buildHuffMap(counts, symbols, lookup, hs.tree, lookupBits, packAmplitude)
    }

    func buildHuffMap(counts, symbols: [*] const u8, lookup, tree: [*] s32, lookupBits: s32, packAmplitude: bool)
    {
        var huffSize: [257] u8
        var huffCode: [257] u32

        var p = 0
        for l in 1 to 16
        {
            for var i = 1; i <= counts[l]; i += 1
            {
                huffSize[p] = cast(u8, l)
                p += 1
            }
        }

        huffSize[p] = 0
        let lastp = p
        var cde   = 0
        var si    = huffSize[0]
        p = 0

        while huffSize[p]
        {
            while huffSize[p] == si
            {
                huffCode[p] = cde
                p, cde      += 1
            }

            cde <<= 1
            si  += 1
        }

        Memory.clear(tree, 512 * #sizeof(s32))

        // A prefix that no code covers only appears in a malformed stream. Reading it as a
        // one-bit symbol keeps the scan moving, where an entry consuming no bit would not.
        let lookupCount = 1 << lookupBits
        repeatHuffEntry(lookup, lookupCount, 1 << 8)

        var nextFreeEntry = -1
        p = 0
        while p < lastp
        {
            let i = symbols[p]
            cde = huffCode[p]
            let codeSize = huffSize[p]
            if codeSize <= lookupBits
            {
                cde <<= (lookupBits - codeSize)
                let entry         = (cast(s32, codeSize) << 8) | cast(s32, i)
                let amplitudeSize = cast(s32, (i & 0x0F))
                let totalSize     = cast(s32, codeSize) + amplitudeSize
                if packAmplitude and amplitudeSize and amplitudeSize <= 7 and totalSize <= lookupBits
                {
                    // Lookaheads with the same amplitude differ only in their trailing bits.
                    let repetitions = 1 << (lookupBits - totalSize)
                    for raw in 1 << amplitudeSize
                    {
                        let amplitude = extendSign(cast(u32, raw), amplitudeSize)
                        let packed    = entry | ((amplitude & 0xFF) << 16) | (totalSize << 24)
                        repeatHuffEntry(lookup + cde, repetitions, packed)
                        cde += repetitions
                    }
                }
                else
                {
                    repeatHuffEntry(lookup + cde, 1 << (lookupBits - codeSize), entry)
                }
            }
            else
            {
                // A long code reaches a subtree instead, and a subtree entry is the only negative
                // value a prefix can hold: anything else means the slot is still free.
                let subtree      = (cde >> (codeSize - lookupBits)) & (lookupCount - 1)
                var currentEntry = lookup[subtree]
                if currentEntry >= 0
                {
                    lookup[subtree] = nextFreeEntry
                    currentEntry    = nextFreeEntry
                    nextFreeEntry   -= 2
                }

                cde <<= (16 - (codeSize - lookupBits))
                for var l = codeSize; l > lookupBits + 1; l -= 1
                {
                    if (cde & 0x8000) == 0
                    {
                        currentEntry -= 1
                    }

                    if tree[-currentEntry - 1] == 0
                    {
                        tree[-currentEntry - 1] = nextFreeEntry
                        currentEntry  = nextFreeEntry
                        nextFreeEntry -= 2
                    }
                    else
                    {
                        currentEntry = tree[-currentEntry - 1]
                    }

                    cde <<= 1
                }

                if (cde & 0x8000) == 0
                {
                    currentEntry -= 1
                }

                tree[-currentEntry - 1] = i
            }

            p += 1
        }
    }

    mtd checkHuffTables() fail
    {
        // An abbreviated stream defines no entropy coding of its own and relies on the tables of
        // the specification, which is exactly how a camera writes the Motion JPEG frames of a
        // recording.
        if .hasNoHuffTable()
        {
            .installDefaultHuffTables()
        }

        for i in .compsInScan
        {
            if (.spectralStart == 0) and (.huffNum[.compDcTab[.compList[i]]].isEmpty())
            {
                fail InvalidFormatError{"undefined huff table"}
            }

            if (.spectralEnd > 0) and (.huffNum[.compAcTab[.compList[i]]].isEmpty())
            {
                fail InvalidFormatError{"undefined huff table"}
            }
        }

        // Header-only probes validate the referenced tables but do not consume entropy codes.
        if not .decOptions.decodePixels and (not .progressiveFlag or not .decOptions.decodeMetadata)
        {
            return
        }

        for i in MaxHuffTables where .huffNum[i].count and not .h[i].ready
        {
            // Only a lossless scan has differences of sixteen bits.
            var used: u64
            for count in .huffNum[i]
            {
                used += count
            }

            if i < MaxHuffTables / 2 and
               not .losslessFlag and
               Slice.contains(.huffVal[i].toSlice()[until used], cast(u8, MaxLosslessCategory))
            {
                fail InvalidFormatError{"invalid JPEG DC Huffman symbol"}
            }

            .makeHuffTable(i, ref .h[i])
            .h[i].ready = true
        }
    }

    mtd calcMcuBlockOrder()
    {
        var maxSampH = 1
        var maxSampV = 1

        for cid in .compsInFrame
        {
            maxSampH = Math.max(maxSampH, .compSampH[cid])
            maxSampV = Math.max(maxSampV, .compSampV[cid])
        }

        for cid in .compsInFrame
        {
            .compBlocksH[cid] = ((((.imageSizeX * .compSampH[cid]) + (maxSampH - 1)) / maxSampH) + 7) / 8
            .compBlocksV[cid] = ((((.imageSizeY * .compSampV[cid]) + (maxSampV - 1)) / maxSampV) + 7) / 8
        }

        if .compsInScan == 1
        {
            .mcusPerRow = .compBlocksH[.compList[0]]
            .mcusPerCol = .compBlocksV[.compList[0]]
        }
        else
        {
            .mcusPerRow = (((.imageSizeX + 7) / 8) + (maxSampH - 1)) / maxSampH
            .mcusPerCol = (((.imageSizeY + 7) / 8) + (maxSampV - 1)) / maxSampV
        }

        if .compsInScan == 1
        {
            .mcuOrg[0]    = .compList[0]
            .blocksPerMcu = 1
        }
        else
        {
            .blocksPerMcu = 0
            for cNum in .compsInScan
            {
                let cid       = .compList[cNum]
                var numBlocks = .compSampH[cid] * .compSampV[cid]
                while numBlocks
                {
                    .mcuOrg[.blocksPerMcu] = cid
                    .blocksPerMcu += 1
                    numBlocks     -= 1
                }
            }
        }
    }

    mtd initFirstScan() fail
    {
        let res = try .initScan()
        if not res
        {
            fail InvalidFormatError{"unexpected marker"}
        }
    }
}
