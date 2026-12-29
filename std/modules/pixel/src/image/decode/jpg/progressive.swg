//! Format: Joint Photographic Experts Group (JPEG) decoder component.
//! Supported: Sequential, progressive and lossless grayscale, YCbCr, RGB, and CMYK or YCCK images.
//! Not supported: Arithmetic-coded lossless and hierarchical JPEG, and unsupported chroma sampling layouts.
//! Role: This file owns progressive scan coefficient refinement.
//
#global namespace Jpg
#global #[Swag.StrictSafety]

using Swag, Core, Core.Errors

// The coefficients of a component that a scan changes.
internal struct ScanPlane
{
    #[Swag.View]
    values: [..] s16 = []
    #[Swag.View]
    nonzeroAc: [..] u64 = []
    width:     u64     // Blocks of a row.
}

impl Decoder
{
    // The first write to new memory costs more than the write itself, so workers share it.
    func clearCoefficients(values: [..] s16)
        where lends values
    {
        const PartCount = 512 * 1024
        let parts = Swag.partsOf(values, PartCount)
        parallel for |parts| index in parts.count()
        {
            Slice.clear(parts[index])
        }
    }

    #[Swag.Inline]
    mtd decodeBlockDcFirst(cmpId: u32, block: [..] s16)
    {
        var s = .huffDecode(ref .h[.compDcTab[cmpId]])
        if s != 0
        {
            s = extendSign(.readEntropyBits(s), s)
        }

        s        += #wrap .lastDcVal[cmpId]
        .lastDcVal[cmpId] = s
        block[0] = cast #wrap(s16, s << .successiveLow)
    }

    #[Swag.Inline]
    mtd decodeBlockDcRefine(block: [..] s16)
    {
        if .readEntropyBits(1)
        {
            block[0] |= (1_s16 << .successiveLow)
        }
    }

    // Makes room for coefficients without a value.
    func openCoefficients(values: *Array!{s16}, count: u64)
        where ends values
        where lends values
    {
        #[Swag.Trusted("The call that follows writes every coefficient")]
        {
            values.resizeUninitialized(count)
        }

        clearCoefficients(values.toSlice())
    }

    // A short AC prefix can carry both its Huffman symbol and its signed amplitude.
    #[Swag.Inline]
    mtd decodeProgressiveAc(table: *const HuffTables)->s32
    {
        let entry = table.lookUp[.entropyBits >> (64 - HuffLookupBits)]
        if entry < 0
        {
            return .decodeLongHuffCode(table, entry, HuffLookupBits)
        }

        if entry >= 1 << 24
        {
            .skipEntropyBits(entry >> 24)
            return entry
        }

        .skipEntropyBits(entry >> 8)
        return entry & 255
    }

    mtd decodeBlockAcFirst(p: [..] s16, present: *u64, table: *const HuffTables)->bool
    {
        var mask = deref present
        for var k = .spectralStart; k <= .spectralEnd; k += 1
        {
            let symbol = .decodeProgressiveAc(table)
            let r      = (symbol >> 4) & 15
            let s      = symbol & 15

            if s
            {
                k += r
                if k > 63
                {
                    return false
                }

                let amplitude   = symbol >= 1 << 24 ? (symbol << 8) >> 24 : extendSign(.readEntropyBits(s), s)
                let coefficient = cast #wrap(s16, amplitude << .successiveLow)
                p[ZigzagToTransposed[k]] = coefficient
                let bit = 1_u64 << k
                mask = (mask & ~bit) | (coefficient != 0 ? bit : 0)
            }
            else
            {
                if r == 15
                {
                    k += 15
                    if k > 63
                    {
                        return false
                    }
                }
                else
                {
                    .eobRun = 1 << r
                    if r
                    {
                        .eobRun += .readEntropyBits(r)
                    }

                    .eobRun -= 1
                    break
                }
            }
        }

        deref present = mask
        return true
    }

    // Decodes the AC coefficients of a block that a sequential scan stores after its DC coefficient.
    private mtd decodeSequentialAc(component: u32, values: [..] s16, present: *u64) fail
    {
        .spectralStart = 1
        defer .spectralStart = 0
        let decoded = .decodeBlockAcFirst(values, present, ref .h[.compAcTab[component]])
        if not decoded or .eobRun
        {
            fail InvalidFormatError{"decode error"}
        }
    }

    #[Swag.Inline]
    mtd refineCoefficient(coeff: *s16, bit: s16)
    {
        let value = deref coeff
        if .readEntropyBits(1) and (value & bit) == 0
        {
            let sign = value >> 15
            deref coeff = value + #wrap ((bit ^ sign) - #wrap sign)
        }
    }

    mtd decodeBlockAcRefine(p: [..] s16, present: *u64, table: *const HuffTables, band: u64, bit: s16)->bool
    {
        let first     = .spectralStart
        let last      = .spectralEnd
        var remaining = deref present & band
        var k         = first

        while .eobRun == 0 and k <= last
        {
            let symbol = .decodeProgressiveAc(table)
            var run    = (symbol >> 4) & 15
            let size   = symbol & 15
            var coefficient: s16
            if size
            {
                if size != 1
                {
                    return false
                }

                let positive = symbol >= 1 << 24 ? (symbol & 0x00800000) == 0 : .readEntropyBits(1) != 0
                coefficient = positive ? bit : -bit
            }
            else if run != 15
            {
                .eobRun = (1 << run) + (run ? .readEntropyBits(run) : 0)
                break
            }

            // Refinement bits are stored only for occupied positions, while the run counts
            // vacant positions. Skip directly to the next occupied index in the scan band.
            while remaining
            {
                let occupied = cast(s32, Swag.trailingZeros(remaining))
                let zeros    = occupied - k
                if run < zeros
                {
                    break
                }

                run -= zeros
                .refineCoefficient(ref p[ZigzagToTransposed[occupied]], bit)
                remaining &= remaining - 1
                k         = occupied + 1
            }

            k = Math.min(k + run, last + 1)
            if coefficient and k < 64
            {
                p[ZigzagToTransposed[k]] = coefficient
                deref present |= 1_u64 << k
            }

            k += 1
        }

        if .eobRun
        {
            while remaining
            {
                let occupied = cast(s32, Swag.trailingZeros(remaining))
                .refineCoefficient(ref p[ZigzagToTransposed[occupied]], bit)
                remaining &= remaining - 1
            }

            .eobRun -= 1
        }

        return true
    }

    // An AC scan always visits one component in coefficient-block order.
    mtd decodeAcScan!{REFINE: bool}(planes: [..] const ScanPlane, queue: maybe *const ScanQueue) fail
    {
        let component    = .compList[0]
        let table        = ref .h[.compAcTab[component]]
        let coefficients = ref planes[component]
        let band         = (Swag.U64.Max << .spectralStart) & (Swag.U64.Max >> (63 - .spectralEnd))
        let bit          = cast(s16, 1 << .successiveLow)
        for mcuRow in .mcusPerCol
        {
            try checkDecodeCancellation()
            .beginScanRow(queue, mcuRow)
            defer .endScanRow(queue, mcuRow)
            var block   = cast(u64, mcuRow) * coefficients.width
            var columns = .mcusPerRow
            while columns
            {
                if .restartInterval and .restartsLeft == 0
                {
                    try .restartProcess()
                }

                var count = 1
                if .eobRun and (not REFINE or not (coefficients.nonzeroAc[block] & band))
                {
                    // A first-pass run touches no coefficients. In refinement, only blocks
                    // with coefficients in this band consume bits. Stop at such a block,
                    // the end of the row, or the next restart marker.
                    var limit = Math.min(.eobRun, columns)
                    if .restartInterval
                    {
                        limit = Math.min(limit, .restartsLeft)
                    }

                    #static if REFINE
                    {
                        while count < limit and not (coefficients.nonzeroAc[block + cast(u64, count)] & band)
                        {
                            count += 1
                        }
                    }
                    else
                    {
                        count = limit
                    }

                    .eobRun -= count
                }
                else
                {
                    let values  = coefficients.values[block * 64 until block * 64 + 64]
                    let present = ref coefficients.nonzeroAc[block]
                    let decoded = REFINE ? .decodeBlockAcRefine(values, present, table, band, bit) : .decodeBlockAcFirst(values, present, table)
                    if not decoded
                    {
                        fail InvalidFormatError{"decode error"}
                    }
                }

                .restartsLeft -= count
                columns       -= count
                block         += cast(u64, count)
            }
        }
    }

    mtd decodeDcScan!{Refine: bool}(planes: [..] const ScanPlane, queue: maybe *const ScanQueue) fail
    {
        var blockMcutX: [MaxComponents] s32
        var blockMcutY: [MaxComponents] s32

        for mcuRow in .mcusPerCol
        {
            try checkDecodeCancellation()
            .beginScanRow(queue, mcuRow)
            defer .endScanRow(queue, mcuRow)
            blockMcutX = [0, 0, 0, 0]
            for _ in .mcusPerRow
            {
                var blockMcuOfsX = 0
                var blockMcuOfsY = 0

                if .restartInterval and (.restartsLeft == 0)
                {
                    try .restartProcess()
                }

                for mcuBlock in .blocksPerMcu
                {
                    let componentId = .mcuOrg[mcuBlock]
                    let blkX        = blockMcutX[componentId] + blockMcuOfsX
                    let blkY        = blockMcutY[componentId] + blockMcuOfsY
                    let plane       = ref planes[componentId]
                    let block       = cast(u64, blkY) * plane.width + cast(u64, blkX)
                    let values      = plane.values[block * 64 until block * 64 + 64]
                    #static if Refine
                    {
                        .decodeBlockDcRefine(values)
                    }
                    else
                    {
                        .decodeBlockDcFirst(componentId, values)
                        if .sequentialFlag
                        {
                            try .decodeSequentialAc(componentId, values, ref plane.nonzeroAc[block])
                        }
                    }

                    if .compsInScan == 1
                    {
                        blockMcutX[componentId] += 1
                    }
                    else
                    {
                        blockMcuOfsX += 1
                        if blockMcuOfsX == .compSampH[componentId]
                        {
                            blockMcuOfsX = 0
                            blockMcuOfsY += 1
                            if blockMcuOfsY == .compSampV[componentId]
                            {
                                blockMcuOfsY = 0
                                blockMcutX[componentId] += .compSampH[componentId]
                            }
                        }
                    }
                }

                .restartsLeft -= 1
            }

            if .compsInScan == 1
            {
                blockMcutY[.compList[0]] += 1
            }
            else
            {
                for n in .compsInScan
                {
                    let componentId = .compList[n]
                    blockMcutY[componentId] += .compSampV[componentId]
                }
            }
        }
    }

    mtd validateProgressiveScan() fail
    {
        if .spectralStart > .spectralEnd or .spectralEnd > 63
        {
            fail InvalidFormatError{"bad sos spectral"}
        }

        if .spectralStart == 0 ? .spectralEnd != 0 : .compsInScan != 1
        {
            fail InvalidFormatError{"bad sos spectral"}
        }

        if .successiveHigh != 0 and .successiveLow != .successiveHigh - 1
        {
            fail InvalidFormatError{"bad sos successive"}
        }
    }

    // Decodes the entropy-coded data of the current scan to `planes`. A queued scan waits for the others in `queue`.
    mtd decodeProgressiveScan(planes: [..] const ScanPlane, queue: maybe *const ScanQueue) fail
    {
        if .arithmeticFlag
        {
            try .decodeArithmeticScan(planes, queue)
            return
        }

        let refinementScan = .successiveHigh != 0
        if .spectralStart == 0
        {
            if refinementScan
            {
                try .decodeDcScan!{true}(planes, queue)
            }
            else
            {
                try .decodeDcScan!{false}(planes, queue)
            }
        }
        else if refinementScan
        {
            try .decodeAcScan!{true}(planes, queue)
        }
        else
        {
            try .decodeAcScan!{false}(planes, queue)
        }
    }

    // Gives each component its place among the blocks, and returns their number.
    private mtd placePlanes()->u64
    {
        var blocks: u64
        for i in .compsInFrame
        {
            .planes[i] = {blocks, .maxMcusPerRow * .compSampH[i], .maxMcusPerCol * .compSampV[i]}
            blocks     += cast(u64, .planes[i].blockNumX) * cast(u64, .planes[i].blockNumY)
        }

        return blocks
    }

    mtd initProgressive() fail
        where ends .metadata
        where ends .coefficients
        where ends .nonzeroAc
        where lends me
    {
        let blocks = .placePlanes()
        .nonzeroAc.resize(blocks)
        openCoefficients(ref .coefficients, blocks * 64)
        try checkDecodeCancellation()

        try .decodeProgressiveScans()
        if .lastMarkerSynthetic
        {
            fail InvalidFormatError{"JPEG data ends before the end-of-image marker"}
        }

        // The masks have no further use once every scan has been decoded.
        .nonzeroAc.free()

        // Rendering reads every component, even one that no scan mentions.
        for i in .compsInFrame where not .hasQuant[.compQuant[i]]
        {
            fail InvalidFormatError{"undefined quant table"}
        }

        // Match the transposed coefficient layout so dequantization can multiply a vector of
        // coefficients at a time.
        for table in MaxQuantTables
        {
            var weights: [64] s16
            for i in 64
            {
                weights[ZigzagToTransposed[i]] = .quant[table][i]
            }

            .quant[table] = weights
        }

        .compsInScan = .compsInFrame
        for i in .compsInFrame
        {
            .compList[i] = i
        }

        .calcMcuBlockOrder()
    }
}
