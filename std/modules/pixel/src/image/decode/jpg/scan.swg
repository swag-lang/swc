//! Format: Joint Photographic Experts Group (JPEG) decoder component.
//! Supported: Sequential, progressive and lossless grayscale, YCbCr, RGB, and CMYK or YCCK images.
//! Not supported: Arithmetic-coded lossless and hierarchical JPEG, and unsupported chroma sampling layouts.
//! Role: This file owns scan parsing, entropy decode, sampling, and color conversion.
//
#global namespace Jpg
#global #[Swag.StrictSafety]

using Swag, Core, Core.Errors

private struct ProgressiveRowBlock
{
    #[Swag.View]
    coefficients: [..] const s16 = []
    #[Swag.View]
    quantization: [..] const s16 = []
    step:         u64     // Coefficients between this block and the one of the next MCU.
}

impl Decoder
{
    mtd decodeProgressiveRow(from: maybe *const ScanTables)
    {
        let source: *const ScanTables = from orelse ref .tables

        // Every MCU in this row uses the same component layout and quantization tables.
        var blocks: [MaxBlocksPerMcu] ProgressiveRowBlock
        var blockCount      = 0
        let singleComponent = .compsInScan == 1
        for componentNum in .compsInScan
        {
            let component  = .compList[componentNum]
            let horizontal = singleComponent ? 1 : .compSampH[component]
            let vertical   = singleComponent ? 1 : .compSampV[component]
            let weights    = source.quant[.compQuant[component]][0 to]
            let blockY     = .blockMcuY[component]
            .blockMcuY[component] += vertical
            for y in vertical
            {
                let plane = ref source.planes[component]
                let block = plane.first + cast(u64, blockY + y) * cast(u64, plane.blockNumX)
                let row   = source.coefficients.toSlice()[block * 64 to]
                for x in cast(u64, horizontal)
                {
                    blocks[blockCount] = {row[x * 64 to], weights, cast(u64, horizontal) * 64}
                    blockCount         += 1
                }
            }
        }

        var dequantized: [64] s16
        let samples = .sampleBuf.toSlice()
        var sample  = 0_u64
        for mcu in cast(u64, .mcusPerRow)
        {
            for i in blockCount
            {
                let block        = ref blocks[i]
                let first        = mcu * block.step
                let coefficients = block.coefficients[first until first + 64]
                let quantization = block.quantization[until 64]
                for row in 8_u64
                {
                    let weights = Slice.loadAt!{Math.Simd.S16x8}(quantization, row * 8)
                    let values  = Slice.loadAt!{Math.Simd.S16x8}(coefficients, row * 8)
                    Slice.storeAt(dequantized, row * 8, values * weights)
                }

                idct(dequantized, samples[sample until sample + 64])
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

        .lastDcVal = [0, 0, 0, 0]

        .eobRun         = 0
        .restartsLeft   = .restartInterval
        .nextRestartNum = (.nextRestartNum + 1) & 7
        .primeEntropyBits()
    }

    #[Swag.Inline]
    mtd huffDecode(ph: *const HuffTables)->s32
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
    private mtd decodeLongHuffCode(ph: *const HuffTables, prefix, prefixBits: s32)->s32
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
    mtd readLocalLongCode(table: *const HuffTables, prefix, prefixBits: s32, bits: *u64, count: *s32)->s32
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

    // Decodes a row of MCUs to the sample buffer, or to the `lines` rows of `output` that end before the row `end`.
    mtd decodeNextRow!{Factor: u32, Render422: bool = false, Rgb: bool = false}(from: maybe *const ScanTables, output: maybe *const Swag.Tile!{u8} = null, end: u64 = 0, lines: u64 = 0) fail
    {
        let source: *const ScanTables = from orelse ref .tables
        try checkDecodeCancellation()
        let missing = .maxBlocksPerRow - .mcusPerRow * cast(s32, .blocksPerMcu)
        if missing < 0
        {
            fail InvalidFormatError{"decode error"}
        }

        const BlockBytes = (8 / Factor) * (8 / Factor)

        var coefficients: [64] s16
        let samples = .sampleBuf.toSlice()
        var sample  = 0_u64
        var bits    = .entropyBits
        var count   = .entropyCount
        for mcu in cast(u64, .mcusPerRow)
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
                let q          = source.quant[block.quant][0 to]
                let previousDc = ref .lastDcVal[block.component]
                let dc         = ref source.h[block.dc]
                let code       = dc.lookUp[bits >> (64 - HuffLookupBits)]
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

                coefficients[0] = cast #wrap(s16, s * #wrap q[0])
                let ph = ref source.h[block.ac]

                var k  = 1
                var ac = 0_s16
                while k < 64
                {
                    let entry = ph.baselineAc[bits >> (64 - BaselineAcLookupBits)]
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
                        coefficients[ZigzagToTransposed[k]] = value
                        ac |= value
                    }

                    k += 1
                }

                let target = samples[sample until sample + BlockBytes]
                #static if Factor == 1
                {
                    // Keep the current coefficients hot and reuse their storage for the next block.
                    if ac
                    {
                        // The first ten zigzag positions lie in the low-frequency 4x4 corner.
                        if k <= 10
                        {
                            idctFull!{true}(coefficients, target)
                        }
                        else
                        {
                            idctFull!{false}(coefficients, target)
                        }

                        Slice.clear(coefficients)
                    }
                    else
                    {
                        idctFlat(coefficients[0], target)
                    }
                }
                else
                {
                    reducedBlock!{Factor}(coefficients, target, ac != 0)
                    if ac
                    {
                        Slice.clear(coefficients)
                    }
                }

                sample += BlockBytes
            }

            #static if Render422
            {
                // Reuse the same four sample blocks after writing the current unit to the image.
                sample = 0
                convert422Mcu!{Rgb}(unwrap output, end, lines, mcu * 48, Math.min(16, cast(u64, .imageSizeX) - mcu * 16), samples)
            }
            else
            {
                discard mcu, output, end, lines
            }

            .restartsLeft -= 1
        }

        .entropyBits  = bits
        .entropyCount = count

        // Blocks omitted by a partial scan had zero coefficients in the row buffer.
        if missing
        {
            Slice.fill(samples[sample until sample + cast(u64, missing) * BlockBytes], 128)
        }
    }

    // Decodes a row of MCUs when the samples hold no other line.
    mtd prepareLine(source: maybe *const ScanTables, lanes: maybe *const JoinedLanes) fail
        where ends .metadata
        where .metadata apart from source, lanes
    {
        if .mcuLinesLeft
        {
            return
        }

        if .progressiveFlag
        {
            try checkDecodeCancellation()
            if lanes
            {
                .renderLaneRow(lanes, source)
            }
            else
            {
                .decodeProgressiveRow(source)
            }
        }
        else
        {
            try .decodeNextRow!{1}(source)
        }

        if .totalLinesLeft <= .maxMcuSizeY
        {
            try .findEoi()
        }

        .mcuLinesLeft = .maxMcuSizeY
    }

    // Tells whether the next line is converted with the one that follows it, which shares its chroma samples.
    #[Swag.Inline]
    mtd const isFirstOfPair()->bool => (.scanType == YH2V2 or .scanType == YH1V2) and (.mcuLinesLeft & 1) == 0

    // Tells whether the line before the next one gave it too.
    #[Swag.Inline]
    mtd const isSecondOfPair()->bool => (.scanType == YH2V2 or .scanType == YH1V2) and (.mcuLinesLeft & 1) != 0

    #[Swag.Inline]
    mtd finishLine()
    {
        .mcuLinesLeft   -= 1
        .totalLinesLeft -= 1
    }

    mtd convertPair!{Rgb: bool}(first, second: [..] u8, clipTail: bool)
    {
        if .scanType == YH2V2
        {
            .convertH2V2!{Rgb}(first, second, clipTail)
        }
        else
        {
            .convertH1V2!{Rgb}(first, second)
        }
    }

    mtd convertLine!{Rgb: bool}(output: [..] u8, clipTail: bool)
    {
        switch .scanType
        {
        case YH2V1:       .convertH2V1!{Rgb}(output)
        case YH1V1:       .convertH1V1!{Rgb}(output, clipTail)
        case RGBH1V1:     .convertRgbH1V1!{Rgb}(output)
        case CmykH1V1:    .convertCmykH1V1!{Rgb}(output)
        case CmykGeneric: .convertCmykGeneric!{Rgb}(output)
        case YGeneric:    .convertGeneric!{Rgb, false}(output)
        case RgbGeneric:  .convertGeneric!{Rgb, true}(output)
        case GrayScale:   .convertGrayscale(output)
        }
    }

    // Decodes the next line to a buffer of the decoder, which also has the padding at the right edge.
    mtd decodeScanLine!{Rgb: bool}(source: maybe *const ScanTables, lanes: maybe *const JoinedLanes)->[..] const u8 fail
        where result from .scanLine0 or .scanLine1
        where ends .metadata
        where .metadata apart from source, lanes
    {
        try .prepareLine(source, lanes)
        defer .finishLine()
        if .isSecondOfPair()
        {
            return .scanLine1.toSlice()
        }

        if .isFirstOfPair()
        {
            .convertPair!{Rgb}(.scanLine0.toSlice(), .scanLine1.toSlice(), false)
        }
        else
        {
            .convertLine!{Rgb}(.scanLine0.toSlice(), false)
        }

        return .scanLine0.toSlice()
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
        where ends .scanLine0
        where ends .scanLine1
        where ends .sampleBuf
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
            if directRgb or (.decOptions.keepJpegRgbSamples and not .hasAdobeMarker)
            {
                try .initThreeComponentGrid()
                .scanType = .maxMcuSizeX == 8 and .maxMcuSizeY == 8 ? RGBH1V1 : RgbGeneric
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
        .scanLine1.resize(cast(u64, .destBytesPerScanLine) + 8)

        // The conversions read whole vectors, so the last sample of a row is followed by enough
        // slack for a sixteen-byte read that starts on it.
        .sampleBuf.resize(cast(u64, .maxBlocksPerRow) * 64 + 64)
    }

    mtd initScan()->bool fail
        where ends .metadata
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
                .baselineBlocks[index] = {cast(u32, .compDcTab[component]), cast(u32, .compAcTab[component]), .compQuant[component], component}
            }
        }

        .lastDcVal = [0, 0, 0, 0]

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
        .inBufOfs         -= 1
        .inBufLeft        += 1
        .inBuf[.inBufOfs] = q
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
            if not .hasQuant[.compQuant[.compList[i]]]
            {
                fail InvalidFormatError{"undefined quant table"}
            }
        }
    }

    mtd makeHuffTable(idx: s32, hs: *HuffTables)
    {
        let packAmplitude = idx >= MaxHuffTables / 2 and (.decOptions.decodePixels or (.progressiveFlag and .decOptions.decodeMetadata))
        let wideAc        = packAmplitude and not .progressiveFlag and .decOptions.decodePixels
        let counts        = .huffNum[idx][0 to]
        let symbols       = .huffVal[idx][0 to]
        if wideAc
        {
            .fillHuffTable(idx, counts, symbols, hs.baselineAc, hs.tree, BaselineAcLookupBits, packAmplitude)
        }
        else
        {
            .fillHuffTable(idx, counts, symbols, hs.lookUp, hs.tree, HuffLookupBits, packAmplitude)
        }
    }

    private mtd const fillHuffTable(idx: s32, counts, symbols: [..] const u8, lookup, tree: [..] s32, lookupBits: s32, packAmplitude: bool)
    {
        if not .progressiveFlag
        {
            let standard = standardHuffMap(idx, counts, symbols)
            if standard.lookup.count
            {
                Slice.copy(lookup, unwrap standard.lookup)
                Slice.copy(tree, unwrap standard.tree)
                return
            }
        }

        buildHuffMap(counts, symbols, lookup, tree, lookupBits, packAmplitude)
    }

    func buildHuffMap(counts, symbols: [..] const u8, lookup, tree: [..] s32, lookupBits: s32, packAmplitude: bool)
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

        Slice.clear(tree)

        // A prefix that no code covers only appears in a malformed stream. Reading it as a
        // one-bit symbol keeps the scan moving, where an entry consuming no bit would not.
        let lookupCount = 1 << lookupBits
        Slice.fill(lookup, 1 << 8)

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
                        Slice.fill(lookup[cde until cde + repetitions], packed)
                        cde += repetitions
                    }
                }
                else
                {
                    Slice.fill(lookup[cde until cde + (1_u32 << (lookupBits - codeSize))], entry)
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
            if (.spectralStart == 0) and not .hasHuff[.compDcTab[.compList[i]]]
            {
                fail InvalidFormatError{"undefined huff table"}
            }

            if (.spectralEnd > 0) and not .hasHuff[.compAcTab[.compList[i]]]
            {
                fail InvalidFormatError{"undefined huff table"}
            }
        }

        // Header-only probes validate the referenced tables but do not consume entropy codes.
        if not .decOptions.decodePixels and (not .progressiveFlag or not .decOptions.decodeMetadata)
        {
            return
        }

        for i in MaxHuffTables where .hasHuff[i] and not .h[i].ready
        {
            // Only a lossless scan has differences of sixteen bits, but the usual table of
            // twelve-bit images also holds their category.
            var used: u64
            for count in .huffNum[i]
            {
                used += count
            }

            if i < MaxHuffTables / 2 and
               not .losslessFlag and
               .precision == 8 and
               Slice.contains(.huffVal[i][until used], cast(u8, MaxLosslessCategory))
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
        where ends .metadata
    {
        let res = try .initScan()
        if not res
        {
            fail InvalidFormatError{"unexpected marker"}
        }
    }
}
