//! Format: Joint Photographic Experts Group (JPEG) decoder component.
//! Supported: Sequential, progressive and lossless grayscale, YCbCr, directly sampled RGB, and CMYK or YCCK images.
//! Not supported: Arithmetic-coded lossless and hierarchical JPEG, and unsupported chroma sampling layouts.
//! Role: This file owns progressive scan coefficient refinement.
//
#global namespace Jpg

using Swag, Core, Core.Errors

impl Decoder
{
    // The first write to new memory costs more than the write itself, so workers share it.
    func clearCoefficients(values: [*] s16, count: u64)
    {
        const PartCount = 512 * 1024
        parallel for |values, count| part in (count + PartCount - 1) / PartCount
        {
            let first = part * PartCount
            Memory.clear(values + first, Math.min(count - first, PartCount) * #sizeof(s16))
        }
    }

    func coeffBufOpen(blkNumX, blkNumY: s32)->CoeffBuf
    {
        with var result: #returntype
        {
            .blockNumX = blkNumX
            .blockNumY = blkNumY
            let blocks     = cast(u64, blkNumX) * cast(u64, blkNumY)
            let valueCount = blocks * 64
            .values.reserve(valueCount)
            clearCoefficients(.values.storage(), valueCount)
            .values.count = valueCount
            .nonzeroAc.reserve(blocks)
            Memory.clear(.nonzeroAc.storage(), blocks * #sizeof(u64))
            .nonzeroAc.count = blocks
        }

        return result
    }

    // The coefficients belong to the decoder that reads the headers of every scan.
    #[Swag.Inline]
    mtd coefficientPlane(component: u32)->*const CoeffBuf
    {
        let owner: *const Decoder = .rowSource orelse me
        return ref owner.coefficients[component]
    }

    mtd decodeBlockDcFirst(cmpId: u32, blkX, blkY: s32)
    {
        var p = coeffBufGetp(deref .coefficientPlane(cmpId), blkX, blkY)
        var s = .huffDecode(ref .h[.compDcTab[cmpId]])
        if s != 0
        {
            s = extendSign(.readEntropyBits(s), s)
        }

        s    += #wrap .lastDcVal[cmpId]
        .lastDcVal[cmpId] = s
        p[0] = cast #wrap(s16, s << .successiveLow)
    }

    mtd decodeBlockDcRefine(cmpId: u32, blkX, blkY: s32)
    {
        if .readEntropyBits(1)
        {
            var p = coeffBufGetp(deref .coefficientPlane(cmpId), blkX, blkY)
            p[0] |= (1_s16 << .successiveLow)
        }
    }

    // A short AC prefix can carry both its Huffman symbol and its signed amplitude.
    #[Swag.Inline]
    mtd decodeProgressiveAc(table: *HuffTables)->s32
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

    mtd decodeBlockAcFirst(p: [*] s16, present: *u64, table: *HuffTables)->bool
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
    private mtd decodeSequentialAc(component: u32, column, row: s32) fail
    {
        let plane = .coefficientPlane(component)
        let block = cast(u64, row) * cast(u64, plane.blockNumX) + cast(u64, column)
        .spectralStart = 1
        defer .spectralStart = 0
        let decoded = .decodeBlockAcFirst(plane.values.storage() + block * 64, ref plane.nonzeroAc.storage()[block], ref .h[.compAcTab[component]])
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

    mtd decodeBlockAcRefine(p: [*] s16, present: *u64, table: *HuffTables, band: u64, bit: s16)->bool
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
    mtd decodeAcScan!{REFINE: bool}() fail
    {
        let component    = .compList[0]
        let table        = ref .h[.compAcTab[component]]
        let coefficients = .coefficientPlane(component)
        let stride       = cast(u64, coefficients.blockNumX) * 64
        let band         = (Swag.U64.Max << .spectralStart) & (Swag.U64.Max >> (63 - .spectralEnd))
        let bit          = cast(s16, 1 << .successiveLow)
        var row          = coefficients.values.storage()
        var presenceRow  = coefficients.nonzeroAc.storage()
        for mcuRow in .mcusPerCol
        {
            try checkDecodeCancellation()
            .beginScanRow(mcuRow)
            defer .endScanRow(mcuRow)
            var block    = row
            var presence = presenceRow
            var columns  = .mcusPerRow
            while columns
            {
                if .restartInterval and .restartsLeft == 0
                {
                    try .restartProcess()
                }

                var count = 1
                if .eobRun and (not REFINE or not (presence[0] & band))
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
                        while count < limit and not (presence[count] & band)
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
                    let decoded = REFINE ? .decodeBlockAcRefine(block, ref presence[0], table, band, bit) : .decodeBlockAcFirst(block, ref presence[0], table)
                    if not decoded
                    {
                        fail InvalidFormatError{"decode error"}
                    }
                }

                .restartsLeft -= count
                columns       -= count
                block         += 64 * count
                presence      += count
            }

            row         += stride
            presenceRow += coefficients.blockNumX
        }
    }

    mtd decodeDcScan!{Refine: bool}() fail
    {
        var blockMcutX: [MaxComponents] s32
        var blockMcutY: [MaxComponents] s32

        for mcuRow in .mcusPerCol
        {
            try checkDecodeCancellation()
            .beginScanRow(mcuRow)
            defer .endScanRow(mcuRow)
            Memory.clear(blockMcutX, #sizeof(blockMcutX))
            for .mcusPerRow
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
                    #static if Refine
                    {
                        .decodeBlockDcRefine(componentId, blkX, blkY)
                    }
                    else
                    {
                        .decodeBlockDcFirst(componentId, blkX, blkY)
                        if .sequentialFlag
                        {
                            try .decodeSequentialAc(componentId, blkX, blkY)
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

    // Decodes the entropy-coded data of the current scan.
    mtd decodeProgressiveScan() fail
    {
        if .arithmeticFlag
        {
            try .decodeArithmeticScan()
            return
        }

        let refinementScan = .successiveHigh != 0
        if .spectralStart == 0
        {
            if refinementScan
            {
                try .decodeDcScan!{true}()
            }
            else
            {
                try .decodeDcScan!{false}()
            }
        }
        else if refinementScan
        {
            try .decodeAcScan!{true}()
        }
        else
        {
            try .decodeAcScan!{false}()
        }
    }

    mtd initProgressive() fail
    {
        for i in .compsInFrame
        {
            try checkDecodeCancellation()
            .coefficients[i] = coeffBufOpen(.maxMcusPerRow * .compSampH[i], .maxMcusPerCol * .compSampV[i])
        }

        try .decodeProgressiveScans()
        if .lastMarkerSynthetic
        {
            fail InvalidFormatError{"JPEG data ends before the end-of-image marker"}
        }

        // The masks have no further use once every scan has been decoded.
        for ref component in .coefficients
        {
            component.nonzeroAc.free()
        }

        // Rendering reads every component, even one that no scan mentions.
        for i in .compsInFrame where .quant[.compQuant[i]].isEmpty()
        {
            fail InvalidFormatError{"undefined quant table"}
        }

        // Match the transposed coefficient layout so dequantization can multiply a vector of
        // coefficients at a time.
        for ref table in .quant where not table.isEmpty()
        {
            var weights: [64] s16
            for i in 64
            {
                weights[ZigzagToTransposed[i]] = table[i]
            }

            Memory.copy(table.storage(), ref weights[0], #sizeof(weights))
        }

        .compsInScan = .compsInFrame
        for i in .compsInFrame
        {
            .compList[i] = i
        }

        .calcMcuBlockOrder()
    }
}
