//! Format: Kodak 65000 predictive and absolute sample blocks.

#global namespace Raw

using Swag, Core, Core.Errors

internal const KodakBlockSamples = 768_u32
internal const KodakPackedFlag   = 0x80000000_u32

// Eight absolute codes occupy six 16-bit words. Their upper nibbles hold the first pair.
private func unpackKodakAbsolute(source: [*] const u8, values: [*] s16, count: u32, littleEndian: bool)
{
    for group in (count + 7) / 8
    {
        let first = group * 8
        let words = source + cast(u64, group) * 12
        var upperEven, upperOdd: u32
        for pair in 3
        {
            let a = Tiff.rd16(words + pair * 4, littleEndian)
            let b = Tiff.rd16(words + pair * 4 + 2, littleEndian)
            upperEven                    = (upperEven << 4) | (a >> 12)
            upperOdd                     = (upperOdd << 4) | (b >> 12)
            values[first + 2 + pair * 2] = cast(s16, a & 4095)
            values[first + 3 + pair * 2] = cast(s16, b & 4095)
        }

        values[first]     = cast(s16, upperEven)
        values[first + 1] = cast(s16, upperOdd)
    }
}

private struct KodakDifferences
{
    source: [*] const u8
    word:   u64
    bits:   u32
}

#[Swag.Inline]
private func kodakDifference(word: u64, count: u32)->s16
{
    let mask     = (1_u32 << count) - 1
    let value    = cast(u32, word) & mask
    let negative = (cast(s32, value * 2) - cast(s32, mask)) >> 31
    return cast(s16, cast(s32, value) - (cast(s32, mask) & negative))
}

private impl KodakDifferences
{
    #[Swag.Inline]
    mtd readPair(code: u32, target: [*] s16)
    {
        let first    = code & 15
        let second   = code >> 4
        let pairBits = first + second
        if .bits < pairBits
        {
            let native = deref cast(*const u32, .source)
            let raw    = Core.BIG_ENDIAN ? Math.byteSwap(native) : native
            let next   = ((raw & 0x00FF00FF) << 8) | ((raw >> 8) & 0x00FF00FF)
            .word   |= cast(u64, next) << .bits
            .source += 4
            .bits   += 32
        }

        let word = .word
        .word     >>= pairBits
        .bits     -= pairBits
        target[0] = kodakDifference(word, first)
        target[1] = kodakDifference(word >> first, second)
    }
}

// Width codes above twelve identify a block of absolute samples.
private func kodakPayloadBits(header: [*] const u8, count: u32)->s32
{
    const NibbleMask = 0x0F0F0F0F0F0F0F0F_u64
    const LimitBias  = 0x0303030303030303_u64
    const CarryBit   = 0x1010101010101010_u64
    const LaneSum    = 0x0101010101010101_u64
    let groups = count / 8
    var result: s32
    for group in groups
    {
        let packed = deref cast(*const u64, header + group * 8)
        let low    = packed & NibbleMask
        let high   = (packed >> 4) & NibbleMask

        // Each byte carries into bit four exactly when its width exceeds twelve.
        if (((low + LimitBias) | (high + LimitBias)) & CarryBit) != 0
        {
            return -1
        }

        // The lane product intentionally wraps; its top byte sums all eight pairs.
        let laneSum = (low + high) * #wrap LaneSum
        result += cast(s32, laneSum >> 56)
    }

    for pair in groups * 8 until count
    {
        let code = cast(u32, header[pair])
        let low  = code & 15
        let high = code >> 4
        if low > 12 or high > 12
        {
            return -1
        }

        result += cast(s32, low + high)
    }

    return result
}

// A predictive block has two width codes per byte followed by a word-swapped bit stream.
internal func unpackKodakBlock(data: [..] const u8, count: u32, output: [..] s16, littleEndian: bool, indexed: bool, packed: bool)->{bytes: u32, absolute: bool} fail
{
    let padded = (count + 3) & ~3_u32
    let header = padded / 2
    let target = output[until padded].buffer
    if data.count < header
    {
        fail InvalidFormatError{"Kodak preview has a truncated block header"}
    }

    let payload  = packed ? -1_s32 : kodakPayloadBits(data.buffer, header)
    let absolute = payload < 0
    if indexed and not packed and absolute
    {
        fail InvalidFormatError{"Kodak preview block mode disagrees with its index"}
    }

    if absolute
    {
        let groups = (padded + 7) / 8
        let bytes  = groups * 12
        if data.count < bytes
        {
            fail InvalidFormatError{"Kodak preview has a truncated absolute block"}
        }

        unpackKodakAbsolute(data.buffer, target, padded, littleEndian)
        return {bytes, true}
    }

    let prefix = padded & 4 ? 2_u32 : 0_u32
    let words  = (Math.max(cast(u32, payload), prefix * 8) - prefix * 8 + 31) / 32
    let bytes  = header + prefix + words * 4
    if data.count < bytes
    {
        fail InvalidFormatError{"Kodak preview has a truncated predictive block"}
    }

    var differences = KodakDifferences{source: data.buffer + header + prefix}
    if prefix
    {
        differences.word = Tiff.rd16(data.buffer + header, false)
        differences.bits = 16
    }

    for pair in header
    {
        let code = cast(u32, data[pair])
        differences.readPair(code, target + 2 * pair)
    }

    return {bytes, false}
}
