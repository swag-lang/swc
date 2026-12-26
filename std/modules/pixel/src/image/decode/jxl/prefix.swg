//! Format: JPEG XL modular prefix tables and hybrid unsigned integers.
//! Role: Builds bounded canonical lookup tables from the serialized code lengths.

#global namespace Jxl
#global private

using Swag, Core, Core.Errors

internal const MaximumPrefixBits    = 15
internal const LengthOrder: [18] u8 = [1, 2, 3, 4, 0, 5, 17, 6, 16, 7, 8, 9, 10, 11, 12, 13, 14, 15]

internal struct PrefixTable
{
    lookup: Array!{u32}
    width:  u32
}

impl PrefixTable
{
    #[Swag.Inline]
    internal mtd const read(input: *BitInput)->u32 fail
    {
        let at   = input.peek(.width)
        let word = .lookup.storage()[at]
        try input.skip(word >> 16)
        return word & 0xFFFF
    }
}

func constantPrefix(symbol: u32)->PrefixTable
{
    var result: PrefixTable
    result.lookup.add(symbol)
    return #move result
}

func makePrefix(lengths: [..] const u8)->PrefixTable fail
{
    var counts: [MaximumPrefixBits + 1] u32
    var width:  u32
    var count:  u32
    var only:   u32
    for length, symbol in lengths where length
    {
        if length > MaximumPrefixBits
        {
            fail InvalidFormatError{"JPEG XL prefix code length exceeds fifteen bits"}
        }

        counts[length] += 1
        width = Math.max(width, length)
        count += 1
        only  = cast(u32, symbol)
    }

    if count == 1
    {
        return constantPrefix(only)
    }

    var next: [MaximumPrefixBits + 1] u32
    var code: u32
    for level in 1_u32 to width
    {
        code = (code + counts[level - 1]) << 1
        if code + counts[level] > (1_u32 << level)
        {
            fail InvalidFormatError{"JPEG XL prefix tree is oversubscribed"}
        }

        next[level] = code
    }

    let entries = 1_u32 << width
    if not width or code + counts[width] != entries
    {
        fail InvalidFormatError{"JPEG XL prefix tree is incomplete"}
    }

    var result = PrefixTable{width: width}
    result.lookup.reserve(entries)
    result.lookup.resizeUninitialized(entries)
    let table = result.lookup.storage()
    for length, symbol in lengths where length
    {
        let first = cast(u32, Math.reverse(cast(u16, next[length]))) >> (16 - length)
        let item  = (cast(u32, length) << 16) | cast(u32, symbol)
        for repeats in 1_u32 << (width - length)
        {
            table[first + (repeats << length)] = item
        }

        next[length] += 1
    }

    return #move result
}

func readSimplePrefix(input: *BitInput, alphabet: u32)->PrefixTable fail
{
    let count = 1 + try input.read(2)
    let bits  = 32 - Math.leadingZeros(alphabet - 1)
    var symbols: [4] u32
    for i in count
    {
        let symbol = try input.read(bits)
        if symbol >= alphabet
        {
            fail InvalidFormatError{"JPEG XL simple prefix symbol exceeds its alphabet"}
        }

        for j in i where symbols[j] == symbol
        {
            fail InvalidFormatError{"JPEG XL simple prefix symbol is duplicated"}
        }

        symbols[i] = symbol
    }

    if count == 1
    {
        return constantPrefix(symbols[0])
    }

    var lengths: Array!{u8}
    lengths.resize(alphabet)
    if count == 4 and try input.read(1)
    {
        lengths[symbols[0]] = 1
        lengths[symbols[1]] = 2
        lengths[symbols[2]] = 3
        lengths[symbols[3]] = 3
    }
    else
    {
        for i in count
        {
            lengths[symbols[i]] = count == 2 or (count == 3 and not i) ? 1 : 2
        }
    }

    return try makePrefix(lengths.toSlice())
}

func readCodeLengthAlphabet(input: *BitInput, skip: u32)->PrefixTable fail
{
    // This fixed prefix code describes the lengths of the eighteen length symbols.
    const Values: [16] u8 = [0, 4, 3, 2, 0, 4, 3, 1, 0, 4, 3, 2, 0, 4, 3, 5]
    const Widths: [16] u8 = [2, 2, 2, 3, 2, 2, 2, 4, 2, 2, 2, 3, 2, 2, 2, 4]
    var lengths: [18] u8
    var space = 32_u32
    for index in skip until LengthOrder.count
    {
        let code = input.peek(4)
        try input.skip(Widths[code])
        let length = Values[code]
        lengths[LengthOrder[index]] = length
        if length
        {
            let weight = 1_u32 << (5 - length)
            if weight > space
            {
                fail InvalidFormatError{"JPEG XL code-length tree is oversubscribed"}
            }

            space -= weight
            if not space
            {
                break
            }
        }
    }

    return try makePrefix(lengths)
}

func readComplexPrefix(input: *BitInput, alphabet, skip: u32)->PrefixTable fail
{
    let codes = try readCodeLengthAlphabet(input, skip)
    var lengths: Array!{u8}
    lengths.resize(alphabet)
    var remaining = 1_u32 << MaximumPrefixBits
    var index, repeat: u32
    var previous  = 8_u32
    var repeated:      u32
    while index < alphabet and remaining
    {
        let code   = try codes.read(input)
        var length = code
        var count  = 1_u32
        if code < 16
        {
            repeat = 0
            if code
            {
                previous = code
            }
        }
        else
        {
            length = code == 16 ? previous : 0
            let bits = code == 16 ? 2_u32 : 3_u32
            if length != repeated
            {
                repeated = length
                repeat   = 0
            }

            let old = repeat
            if repeat
            {
                repeat = (repeat - 2) << bits
            }

            repeat += 3 + try input.read(bits)
            count  = repeat - old
        }

        if count > alphabet - index
        {
            fail InvalidFormatError{"JPEG XL repeated code lengths exceed their alphabet"}
        }

        if length
        {
            let weight = count << (MaximumPrefixBits - length)
            if weight > remaining
            {
                fail InvalidFormatError{"JPEG XL code lengths are oversubscribed"}
            }

            remaining -= weight
        }

        for step in count
        {
            lengths[index + step] = cast(u8, length)
        }

        index += count
    }

    if remaining
    {
        fail InvalidFormatError{"JPEG XL code lengths leave an incomplete prefix tree"}
    }

    return try makePrefix(lengths.toSlice())
}

internal func readPrefix(input: *BitInput, alphabet: u32)->PrefixTable fail
{
    if alphabet == 1
    {
        return constantPrefix(0)
    }

    let skip = try input.read(2)
    return skip == 1 ? try readSimplePrefix(input, alphabet) : try readComplexPrefix(input, alphabet, skip)
}

internal struct Hybrid
{
    split, most, least: u32
}

internal func readHybrid(input: *BitInput, range: u32)->Hybrid fail
{
    let split = try input.read(32 - Math.leadingZeros(range))
    if split > range
    {
        fail InvalidFormatError{"JPEG XL hybrid integer split is outside its alphabet"}
    }

    if split == range
    {
        return {split, 0, 0}
    }

    let most = try input.read(32 - Math.leadingZeros(split))
    if most > split
    {
        fail InvalidFormatError{"JPEG XL hybrid integer high bits exceed its split"}
    }

    let least = try input.read(32 - Math.leadingZeros(split - most))
    if least > split - most
    {
        fail InvalidFormatError{"JPEG XL hybrid integer low bits exceed its split"}
    }

    return {split, most, least}
}

#[Swag.Inline]
internal func readInteger(input: *BitInput, token: u32, config: Hybrid)->u32 fail
{
    let boundary = 1_u32 << config.split
    if token < boundary
    {
        return token
    }

    let known = config.most + config.least
    let extra = config.split - known + ((token - boundary) >> known)
    if extra + known >= 32
    {
        fail InvalidFormatError{"JPEG XL hybrid integer exceeds thirty-two bits"}
    }

    let high   = (1_u32 << config.most) | ((token >> config.least) & ((1_u32 << config.most) - 1))
    let low    = token & ((1_u32 << config.least) - 1)
    let suffix = try input.read(extra)
    return (((high << extra) | suffix) << config.least) | low
}

#[Swag.Inline]
internal func unzigzag(value: u32)->s32
{
    let magnitude = cast(s32, value >> 1)
    return value & 1 ? -magnitude - 1 : magnitude
}
