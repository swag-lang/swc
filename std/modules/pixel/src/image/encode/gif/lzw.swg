//! Format: Graphics Interchange Format (GIF89a) encoder component.
//! Supported: One indexed frame with generated palette, LZW compression, and binary transparency.
//! Not supported: Interlaced output and partial alpha; animations are written by [[Gif.AnimationWriter]].
//! Role: This file owns GIF LZW dictionary encoding.
//
#global #[Swag.StrictSafety]
#global namespace Gif

using Swag, Core, Core.Errors

private
{
    struct BitWriter
    {
        bytes:    Array!{u8}     // Room for the output, which has its final size once flushed.
        used:     u64            // Bytes already written.
        curBits:  u64
        bitCount: u32
    }

    enum LzwTableMode
    {
        Hash
        FirstTransition
        LiteralPairs
        SmallPalette
    }

    struct LzwEncoder
    {
        bits:        BitWriter
        minCodeSize: u8
        codeSize:    u8
        clearCode:   u16
        endCode:     u16
    }
}

impl BitWriter
{
    #[Inline]
    mtd write(code: u16, codeSize: u8)
    {
        .curBits  |= cast(u64, code) << .bitCount
        .bitCount += codeSize

        if .bitCount >= 32
        {
            if .used + 4 > .bytes.count
            {
                .bytes.resizeUninitialized(Math.max(.bytes.count * 2, 64_u64))
            }

            Slice.storeAt(.bytes.toSlice(), .used, cast #wrap(u32, .curBits))
            .used     += 4
            .curBits  >>= 32
            .bitCount -= 32
        }
    }

    // Reserve for one dictionary interval, including its clear and end codes and the final word store.
    mtd reserveCodes(count: u64)
    {
        let end = .used + (Math.min(count, 4096_u64) + 4) * 3 / 2 + 4
        if end > .bytes.count
        {
            .bytes.resizeUninitialized(Math.max(.bytes.count * 2, end))
        }
    }

    // Complete bytes advance the output. The next store replaces any bytes beyond that position.
    #[Inline]
    mtd writeReserved(code: u16, codeSize: u8)
    {
        .curBits  |= cast(u64, code) << .bitCount
        .bitCount += codeSize
        let count = .bitCount >> 3
        Slice.storeAt(.bytes.toSlice(), .used, cast #wrap(u32, .curBits))
        .used     += count
        .curBits  >>= count * 8
        .bitCount &= 7
    }

    #[Inline]
    mtd writeStreamCode!{ReservedOutput: bool}(code: u16, codeSize: u8)
    {
        #static if ReservedOutput
        {
            .writeReserved(code, codeSize)
        }
        else
        {
            .write(code, codeSize)
        }
    }

    mtd flush()
    {
        let count = (.bitCount + 7) >> 3
        .bytes.resizeUninitialized(.used + count)
        for i in count
        {
            .bytes[.used + i] = cast #wrap(u8, .curBits >> (i * 8))
        }

        .used += count

        .curBits  = 0
        .bitCount = 0
    }
}

impl LzwEncoder
{
    mtd resetDictionary()
    {
        .codeSize  = .minCodeSize + 1
        .clearCode = cast(u16, (1 << .minCodeSize))
        .endCode   = .clearCode + 1
    }

    mtd init(minCodeSize: u8)
    {
        .minCodeSize = minCodeSize
        .resetDictionary()
    }

    #[Inline]
    mtd growCodeSize(nextCode: u32)
    {
        if nextCode > (1_u32 << .codeSize) and .codeSize < 12
        {
            .codeSize += 1
        }
    }

    mtd writeCode(code: u16)
    {
        .bits.write(code, .codeSize)

        if code == .clearCode
        {
            .resetDictionary()
            return
        }
    }
}

impl Encoder
{
    // Largest code of the GIF dictionary, whose codes are at most 12 bits wide.
    const MaxLzwCode = 4095_u32

    // When all pixels have the same index, successive dictionary entries describe runs
    // of lengths two, three, and so on. Emit those codes without looking up each pixel.
    func lzwCompressRepeat(index: u8, count: u64, minCodeSize: u8)->Array!{u8}
    {
        var enc: LzwEncoder
        enc.init(minCodeSize)
        enc.writeCode(enc.clearCode)

        let firstCode = cast(u32, enc.endCode) + 1
        var nextCode  = firstCode
        var remaining = count
        var runLength = 1_u32
        while remaining > runLength
        {
            let prefix = runLength == 1 ? cast(u16, index) : cast(u16, firstCode + runLength - 2)
            enc.writeCode(prefix)
            remaining -= runLength
            if nextCode < MaxLzwCode
            {
                nextCode += 1
                enc.growCodeSize(nextCode)
                runLength += 1
            }
            else
            {
                enc.writeCode(enc.clearCode)
                nextCode  = firstCode
                runLength = 1
            }
        }

        let prefix = remaining == 1 ? cast(u16, index) : cast(u16, firstCode + remaining - 2)
        enc.writeCode(prefix)
        enc.writeCode(enc.endCode)
        enc.bits.flush()
        return enc.bits.bytes
    }

    func lzwCompress(indexes: [..] const u8, minCodeSize: u8, singleIndex: bool)->Array!{u8}
    {
        if singleIndex and indexes.count
        {
            return lzwCompressRepeat(indexes[0], indexes.count, minCodeSize)
        }

        return lzwCompressSelected!{false}(indexes, minCodeSize, [])
    }

    func lzwCompressGray(indexes, literals: [..] const u8)->Array!{u8}
    {
        return lzwCompressSelected!{true}(indexes, 8, literals)
    }

    // Sample a sequence to see whether most indexes have a consistent successor.
    func sampleHasConsistentTransitions(source: [..] const u8)->bool
    {
        var successors: [256] u16
        var different:  u32
        var previous = source[0]
        for i in 1 until 512
        {
            let next     = source[i]
            let expected = cast(u16, next) + 1
            let slot     = ref successors[previous]
            if not deref slot
            {
                deref slot = expected
            }
            else if deref slot != expected
            {
                different += 1
                if different >= 64
                {
                    return false
                }
            }

            previous = next
        }

        return true
    }

    func sampleHasMostlyDistinctPairs(source: [..] const u8)->bool
    {
        var seen:     [1024] u64
        var repeated: u32
        var previous = cast(u32, source[0])
        for i in 1 until 512
        {
            let index = source[i]
            let pair  = previous << 8 | index
            let bit   = 1_u64 << (pair & 63)
            let word  = ref seen[pair >> 6]
            if deref word & bit
            {
                repeated += 1
                if repeated == 32
                {
                    return false
                }
            }
            else
            {
                deref word |= bit
            }

            previous = index
        }

        return true
    }

    func lzwCompressSelected!{RemapLiterals: bool}(indexes: [..] const u8, minCodeSize: u8, literals: [..] const u8)->Array!{u8}
    {
        if indexes.count < 4096
        {
            return lzwCompressStream!{RemapLiterals, LzwTableMode.Hash}(indexes, minCodeSize, literals)
        }

        if sampleHasConsistentTransitions(indexes) and
           sampleHasConsistentTransitions(indexes[indexes.count / 2 to
           ]) and
            sampleHasConsistentTransitions(indexes[indexes.count * 3 / 4 to])
        {
            return lzwCompressStream!{RemapLiterals, LzwTableMode.FirstTransition}(indexes, minCodeSize, literals)
        }

        #static if not RemapLiterals
        {
            // Larger tables need more input to recover their initialization cost.
            if (minCodeSize <= 5 and indexes.count >= 32_768) or
               (minCodeSize == 6 and indexes.count >= 65_536) or
               (minCodeSize == 7 and indexes.count >= 262_144)
            {
                return lzwCompressStream!{false, LzwTableMode.SmallPalette}(indexes, minCodeSize, [])
            }
        }

        if minCodeSize == 8 and
           indexes.count >= 65_536 and
           sampleHasMostlyDistinctPairs(indexes) and
           sampleHasMostlyDistinctPairs(indexes[indexes.count / 2 to
           ]) and
            sampleHasMostlyDistinctPairs(indexes[indexes.count * 3 / 4 to])
        {
            return lzwCompressStream!{RemapLiterals, LzwTableMode.LiteralPairs}(indexes, minCodeSize, literals)
        }

        return lzwCompressStream!{RemapLiterals, LzwTableMode.Hash}(indexes, minCodeSize, literals)
    }

    // Compresses palette indexes into GIF LZW codes.
    //
    // The dictionary maps a known string, as its code, followed by one more index to the code of
    // the longer string. It is reset with a clear code once every 12-bit code is taken.
    func lzwCompressStream!{RemapLiterals: bool, Mode: LzwTableMode}(indexes: [..] const u8, minCodeSize: u8, literals: [..] const u8)->Array!{u8}
    {
        const FirstTransition = Mode == LzwTableMode.FirstTransition
        const DensePairs      = Mode == LzwTableMode.LiteralPairs
        const SmallPalette    = Mode == LzwTableMode.SmallPalette
        const DirectTable     = DensePairs or SmallPalette
        var enc: LzwEncoder
        enc.init(minCodeSize)
        if indexes.count == 0
        {
            enc.writeCode(enc.clearCode)
            enc.writeCode(enc.endCode)
            enc.bits.flush()
            return enc.bits.bytes
        }

        // Pack the (prefix, index) key and its 12-bit code in a single table entry.
        // A zero entry is empty. Each dictionary cycle stays below half capacity.
        let capacity = Math.roundUpToPowerOf2(cast(u32, Math.min(indexes.count, 4096_u64)) * 2)
        let shift    = Math.leadingZeros(capacity - 1)
        var table: Array!{u32}
        #static if not SmallPalette
        {
            table.resize(capacity + (FirstTransition ? MaxLzwCode + 1 : 0))
        }

        let dictionary = table.toSlice()

        // A small palette permits a direct lookup for every prefix. Dense streams use it only
        // when the prefix is a literal. The high four bits distinguish dictionary epochs.
        var directTable: Array!{u16}
        const EpochStep = 0x1000_u16
        var epoch       = EpochStep
        let shiftDirect = SmallPalette ? minCodeSize : 8_u8
        #static if DirectTable
        {
            let prefixes = SmallPalette ? MaxLzwCode + 1 : 256
            directTable.resize(prefixes << shiftDirect)
        }

        var nextCode = cast(u32, enc.endCode) + 1

        #static if DirectTable
        {
            enc.bits.reserveCodes(indexes.count)
        }

        enc.writeCode(enc.clearCode)
        var prefix = cast(u32, indexes[0])
        for i in 1 until indexes.count
        {
            let index  = indexes[i]
            var slot: u32
            var key:  u32
            var search = true
            #static if FirstTransition
            {
                // The first extension of each prefix gets a direct slot. Other extensions
                // still share the compact hash table.
                slot = capacity + prefix
                key  = cast(u32, index) << 12
                let first = dictionary[slot]
                if first
                {
                    if (first & ~MaxLzwCode) == key
                    {
                        prefix = first & MaxLzwCode
                        continue
                    }
                }
                else
                {
                    search = false
                }
            }

            let direct = SmallPalette or (DensePairs and prefix < 256)
            if direct
            {
                slot = prefix << shiftDirect | index
                let entry = directTable[slot]
                if (entry & 0xF000) == epoch
                {
                    prefix = entry & MaxLzwCode
                    continue
                }
            }
            else if search
            {
                key  = (prefix << 8 | index) << 12
                slot = ((key >> 12) * #wrap 0x9E3779B9_u32) >> shift
                var entry = dictionary[slot]
                while entry and (entry & ~MaxLzwCode) != key
                {
                    slot  = (slot + 1) & (capacity - 1)
                    entry = dictionary[slot]
                }

                if entry
                {
                    prefix = entry & MaxLzwCode
                    continue
                }
            }

            enc.bits.writeStreamCode!{DirectTable}(RemapLiterals and prefix < 256 ? cast(u16, literals[prefix]) : cast(u16, prefix), enc.codeSize)
            if nextCode < MaxLzwCode
            {
                if direct
                {
                    directTable[slot] = epoch | cast(u16, nextCode)
                }
                else
                {
                    dictionary[slot] = key | nextCode
                }

                nextCode += 1
                enc.growCodeSize(nextCode)
            }
            else
            {
                enc.writeCode(enc.clearCode)
                #static if DirectTable
                {
                    enc.bits.reserveCodes(indexes.count - i)
                }

                #static if not SmallPalette
                {
                    Slice.clear(dictionary)
                }

                #static if DirectTable
                {
                    epoch = epoch + #wrap EpochStep
                    if not epoch
                    {
                        Slice.clear(directTable.toSlice())
                        epoch = EpochStep
                    }
                }

                nextCode = cast(u32, enc.endCode) + 1
            }

            prefix = index
        }

        enc.bits.writeStreamCode!{DirectTable}(RemapLiterals and prefix < 256 ? cast(u16, literals[prefix]) : cast(u16, prefix), enc.codeSize)
        enc.writeCode(enc.endCode)
        enc.bits.flush()
        return enc.bits.bytes
    }

    func writeSubBlocks(result: *ConcatBuffer, bytes: [..] const u8)
        where ends result.firstBucket
    {
        let blocks      = (bytes.count + 254) / 255
        var destination = result.reserveInPlace(bytes.count + blocks + 1)
        var offset      = 0_u64
        while offset < bytes.count
        {
            let blockSize = Math.min(255_u64, bytes.count - offset)
            destination[0] = cast(u8, blockSize)
            Slice.copy(destination[1 until 1 + blockSize], bytes[offset until offset + blockSize])
            destination = destination[1 + blockSize to]
            offset      += blockSize
        }

        destination[0] = 0
    }
}
