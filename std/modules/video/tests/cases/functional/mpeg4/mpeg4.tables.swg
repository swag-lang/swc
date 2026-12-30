#global #[Swag.StrictSafety]

#global private

using Core

// Walks one code through its decoding tree and returns the entry it reaches, or minus one.
func mpeg4WalkTree(tree: [..] const s16, length: u32, code: u32)->s32
{
    var node = 0_s32
    for index in length
    {
        let bit  = (code >> (length - 1 - index)) & 1
        let slot = cast(u64, (node * 2)) + cast(u64, bit)
        if slot >= tree.count
        {
            return -1
        }

        let next = tree[slot]
        if not next
        {
            return -1
        }

        if next < 0
        {
            // A leaf before the last bit would mean the code passes through another code.
            if index != length - 1
            {
                return -1
            }

            return cast(s32, (-next - 1))
        }

        node = cast(s32, next)
    }

    return -1
}

// Requires the decoding tree of one table to hold exactly the codes the normative arrays state.
//
// The tables are written twice on purpose: `Len`/`Cod` is the standard's own form, and `Tree` is
// what the decoder walks. This is what keeps the second from drifting from the first.
func mpeg4AssertTable(name: string, lengths: [..] const u8, codes: [..] const u16, tree: [..] const s16)
{
    Swag.require(lengths.count == codes.count)

    var kraft = 0.0_f64
    for entry in lengths.count
    {
        let length = cast(u32, lengths[entry])
        Swag.require(length > 0 and length <= 24)
        Swag.require(cast(u32, codes[entry]) < (1_u32 << length))
        kraft += Math.pow(0.5_f64, cast(f64, length))

        let reached = mpeg4WalkTree(tree, length, cast(u32, codes[entry]))
        if reached != cast(s32, entry)
        {
            Swag.print("mpeg4 table ", name, ": entry ", entry, " decodes to ", reached, "\n")
        }

        Swag.require(reached == cast(s32, entry))
    }

    // These codes are not complete: the format leaves bit patterns undefined, and a decoder that
    // meets one has met a corrupt stream. What must hold is that none of them overlaps.
    Swag.require(kraft <= 1.0_f64 + 1e-9)

    for slot in tree.count
    {
        let value = tree[slot]
        if value > 0
        {
            Swag.require(cast(u64, value) * 2 + 1 < tree.count and cast(u64, value) * 2 > slot)
        }
        else if value < 0
        {
            Swag.require(cast(u64, (-value - 1)) < lengths.count)
        }
    }
}

// Every variable length code table of Annex B.
#test
{
    mpeg4AssertTable("mcbpc I", Mpeg4.McbpcILen, Mpeg4.McbpcICod, Mpeg4.McbpcITree)
    mpeg4AssertTable("mcbpc P", Mpeg4.McbpcPLen, Mpeg4.McbpcPCod, Mpeg4.McbpcPTree)
    mpeg4AssertTable("cbpy", Mpeg4.CbpyLen, Mpeg4.CbpyCod, Mpeg4.CbpyTree)
    mpeg4AssertTable("mvd", Mpeg4.MvdLen, Mpeg4.MvdCod, Mpeg4.MvdTree)
    mpeg4AssertTable("dc luma", Mpeg4.DcLumaLen, Mpeg4.DcLumaCod, Mpeg4.DcLumaTree)
    mpeg4AssertTable("dc chroma", Mpeg4.DcChromaLen, Mpeg4.DcChromaCod, Mpeg4.DcChromaTree)
    mpeg4AssertTable("tcoef intra", Mpeg4.TcoefIntraLen, Mpeg4.TcoefIntraCod, Mpeg4.TcoefIntraTree)
    mpeg4AssertTable("tcoef inter", Mpeg4.TcoefInterLen, Mpeg4.TcoefInterCod, Mpeg4.TcoefInterTree)
}

// The escape event shares the code space of both coefficient tables, so it must not be in either
// tree and its own code must not be a prefix of anything that is.
#test
{
    Swag.require(mpeg4WalkTree(Mpeg4.TcoefIntraTree, Mpeg4.TcoefEscapeLen, Mpeg4.TcoefEscapeCod) < 0)
    Swag.require(mpeg4WalkTree(Mpeg4.TcoefInterTree, Mpeg4.TcoefEscapeLen, Mpeg4.TcoefEscapeCod) < 0)

    for table in 2_u32
    {
        let lengths: [..] const u8  = table ? Mpeg4.TcoefInterLen : Mpeg4.TcoefIntraLen
        let codes:   [..] const u16 = table ? Mpeg4.TcoefInterCod : Mpeg4.TcoefIntraCod
        for entry in lengths.count
        {
            let length = cast(u32, lengths[entry])
            if length < Mpeg4.TcoefEscapeLen
            {
                Swag.require((Mpeg4.TcoefEscapeCod >> (Mpeg4.TcoefEscapeLen - length)) != cast(u32, codes[entry]))
            }
            else
            {
                Swag.require((cast(u32, codes[entry]) >> (length - Mpeg4.TcoefEscapeLen)) != Mpeg4.TcoefEscapeCod)
            }
        }
    }
}

// The two lookahead widths and the tree fallback must consume the same normative code and sign.
#test
{
    for table in 2_u32
    {
        let lengths: [..] const u8  = table ? Mpeg4.TcoefInterLen : Mpeg4.TcoefIntraLen
        let codes:   [..] const u16 = table ? Mpeg4.TcoefInterCod : Mpeg4.TcoefIntraCod
        let runs:    [..] const u8  = table ? Mpeg4.TcoefInterRun : Mpeg4.TcoefIntraRun
        let levels:  [..] const u16 = table ? Mpeg4.TcoefInterLevel : Mpeg4.TcoefIntraLevel
        let lasts:   [..] const u8  = table ? Mpeg4.TcoefInterLast : Mpeg4.TcoefIntraLast
        let prefixes = Mpeg4.coefficientPrefixes(table != 0)
        for index in lengths.count
        {
            let length = cast(u32, lengths[index])
            for offset in 8_u32
            {
                for sign in 2_u32
                {
                    var bytes: [4] u8
                    let end  = offset + length + 1
                    let word = ((cast(u32, codes[index]) << 1) | sign) << (32 - end)
                    for byte in 4_u32
                    {
                        bytes[byte] = cast(u8, (word >> (24 - byte * 8)) & 0xFF)
                    }

                    // The second pass only has the bytes that contain the code and sign.
                    for size in [4_u32, (end + 7) / 8]
                    {
                        var reader = Mpeg4.BitReader.create(bytes[until size])
                        reader.bitPos = offset
                        var coefficient: Mpeg4.Coefficient
                        let lookedAhead = Mpeg4.readCoefficientPrefix(ref reader, prefixes, ref coefficient)
                        let window      = length <= 8 ? 16_u32 : 24_u32
                        Swag.require(lookedAhead == (offset + window <= size * 8))
                        if not lookedAhead
                        {
                            Swag.require(expect Mpeg4.readCoefficient(ref reader, table != 0, ref coefficient))
                        }

                        Swag.require(reader.bitPos == end)
                        Swag.require(coefficient.run == runs[index] and coefficient.last == (lasts[index] != 0))
                        let magnitude = cast(s32, levels[index])
                        Swag.require(coefficient.level == (sign ? -magnitude : magnitude))
                    }
                }
            }
        }
    }
}

// Appends the low `count` bits of `value` to a bit string.
func mpeg4PutBits(bytes: [..] u8, position: *u64, value: u32, count: u32)
{
    for bit in count
    {
        if (value >> (count - 1 - bit)) & 1
        {
            bytes[(deref position) >> 3] |= cast(u8, 0x80 >> cast(u32, (deref position) & 7))
        }

        deref position += 1
    }
}

// The block reader must give every escape the event clause 7.4.1.3 states, at every bit offset,
// both where its window holds the escape whole and at the end of a payload, where the general
// readers take over.
#test
{
    func check(inter: bool, bytes: [..] const u8, offset, end: u64, run: u32, level: s32, closes: bool)
    {
        var scan: [64] u8
        for index in 64_u64
        {
            scan[index] = cast(u8, index)
        }

        // The whole buffer leaves the window room; the shorter one stops at the last code.
        for size in [bytes.count, (end + 7) / 8]
        {
            var levels: [64] s32
            var reader = Mpeg4.BitReader.create(bytes[until size])
            reader.bitPos = offset
            expect Mpeg4.readCoefficients(ref reader, inter, scan, 0, levels[0 until 64], 1, 0)
            Swag.require(reader.bitPos == end)
            for index in 64_u64
            {
                var expected = 0_s32
                if index == cast(u64, run)
                {
                    expected = level
                }
                else if not closes and index == cast(u64, run) + 1
                {
                    expected = 1
                }

                Swag.require(levels[index] == expected)
            }
        }
    }

    // What follows an event that does not close the block: a spelled-out level of one that does.
    func close(bytes: [..] u8, position: *u64, closes: bool)
    {
        if not closes
        {
            mpeg4PutBits(bytes, position, (Mpeg4.TcoefEscapeCod << 2) | 3, 9)
            mpeg4PutBits(bytes, position, (1 << 20) | (1 << 13) | (1 << 1) | 1, 21)
        }
    }

    for table in 2_u32
    {
        let inter = table != 0
        let lengths: [..] const u8  = table ? Mpeg4.TcoefInterLen : Mpeg4.TcoefIntraLen
        let codes:   [..] const u16 = table ? Mpeg4.TcoefInterCod : Mpeg4.TcoefIntraCod
        let runs:    [..] const u8  = table ? Mpeg4.TcoefInterRun : Mpeg4.TcoefIntraRun
        let levels:  [..] const u16 = table ? Mpeg4.TcoefInterLevel : Mpeg4.TcoefIntraLevel
        let lasts:   [..] const u8  = table ? Mpeg4.TcoefInterLast : Mpeg4.TcoefIntraLast
        for offset in 8_u64
        {
            // The two forms that widen a table event.
            for index in lengths.count
            {
                for form in 2_u32
                {
                    for sign in 2_u32
                    {
                        var bytes: [32] u8
                        var position = offset
                        mpeg4PutBits(bytes[until bytes.count], ref position, Mpeg4.TcoefEscapeCod, Mpeg4.TcoefEscapeLen)
                        mpeg4PutBits(bytes[until bytes.count], ref position, form ? 2 : 0, form + 1)
                        mpeg4PutBits(bytes[until bytes.count], ref position, (cast(u32, codes[index]) << 1) | sign, cast(u32, lengths[index]) + 1)

                        let last      = cast(u32, lasts[index])
                        var run       = cast(u32, runs[index])
                        var magnitude = cast(u32, levels[index])
                        if form
                        {
                            run += Mpeg4.runMax(inter, last, magnitude) + 1
                        }
                        else
                        {
                            magnitude += Mpeg4.levelMax(inter, last, run)
                        }

                        // A widened run may point past the block, which no block can state.
                        if run > (last ? 63_u32 : 62_u32)
                        {
                            continue
                        }

                        close(bytes[until bytes.count], ref position, last != 0)
                        check(inter, bytes[until bytes.count], offset, position, run, sign ? -cast(s32, magnitude) : cast(s32, magnitude), last != 0)
                    }
                }
            }

            // The form that spells the event out.
            for last in 2_u32
            {
                for run in [0_u32, 1, 31, 62]
                {
                    for level in [-2048_s32, -2047, -1, 1, 255, 2047]
                    {
                        var bytes: [32] u8
                        var position = offset
                        mpeg4PutBits(bytes[until bytes.count], ref position, (Mpeg4.TcoefEscapeCod << 2) | 3, 9)
                        mpeg4PutBits(bytes[until bytes.count],
                                     ref position,
                                     (last << 20) |
                                     (run << 14) |
                                     (1 << 13) |
                                     ((cast #bit(u32, level) & 4095) << 1) |
                                     1,
                                     21)
                        close(bytes[until bytes.count], ref position, last != 0)
                        check(inter, bytes[until bytes.count], offset, position, run, level, last != 0)
                    }
                }
            }
        }
    }
}

// Each coefficient table names 102 distinct events, and no two share a run, a level, and a last.
#test
{
    Swag.require(Mpeg4.TcoefIntraLen.count == 102 and Mpeg4.TcoefInterLen.count == 102)
    for table in 2_u32
    {
        let last:  [..] const u8  = table ? Mpeg4.TcoefInterLast : Mpeg4.TcoefIntraLast
        let run:   [..] const u8  = table ? Mpeg4.TcoefInterRun : Mpeg4.TcoefIntraRun
        let level: [..] const u16 = table ? Mpeg4.TcoefInterLevel : Mpeg4.TcoefIntraLevel
        for a in 102_u64
        {
            Swag.require(last[a] <= 1 and run[a] < 64 and level[a] > 0)
            for b in a + 1 until 102_u64
            {
                Swag.require(last[a] != last[b] or run[a] != run[b] or level[a] != level[b])
            }
        }
    }
}

// The motion vector table covers minus thirty-two to thirty-two in half samples, with no hole.
#test
{
    Swag.require(Mpeg4.MvdDelta.count == 65)
    var seen: [65] bool
    for index in 65_u64
    {
        seen[index] = false
    }

    for index in Mpeg4.MvdDelta.count
    {
        let delta = Mpeg4.MvdDelta[index]
        Swag.require(delta >= -32 and delta <= 32)
        Swag.require(not seen[cast(u64, (delta + 32))])
        seen[cast(u64, (delta + 32))] = true
    }
}

// Each scan order visits every position of an eight by eight block exactly once.
#test
{
    for order in 3_u32
    {
        let scan: [..] const u8 = order == 0 ? Mpeg4.ScanZigzag
                                  : (order == 1 ? Mpeg4.ScanAlternateHorizontal : Mpeg4.ScanAlternateVertical)
        Swag.require(scan.count == 64)
        var seen: [64] bool
        for index in 64_u64
        {
            seen[index] = false
        }

        for index in 64_u64
        {
            Swag.require(scan[index] < 64)
            Swag.require(not seen[cast(u64, scan[index])])
            seen[cast(u64, scan[index])] = true
        }
    }

    // The zigzag begins the way every discrete cosine format's does.
    Swag.require(Mpeg4.ScanZigzag[0] == 0 and Mpeg4.ScanZigzag[1] == 1 and Mpeg4.ScanZigzag[2] == 8)
}

// The default quantiser weights are the ones clause 6.3.3 prints.
#test
{
    Swag.require(Mpeg4.DefaultIntraMatrix.count == 64 and Mpeg4.DefaultInterMatrix.count == 64)
    Swag.require(Mpeg4.DefaultIntraMatrix[0] == 8 and Mpeg4.DefaultIntraMatrix[63] == 45)
    Swag.require(Mpeg4.DefaultInterMatrix[0] == 16 and Mpeg4.DefaultInterMatrix[63] == 33)
    for index in 64_u64
    {
        Swag.require(Mpeg4.DefaultIntraMatrix[index] > 0)
        Swag.require(Mpeg4.DefaultInterMatrix[index] > 0)
    }
}

// The escape limits are not separate data.
//
// The standard prints them as Tables B.19 to B.22, but each is the largest level, or the largest
// run, the coefficient table itself holds for that key. Reproducing all four tabulations from the
// two coefficient tables is what says the coefficient tables are right: a wrong entry would move
// one of these maxima and no longer agree with what the standard printed.
#test
{
    // Table B.19: the intra levels, by run, for a coefficient that does not end its block.
    const IntraLevelMax: [15] u32 = [27, 10, 5, 4, 3, 3, 3, 3, 2, 2, 1, 1, 1, 1, 1]
    for run in 15_u32
    {
        Swag.require(Mpeg4.levelMax(false, 0, run) == IntraLevelMax[cast(u64, run)])
    }

    // Table B.20: the same for an inter block, which codes longer runs and smaller levels.
    const InterLevelMax: [3] u32 = [12, 6, 4]
    for run in 3_u32
    {
        Swag.require(Mpeg4.levelMax(true, 0, run) == InterLevelMax[cast(u64, run)])
    }

    // Table B.21 and B.22: the runs, by level.
    Swag.require(Mpeg4.runMax(false, 0, 1) == 14)
    Swag.require(Mpeg4.runMax(true, 0, 1) == 26)
    Swag.require(Mpeg4.runMax(true, 1, 1) == 40)

    // A key the table does not hold has no maximum, and the decoder must not widen against one.
    Swag.require(Mpeg4.levelMax(false, 0, 40) == 0)
    Swag.require(Mpeg4.levelMax(true, 1, 63) == 0)
}

// A prefix table must answer every bit pattern as its tree does, at every bit alignment, and
// leave the reader at the same position.
#test
{
    func check(prefixes: [..] const u16, tree: [..] const s16)
    {
        var bytes: [5] u8
        bytes[3] = 0xA5
        bytes[4] = 0x5A
        for pattern in 0x1_0000_u32
        {
            bytes[1] = cast(u8, pattern >> 8)
            bytes[2] = cast(u8, pattern & 255)
            for offset in 8_u64 to 16_u64
            {
                var walked = Mpeg4.BitReader.create(bytes[until bytes.count])
                walked.bitPos = offset
                var looked = walked
                Swag.require(looked.decodePrefixed(prefixes, tree) == walked.decode(tree))
                Swag.require(looked.bitPos == walked.bitPos)
            }
        }
    }

    check(Mpeg4.McbpcIPrefixes, Mpeg4.McbpcITree)
    check(Mpeg4.McbpcPPrefixes, Mpeg4.McbpcPTree)
    check(Mpeg4.CbpyPrefixes, Mpeg4.CbpyTree)
    check(Mpeg4.MvdPrefixes, Mpeg4.MvdTree)
    check(Mpeg4.DcLumaPrefixes, Mpeg4.DcLumaTree)
    check(Mpeg4.DcChromaPrefixes, Mpeg4.DcChromaTree)
}

// A paired scan visits the positions of its scan, each where a paired block keeps it, and no two
// of them share a place.
#test
{
    func check(scan, pairedScan: [..] const u8)
    {
        var seen: [64] bool
        for index in 64_u64
        {
            let position = cast(u64, scan[index])
            let paired   = cast(u64, pairedScan[index])
            Swag.require(paired == Mpeg4.pairedPosition(position & 7, position / 8))
            Swag.require(not seen[paired])
            seen[paired] = true
        }
    }

    check(Mpeg4.ScanZigzag, Mpeg4.ScanZigzagPaired)
    check(Mpeg4.ScanAlternateHorizontal, Mpeg4.ScanAlternateHorizontalPaired)
    check(Mpeg4.ScanAlternateVertical, Mpeg4.ScanAlternateVerticalPaired)
}
