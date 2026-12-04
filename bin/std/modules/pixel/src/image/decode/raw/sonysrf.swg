//! Format: The Sony DSC-F828 scrambled SRF sensor strip.
//! Role: Restores Sony sensor words and private TIFF metadata.

#global namespace Raw

using Swag, Core, Core.Errors

internal const SonySrfWidth:  u32 = 3360
internal const SonySrfHeight: u32 = 2460
internal const SonySrfOffset: u64 = 862_144
internal const SonySrfLength      = cast(u64, SonySrfWidth) * SonySrfHeight * 2

private struct SonySrfPadPair
{
    first, second: Math.Simd.U32x4
}

private struct SonySrfPad
{
    values: [129] u32
    cursor: u32
}

private impl SonySrfPad
{
    mtd reset(seed: u32)
    {
        var state = seed
        for index in 4
        {
            state = (state * #wrap 48_828_125) + #wrap 1
            .values[index] = state
        }

        .values[3] = (.values[3] << #wrap 1) | ((.values[0] ^ .values[2]) >> 31)
        for index in 4 until 127
        {
            let high = (.values[index - 4] ^ .values[index - 2]) << #wrap 1
            let low  = (.values[index - 3] ^ .values[index - 1]) >> 31
            .values[index] = high | low
        }

        // Shift the seeded words right so the first recurrence starts at slot zero.
        for index in 127
        {
            let at = 126 - index
            .values[at + 1] = Math.nativeToBigEndian(.values[at])
        }

        .values[0]   = 0
        .values[128] = 0
        .cursor      = 0
    }

    #[Swag.Inline]
    mtd next()->u32
    {
        let at  = .cursor
        let mix = .values[(at + 1) & 127] ^ .values[(at + 65) & 127]
        .values[at] = mix
        .cursor     = (at + 1) & 127
        return mix
    }

    #[Swag.Inline]
    mtd nextEight()->SonySrfPadPair
    {
        using Math.Simd
        let at = .cursor

        // The extra word mirrors slot zero for a vector whose last lane wraps.
        let values = .values.buffer
        let left   = values + at + 1
        let right  = values + ((at + 65) & 127)
        let first  = load(left) ^ load(right)
        let second = load(left + 4) ^ load(right + 4)
        store(values + at, first)
        store(values + at + 4, second)
        if not at
        {
            .values[128] = .values[0]
        }

        .cursor = (at + 8) & 127
        return {first, second}
    }
}

internal func readSonySrfKey(bytes: const [..] u8)->u32 fail
{
    const Control: u64 = 200_896
    const Header:  u64 = 164_600
    if bytes.count < SonySrfOffset + SonySrfLength
    {
        fail InvalidFormatError{"Sony SRF sensor strip is truncated"}
    }

    let keyAt = Control + cast(u64, bytes[Control]) * 4
    let seed  = Math.bigEndianToNative(cast(const [*] u32, bytes.buffer + keyAt)[0])
    let input = cast(const [*] u32, bytes.buffer + Header)
    var pad: SonySrfPad
    pad.reset(seed)
    var header: [10] u32
    for index in header.count
    {
        header[index] = input[index] ^ pad.next()
    }

    // The independently scrambled header records the strip's seed in little-endian order.
    let key = cast(const [*] u32, cast(const [*] u8, header.buffer) + 22)[0]
    return Math.littleEndianToNative(key)
}

#[Swag.Inline]
private func unswapSonySrfWords(value: u32)->u32 fail
{
    var words = value
    #static if Math.bigEndianToNative(1_u32) != 1
    {
        const LowBytes = 0x00FF00FF_u32
        words = ((value & LowBytes) << 8) | ((value >> 8) & LowBytes)
    }

    if words & 0xC000C000
    {
        fail InvalidFormatError{"Sony SRF sample exceeds fourteen bits"}
    }

    return words
}

internal func unpackSonySrfWords(bytes: const [..] u8, seed: u32, target: [*] u16) fail
{
    using Math.Simd
    let count = bytes.count / 4
    let input = cast(const [*] u32, bytes.buffer)
    let out   = cast([*] u32, target)
    var pad: SonySrfPad
    pad.reset(seed)

    const Order = cast(U8x16, [1_u8, 0, 3, 2, 5, 4, 7, 6, 9, 8, 11, 10, 13, 12, 15, 14])
    let highBits = splat(0xC000C000_u32)
    let zero     = splat(0_u32)
    let groups   = count / 8
    for group in groups
    {
        if not (group & 255) and Swag.isCancelled()
        {
            fail SonyDecodeCancelledError{"Sony SRF decoding was cancelled"}
        }

        let index  = group * 8
        let keys   = pad.nextEight()
        var first  = load(input + index) ^ keys.first
        var second = load(input + index + 4) ^ keys.second
        #static if Math.bigEndianToNative(1_u32) != 1
        {
            first  = cast #bit(U32x4, shuffle(cast #bit(U8x16, first), Order))
            second = cast #bit(U32x4, shuffle(cast #bit(U8x16, second), Order))
        }

        if bitmask(((first | second) & highBits) != zero)
        {
            fail InvalidFormatError{"Sony SRF sample exceeds fourteen bits"}
        }

        store(out + index, first)
        store(out + index + 4, second)
    }

    for index in groups * 8 until count
    {
        out[index] = try unswapSonySrfWords(input[index] ^ pad.next())
    }
}

internal func descrambleSonyMetadata(bytes: const [..] u8, seed: u32)->Array!{u8}
{
    var result: #returntype
    result.resize(bytes.count)
    let input  = cast(const [*] u32, bytes.buffer)
    let target = cast([*] u32, result.storage())
    let words  = bytes.count / 4
    var pad: SonySrfPad
    pad.reset(seed)
    for index in words
    {
        target[index] = input[index] ^ pad.next()
    }

    let tail = words * 4
    Memory.copy(result.storage() + tail, bytes.buffer + tail, bytes.count - tail)
    return #move result
}
