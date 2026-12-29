//! Format: Joint Photographic Experts Group (JPEG) decoder component.
//! Supported: Sequential and progressive frames coded with the arithmetic coder of ITU-T T.81 annex D.
//! Role: This file decodes the scans of an arithmetic-coded image into its coefficients.
//
#global namespace Jpg
#global #[Swag.StrictSafety]

using Swag, Core, Core.Errors

private
{
    const TableCount = MaxHuffTables / 2

    // The statistics areas of tables F.4 and F.5, with their first bins for large magnitudes.
    const DcBins            = 64
    const AcBins            = 256
    const DcMagnitudeBin    = 20
    const AcLowMagnitudeBin = 189
    const AcMagnitudeBin    = 217
    const BitPatternOffset  = 14
    const MaxMagnitude      = 0x8000

    // The state whose estimate stays at one half.
    const FixedState = 113_u8

    // Table D.3. Each entry holds the size of the less probable interval, the state that follows the
    // more probable symbol, then the state that follows the other one. The high bit of the last
    // byte exchanges the symbols.
    const States: [114] u32 = [
        0x5A1D0181_u32, 0x2586020E, 0x11140310, 0x080B0412, 0x03D80514, 0x01DA0617, 0x00E50719, 0x006F081C,
        0x0036091E, 0x001A0A21, 0x000D0B23, 0x00060C09, 0x00030D0A, 0x00010D0C, 0x5A7F0F8F, 0x3F251024,
        0x2CF21126, 0x207C1227, 0x17B91328, 0x1182142A, 0x0CEF152B, 0x09A1162D, 0x072F172E, 0x055C1830,
        0x04061931, 0x03031A33, 0x02401B34, 0x01B11C36, 0x01441D38, 0x00F51E39, 0x00B71F3B, 0x008A203C,
        0x0068213E, 0x004E223F, 0x003B2320, 0x002C0921, 0x5AE125A5, 0x484C2640, 0x3A0D2741, 0x2EF12843,
        0x261F2944, 0x1F332A45, 0x19A82B46, 0x15182C48, 0x11772D49, 0x0E742E4A, 0x0BFB2F4B, 0x09F8304D,
        0x0861314E, 0x0706324F, 0x05CD3330, 0x04DE3432, 0x040F3532, 0x03633633, 0x02D43734, 0x025C3835,
        0x01F83936, 0x01A43A37, 0x01603B38, 0x01253C39, 0x00F63D3A, 0x00CB3E3B, 0x00AB3F3D, 0x008F203D,
        0x5B1241C1, 0x4D044250, 0x412C4351, 0x37D84452, 0x2FE84553, 0x293C4654, 0x23794756, 0x1EDF4857,
        0x1AA94957, 0x174E4A48, 0x14244B48, 0x119C4C4A, 0x0F6B4D4A, 0x0D514E4B, 0x0BB64F4D, 0x0A40304D,
        0x583251D0, 0x4D1C5258, 0x438E5359, 0x3BDD545A, 0x34EE555B, 0x2EAE565C, 0x299A575D, 0x25164756,
        0x557059D8, 0x4CA95A5F, 0x44D95B60, 0x3E225C61, 0x38245D63, 0x32B45E63, 0x2E17565D, 0x56A860DF,
        0x4F466165, 0x47E56266, 0x41CF6367, 0x3C3D6468, 0x375E5D63, 0x52316669, 0x4C0F676A, 0x4639686B,
        0x415E6367, 0x56276AE9, 0x50E76B6C, 0x4B85676D, 0x55976D6E, 0x504F6B6F, 0x5A106FEE, 0x55226D70,
        0x59EB6FF0, 0x5A1D7171]

    // One arithmetic-coded segment and the statistics that its decisions update.
    struct ArithmeticReader
    {
        #[Swag.View]
        bytes:    [..] const u8
        offset:   u64     // The next byte, or the marker that ends the segment.
        code:     u64     // The position inside the interval, followed by `bits` bits read in advance.
        range:    u32     // The size of the interval, with sixteen bits of precision.
        bits:     s32
        dcStats:  [TableCount][DcBins] u8
        acStats:  [TableCount][AcBins] u8
        contexts: [MaxComponents] u64     // The DC statistics that the previous difference selects.
        fixedBin: u8 = FixedState
    }
}

// The conditioning of the statistics, which a DAC marker can change.
internal struct ArithmeticConditioning
{
    dcLower: [TableCount] u8 = [0, 0, 0, 0]
    dcUpper: [TableCount] u8 = [1, 1, 1, 1]
    acSplit: [TableCount] u8 = [5, 5, 5, 5]
}

private impl ArithmeticReader
{
    // Starts a segment. The statistics never survive a restart marker.
    mtd start(offset: u64)
    {
        .offset = offset
        .code   = 0
        .bits   = -16
        .range  = 0x10000
        .refill()
        for table in TableCount
        {
            Slice.clear(.dcStats[table])
            Slice.clear(.acStats[table])
        }

        .contexts = [0, 0, 0, 0]
    }

    // An encoder drops the zero bytes that end a segment, so the reader supplies them.
    #[Swag.NoInline]
    mtd refill()
    {
        while .bits <= 32
        {
            var value: u8
            if .offset < .bytes.count
            {
                value = .bytes[.offset]
                if value != 0xFF
                {
                    .offset += 1
                }
                else
                {
                    var next = .offset + 1
                    while next < .bytes.count and .bytes[next] == 0xFF
                    {
                        next += 1
                    }

                    if next < .bytes.count and .bytes[next] == 0
                    {
                        .offset = next + 1
                    }
                    else
                    {
                        value = 0
                    }
                }
            }

            .code = (.code << 8) | value
            .bits += 8
        }
    }

    // Decodes one decision and updates the statistics that estimated it.
    #[Swag.Inline]
    mtd decide(bin: *u8)->bool
    {
        let state = deref bin
        let entry = States[state & 127]
        let size  = entry >> 16
        .range -= size
        let limit = cast(u64, .range) << .bits
        if .code < limit and .range >= 0x8000
        {
            return state >= 128
        }

        return .exchange(bin, state, entry, limit)
    }

    #[Swag.NoInline]
    mtd exchange(bin: *u8, state: u8, entry: u32, limit: u64)->bool
    {
        let size     = entry >> 16
        var symbol   = state >= 128
        var probable = .range >= size
        if .code >= limit
        {
            .code    -= limit
            .range   = size
            probable = not probable
        }

        if probable
        {
            deref bin = (state & 128) | cast(u8, (entry >> 8) & 127)
        }
        else
        {
            deref bin = (state & 128) ^ cast(u8, entry & 255)
            symbol    = not symbol
        }

        let shift = cast(s32, Swag.leadingZeros(.range)) - 16
        if .bits < shift
        {
            .refill()
        }

        .bits  -= shift
        .range <<= shift
        return symbol
    }

    // Decodes the rest of a magnitude whose category continues at `bin`, minus one.
    mtd magnitude(bins: [..] u8, bin: u64, first: s32)->s32 fail
    {
        var category = bin
        var high     = first
        while .decide(ref bins[category])
        {
            high <<= 1
            if high == MaxMagnitude
            {
                fail InvalidFormatError{"JPEG arithmetic magnitude is out of range"}
            }

            category += 1
        }

        return .pattern(ref bins[category + BitPatternOffset], high)
    }

    // Decodes the bits below the high bit of a magnitude.
    #[Swag.Inline]
    mtd pattern(bin: *u8, high: s32)->s32
    {
        var value = high
        var bit   = high >> 1
        while bit
        {
            if .decide(bin)
            {
                value |= bit
            }

            bit >>= 1
        }

        return value
    }

    // Decodes the difference of a DC coefficient from the previous one of its component.
    mtd dcDifference(component: u32, table: u64, conditioning: *const ArithmeticConditioning)->s32 fail
    {
        let bins = .dcStats[table][0 to]
        let bin  = .contexts[component]
        if not .decide(ref bins[bin])
        {
            .contexts[component] = 0
            return 0
        }

        let negative = .decide(ref bins[bin + 1])
        var value: s32
        if .decide(ref bins[bin + (negative ? 3 : 2)])
        {
            value = try .magnitude(bins, DcMagnitudeBin, 1)
        }

        // The context depends on the high bit of the magnitude.
        let high    = value ? cast(s32, 0x8000_0000_u32 >> Swag.leadingZeros(cast(u32, value))) : 0
        let context = high < (1 << conditioning.dcLower[table]) >> 1 ? 0_u64 : high > (1 << conditioning.dcUpper[table]) >> 1 ? 12 : 4
        .contexts[component] = context + (context and negative ? 4 : 0)
        return negative ? -value - 1 : value + 1
    }

    // Decodes the coefficients of a band that has no value yet.
    mtd acFirst(values: [..] s16, present: *u64, table: u64, split, first, last, shift: s32) fail
    {
        let bins = .acStats[table][0 to]
        var mask = deref present
        for var k = first; k <= last; k += 1
        {
            var bin = cast(u64, 3 * (k - 1))
            if .decide(ref bins[bin])
            {
                break
            }

            while not .decide(ref bins[bin + 1])
            {
                bin += 3
                k   += 1
                if k > last
                {
                    fail InvalidFormatError{"JPEG arithmetic coefficients go past the end of their band"}
                }
            }

            let negative = .decide(ref .fixedBin)
            var value: s32
            if .decide(ref bins[bin + 2])
            {
                value = 1
                if .decide(ref bins[bin + 2])
                {
                    value = try .magnitude(bins, k <= split ? AcLowMagnitudeBin : AcMagnitudeBin, 2)
                }
            }

            values[ZigzagToTransposed[k]] = cast #wrap(s16, (negative ? -value - 1 : value + 1) << shift)
            mask |= 1_u64 << k
        }

        deref present = mask
    }

    // Decodes one more bit of the coefficients of a band.
    mtd acRefine(values: [..] s16, present: *u64, table: u64, first, last: s32, bit: s16) fail
    {
        let bins = .acStats[table][0 to]
        let mask = deref present
        let end  = mask ? 63 - cast(s32, Swag.leadingZeros(mask)) : 0     // The last coefficient of the earlier scans.
        for var k = first; k <= last; k += 1
        {
            var bin = cast(u64, 3 * (k - 1))
            if k > end and .decide(ref bins[bin])
            {
                break
            }

            for
            {
                let value = ref values[ZigzagToTransposed[k]]
                if mask & (1_u64 << k)
                {
                    if .decide(ref bins[bin + 2])
                    {
                        deref value += #wrap deref value < 0 ? -bit : bit
                    }

                    break
                }

                if .decide(ref bins[bin + 1])
                {
                    deref value   = .decide(ref .fixedBin) ? -bit : bit
                    deref present |= 1_u64 << k
                    break
                }

                bin += 3
                k   += 1
                if k > last
                {
                    fail InvalidFormatError{"JPEG arithmetic coefficients go past the end of their band"}
                }
            }
        }
    }
}

impl Decoder
{
    mtd readDacMarker() fail
    {
        let left = .getBits1(16)
        if left < 2 or left & 1
        {
            fail InvalidFormatError{"JPEG arithmetic conditioning segment has an invalid length"}
        }

        for _ in (left - 2) / 2
        {
            let kind  = .getBits1(4)
            let table = .getBits1(4)
            let value = cast(u8, .getBits1(8))
            if kind > 1 or table >= TableCount
            {
                fail InvalidFormatError{"JPEG arithmetic conditioning selects an invalid table"}
            }

            with .conditioning
            {
                if kind
                {
                    .acSplit[table] = value
                    if value < 1 or value > 63
                    {
                        fail InvalidFormatError{"JPEG arithmetic conditioning has an invalid coefficient limit"}
                    }
                }
                else
                {
                    .dcLower[table] = value & 15
                    .dcUpper[table] = value >> 4
                    if .dcLower[table] > .dcUpper[table]
                    {
                        fail InvalidFormatError{"JPEG arithmetic conditioning has inverted bounds"}
                    }
                }
            }
        }
    }

    // Moves the reader past the expected restart marker and starts the next segment.
    private mtd restartArithmetic(reader: *ArithmeticReader) fail
    {
        let marker = markerOffset(reader.bytes, reader.offset)
        if marker >= reader.bytes.count or reader.bytes[marker] != cast(u32, Marker.M_RST0) + cast(u32, .nextRestartNum)
        {
            fail InvalidFormatError{"bad restart marker"}
        }

        .nextRestartNum = (.nextRestartNum + 1) & 7
        .restartsLeft   = .restartInterval
        reader.start(marker + 1)
        .lastDcVal = [0, 0, 0, 0]
    }

    private mtd decodeArithmeticBlock(reader: *ArithmeticReader, plane: *const ScanPlane, component: u32, column, row: s32) fail
    {
        let block  = cast(u64, row) * plane.width + cast(u64, column)
        let values = plane.values[block * 64 until block * 64 + 64]
        if .spectralStart == 0
        {
            if .successiveHigh
            {
                if reader.decide(ref reader.fixedBin)
                {
                    values[0] |= 1_s16 << .successiveLow
                }
            }
            else
            {
                let difference = try reader.dcDifference(component, cast(u64, .compDcTab[component]), ref .conditioning)
                .lastDcVal[component] = cast #wrap(s16, .lastDcVal[component] + difference)
                values[0] = cast #wrap(s16, .lastDcVal[component] << .successiveLow)
            }
        }

        if .spectralEnd
        {
            let first   = Math.max(.spectralStart, 1)
            let present = ref plane.nonzeroAc[block]
            let table   = cast(u64, .compAcTab[component]) - TableCount
            if .successiveHigh
            {
                try reader.acRefine(values, present, table, first, .spectralEnd, 1_s16 << .successiveLow)
            }
            else
            {
                try reader.acFirst(values, present, table, .conditioning.acSplit[table], first, .spectralEnd, .successiveLow)
            }
        }
    }

    // Decodes the current scan. A sequential scan holds the whole band of its components.
    mtd decodeArithmeticScan(planes: [..] const ScanPlane, queue: maybe *const ScanQueue) fail
    {
        var reader = ArithmeticReader{bytes: .stream}
        reader.start(cast(u64, .entropyStart))
        for mcuRow in .mcusPerCol
        {
            try checkDecodeCancellation()
            .beginScanRow(queue, mcuRow)
            defer .endScanRow(queue, mcuRow)
            for mcu in .mcusPerRow
            {
                if .restartInterval
                {
                    if .restartsLeft == 0
                    {
                        try .restartArithmetic(ref reader)
                    }

                    .restartsLeft -= 1
                }

                if .compsInScan == 1
                {
                    try .decodeArithmeticBlock(ref reader, ref planes[.compList[0]], .compList[0], mcu, mcuRow)
                    continue
                }

                for index in .compsInScan
                {
                    let component = .compList[index]
                    let across    = .compSampH[component]
                    let down      = .compSampV[component]
                    for y in down
                    {
                        for x in across
                        {
                            try .decodeArithmeticBlock(ref reader, ref planes[component], component, mcu * across + x, mcuRow * down + y)
                        }
                    }
                }
            }
        }

        // The search for the marker that follows starts from the last byte of the scan.
        .entropyStart = cast(s32, reader.offset)
    }
}
