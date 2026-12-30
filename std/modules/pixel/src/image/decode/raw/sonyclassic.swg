#global #[Swag.StrictSafety]
//! Format: Column-predicted Sony ARW Bayer samples.
//! Role: Expands the camera's fixed Huffman stream in sensor order.

#global namespace Raw

using Swag, Core, Core.Errors

private struct SonyClassicTables
{
    codes:       [32_768] u16
    differences: [1 << SonyClassicLookahead] u32
}

private const SonyClassicLookahead = 11_u32

// The codes of the stream, made for the first image: the program does not hold these 72 KB.
private var g_SonyClassicTables: Swag.Once!{SonyClassicTables}

private func sonyClassicTables()->*const SonyClassicTables
{
    return g_SonyClassicTables.get(func()->SonyClassicTables => buildSonyClassicTables())
}

private func buildSonyClassicTables()->SonyClassicTables
{
    var result: #returntype
    result.codes       = buildSonyClassicCodes()
    result.differences = buildSonyClassicDifferences(result.codes)
    return result
}

private func buildSonyClassicCodes()->[32_768] u16
{
    // The high byte gives the prefix length and the low byte gives the residual width.
    const Leaves: [18] u16 = [0x0F11, 0x0F10, 0x0E0F, 0x0D0E, 0x0C0D, 0x0B0C,
                              0x0A0B, 0x090A, 0x0809, 0x0708, 0x0607, 0x0506,
                              0x0405, 0x0304, 0x0303, 0x0300, 0x0202, 0x0201]
    var result: #returntype
    var index:  u32
    for leaf in Leaves
    {
        let count = 32_768_u32 >> (leaf >> 8)
        for _ in count
        {
            result[index] = leaf
            index         += 1
        }
    }

    return result
}

private func buildSonyClassicDifferences(codes: [..] const u16)->[1 << SonyClassicLookahead] u32
{
    const Lookahead = SonyClassicLookahead
    var result: #returntype
    for prefix in 1_u32 << Lookahead
    {
        let leaf     = codes[prefix << (15 - Lookahead)]
        let length   = cast(u32, leaf >> 8)
        let residual = cast(u32, leaf & 255)
        let used     = length + residual
        if used > Lookahead
        {
            continue
        }

        var difference: s32
        if residual
        {
            let mask = (1_u32 << residual) - 1
            let raw  = (prefix >> (Lookahead - used)) & mask
            difference = cast(s32, raw) - cast(s32, raw < 1_u32 << (residual - 1) ? mask : 0_u32)
        }

        result[prefix] = (cast #bit(u32, difference) << 8) | used
    }

    return result
}

private struct SonyClassicBits
{
    bytes: [..] const u8
    bits:  u64     // Available bits occupy the high end. The unused low bits are zero.
    next:  u64
    count: u32

    #[Swag.View]
    tables: *const SonyClassicTables
}

private impl SonyClassicBits
{
    #[Swag.Inline]
    mtd refill()
    {
        if .count >= 15
        {
            return
        }

        if .bytes.count - .next >= 8
        {
            let word = Slice.loadAt!{u64}(.bytes, .next)
            .bits  = .bits | ((Math.bigEndianToNative(word) & 0xFFFFFFFFFFFF0000_u64) >> .count)
            .count += 48
            .next  += 6
            return
        }

        while .count < 15 and .next < .bytes.count
        {
            .bits  = .bits | (cast(u64, .bytes[.next]) << (56 - .count))
            .count += 8
            .next  += 1
        }
    }

    #[Swag.Inline]
    mtd difference()->s32 fail
    {
        .refill()
        if .count >= SonyClassicLookahead
        {
            let entry = .tables.differences[.bits >> (64 - SonyClassicLookahead)]
            if entry
            {
                .bits  = .bits << #wrap (entry & 31)
                .count -= entry & 31
                return cast #bit(s32, entry) >> 8
            }
        }

        let prefix = .bits >> 49
        let leaf   = .tables.codes[prefix]
        let length = cast(u32, leaf >> 8)
        let bits   = cast(u32, leaf & 255)
        if .count < length or bits > 12
        {
            fail InvalidFormatError{"Sony ARW Huffman code exceeds its 12-bit stream"}
        }

        .bits  = .bits << #wrap length
        .count -= length
        if not bits
        {
            return 0
        }

        if .count < bits
        {
            .refill()
            if .count < bits
            {
                fail InvalidFormatError{"Sony ARW residual is truncated"}
            }
        }

        let raw = .bits >> (64 - bits)
        .bits  = .bits << #wrap bits
        .count -= bits
        let mask = (1_u64 << bits) - 1
        return cast(s32, raw) - cast(s32, raw < 1_u64 << (bits - 1) ? mask : 0_u64)
    }
}

internal func unpackSonyClassic(bytes: [..] const u8, width, height: u32, target: [..] u16) fail
{
    const GroupColumns = 32_u32
    var stream  = SonyClassicBits{bytes: bytes, tables: sonyClassicTables()}
    var pad:    Array!{u16}
    let scratch = pad.emplaceInitSlice(cast(u64, Math.min(GroupColumns, width)) * height)
    var sample: s32
    var end     = width
    while end
    {
        let columns = Math.min(GroupColumns, end)
        let first   = end - columns

        // The serialized predictor reads each column's even rows and then its odd rows.
        for index in columns
        {
            if Swag.isCancelled()
            {
                fail SonyDecodeCancelledError{"Sony ARW decoding was cancelled"}
            }

            for parity in 2_u32
            {
                var destination = cast(u64, parity * columns + (columns - index - 1))
                for _ in height / 2
                {
                    sample += try stream.difference()
                    if cast #bit(u32, sample) > 4095
                    {
                        fail InvalidFormatError{"Sony ARW predictor exceeds twelve bits"}
                    }

                    scratch[destination] = cast(u16, sample)
                    destination          += columns * 2
                }
            }
        }

        // Keeping a narrow set of columns together makes the final writes contiguous per row.
        for row in cast(u64, height)
        {
            let start = row * width + first
            Slice.copy(target[start until start + columns], scratch[row * columns until (row + 1) * columns])
        }

        end = first
    }
}
