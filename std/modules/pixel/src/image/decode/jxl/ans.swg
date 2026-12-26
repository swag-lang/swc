//! Format: JPEG XL asymmetric numeral system tables.
//! Role: Reconstructs normalized histograms and advances a bounded 32-bit entropy state.

#global namespace Jxl
#global private

using Swag, Core, Core.Errors

internal const AnsPrecision = 12_u32
internal const AnsRange     = 1_u32 << AnsPrecision
internal const AnsMarker    = 0x13_0000_u32

internal struct AnsTable
{
    // The slot packs symbol, offset, and frequency minus one in 8, 12, and 12 bits.
    slots: Array!{u32}
}

func readShortVariable(input: *BitInput)->u32 fail
{
    if not try input.read(1)
    {
        return 0
    }

    let bits = try input.read(3)
    return (1_u32 << bits) + try input.read(bits)
}

func readPopulationCode(input: *BitInput)->u8 fail
{
    const Pattern: [14] u8 = [17, 11, 15, 3, 9, 7, 4, 2, 5, 6, 0, 33, 1, 65]
    const Width:   [14] u8 = [5, 4, 4, 4, 4, 4, 3, 3, 3, 3, 3, 6, 7, 7]

    // Consecutive normalized counts use the two longest codes for 4096 and repetition.
    let look = input.peek(7)
    for symbol in 14_u32
    {
        let bits = cast(u32, Width[symbol])
        if (look & ((1_u32 << bits) - 1)) == Pattern[symbol]
        {
            try input.skip(bits)
            return cast(u8, symbol)
        }
    }

    fail InvalidFormatError{"JPEG XL ANS histogram code is invalid"}
}

func readAnsCounts(input: *BitInput, counts: *[256] u32, alphabet: u32) fail
{
    if try input.read(1)
    {
        let paired = try input.read(1) != 0
        let first  = try readShortVariable(input)
        let second = paired ? try readShortVariable(input) : first
        if first >= alphabet or second >= alphabet or (paired and first == second)
        {
            fail InvalidFormatError{"JPEG XL simple ANS symbol is invalid"}
        }

        let count = paired ? try input.read(AnsPrecision) : AnsRange
        (deref counts)[first] = count
        if paired
        {
            (deref counts)[second] = AnsRange - count
        }

        return
    }

    if try input.read(1)
    {
        let count = 1 + try readShortVariable(input)
        if count > alphabet
        {
            fail InvalidFormatError{"JPEG XL flat ANS alphabet is invalid"}
        }

        let rest = AnsRange % count
        for symbol in count
        {
            (deref counts)[symbol] = AnsRange / count + cast(u32, symbol < rest)
        }

        return
    }

    var height: u32
    while height < 3 and try input.read(1)
    {
        height += 1
    }

    let precision = (1_u32 << height) - 1 + try input.read(height)
    let length    = 3 + try readShortVariable(input)
    if precision > AnsPrecision + 1 or length > alphabet
    {
        fail InvalidFormatError{"JPEG XL ANS histogram dimensions are invalid"}
    }

    var lengths:  [256] u8
    var repeats:  [256] u32
    var omitted = length
    var exponent: u8
    var symbol:   u32
    while symbol < length
    {
        let code = try readPopulationCode(input)
        if code == AnsPrecision + 1
        {
            let count = 4 + try readShortVariable(input)
            if count > length - symbol
            {
                fail InvalidFormatError{"JPEG XL histogram repeat exceeds its alphabet"}
            }

            repeats[symbol] = count
            symbol += count
        }
        else
        {
            lengths[symbol] = code
            if omitted == length or code > exponent
            {
                omitted  = symbol
                exponent = code
            }

            symbol += 1
        }
    }

    if omitted == length or (omitted + 1 < length and repeats[omitted + 1])
    {
        fail InvalidFormatError{"JPEG XL ANS histogram has no computable omitted count"}
    }

    var total: u32
    symbol = 0
    while symbol < length
    {
        let run = repeats[symbol]
        if run
        {
            let count = symbol ? (deref counts)[symbol - 1] : 0_u32
            for i in run
            {
                (deref counts)[symbol + i] = count
            }

            total  += run * count
            symbol += run
            continue
        }

        let code = cast(u32, lengths[symbol])
        if symbol != omitted and code
        {
            let power     = code - 1
            let bias      = (AnsPrecision - power) / 2
            let bits      = Math.min(power, precision - Math.min(precision, bias))
            let remaining = try input.read(bits)
            let count     = (1_u32 << power) + (remaining << (power - bits))
            (deref counts)[symbol] = count
            total += count
        }

        symbol += 1
    }

    if total >= AnsRange
    {
        fail InvalidFormatError{"JPEG XL ANS frequencies exceed the normalized range"}
    }

    (deref counts)[omitted] = AnsRange - total
}

func makeAnsTable(counts: *const ([256] u32), alphabet: u32)->AnsTable fail
{
    var result: AnsTable
    result.slots.reserve(AnsRange)
    result.slots.resizeUninitialized(AnsRange)
    let table = result.slots.storage()
    var total: u32
    for symbol in alphabet
    {
        let count = (deref counts)[symbol]
        if count == AnsRange
        {
            for at in AnsRange
            {
                table[at] = (symbol << 24) | (at << AnsPrecision) | (AnsRange - 1)
            }

            return #move result
        }

        total += count
    }

    if total != AnsRange
    {
        fail InvalidFormatError{"JPEG XL ANS frequencies are not normalized"}
    }

    let bucket = AnsRange / alphabet
    var kept, borrowed, origin, under, over: [256] u32
    var short, long: u32
    for symbol in alphabet
    {
        let count = (deref counts)[symbol]
        kept[symbol] = count
        if count < bucket
        {
            under[short] = symbol
            short        += 1
        }
        else if count > bucket
        {
            over[long] = symbol
            long       += 1
        }
    }

    while long
    {
        if not short
        {
            fail InvalidFormatError{"JPEG XL ANS alias groups are unbalanced"}
        }

        short -= 1
        long  -= 1
        let receiver = under[short]
        let donor    = over[long]
        let left     = kept[donor] - (bucket - kept[receiver])
        kept[donor]        = left
        borrowed[receiver] = donor
        origin[receiver]   = left
        if left < bucket
        {
            under[short] = donor
            short        += 1
        }
        else if left > bucket
        {
            over[long] = donor
            long       += 1
        }
    }

    for symbol in alphabet
    {
        let start = symbol * bucket
        let keep  = kept[symbol]
        for at in keep
        {
            table[start + at] = (symbol << 24) | (at << AnsPrecision) | ((deref counts)[symbol] - 1)
        }

        let alternate = borrowed[symbol]
        for at in keep until bucket
        {
            let index = origin[symbol] + at - keep
            table[start + at] = (alternate << 24) | (index << AnsPrecision) | ((deref counts)[alternate] - 1)
        }
    }

    return #move result
}

internal func readAnsTable(input: *BitInput, alphabet: u32)->AnsTable fail
{
    var counts: [256] u32
    try readAnsCounts(input, ref counts, alphabet)
    return try makeAnsTable(ref counts, alphabet)
}
