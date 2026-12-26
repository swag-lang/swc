#global namespace Compress.Zstd
#global internal
#global #[Swag.StrictSafety, Swag.NeverLocks]

const AdaptiveStates      = 1_u32 << AdaptiveLog
private const AdaptiveLog = 7_u32

private func normalizedCounts!{Alphabet: u32}(frequencies: [..] const u32, total: u32)->[Alphabet] s16
{
    var result:     #returntype
    var remainders: [Alphabet] s32
    var sum = 0_u32
    for symbol in Alphabet where frequencies[symbol]
    {
        let scaled = frequencies[symbol] * AdaptiveStates
        let count  = Math.max(1_u32, scaled / total)
        result[symbol]     = cast(s16, count)
        remainders[symbol] = cast(s32, scaled) - cast(s32, count * total)
        sum += count
    }

    // Keep every used symbol and assign the remaining slots by rounding error.
    while sum < AdaptiveStates
    {
        var best     = 0_u32
        var residual = Swag.S32.Min
        for symbol in Alphabet where frequencies[symbol] and remainders[symbol] > residual
        {
            best     = cast(u32, symbol)
            residual = remainders[symbol]
        }

        result[best]     += 1
        remainders[best] -= cast(s32, total)
        sum += 1
    }

    while sum > AdaptiveStates
    {
        var best     = 0_u32
        var residual = Swag.S32.Max
        for symbol in Alphabet where result[symbol] > 1 and remainders[symbol] < residual
        {
            best     = cast(u32, symbol)
            residual = remainders[symbol]
        }

        result[best]     -= 1
        remainders[best] += cast(s32, total)
        sum -= 1
    }

    return result
}

// Writes the normalized counts in forward bit order, including runs of zero counts.
private func writeDistribution(output: *Array!{u8}, counts: [..] const s16)
{
    var bits: ReverseWriter
    bits.write(output, AdaptiveLog - 5, 4)
    var remaining = AdaptiveStates + 1
    var threshold = AdaptiveStates
    var width     = AdaptiveLog + 1
    var symbol    = 0_u64
    while remaining > 1
    {
        let count = cast(u32, counts[symbol])
        let limit = 2 * threshold - 1 - remaining
        let value = count + 1
        if value < limit
        {
            bits.write(output, value, width - 1)
        }
        else
        {
            bits.write(output, value >= threshold ? value + limit : value, width)
        }

        symbol    += 1
        remaining -= count
        if not count
        {
            var run = 0_u32
            while not counts[symbol]
            {
                symbol += 1
                run    += 1
            }

            while run >= 3
            {
                bits.write(output, 3, 2)
                run -= 3
            }

            bits.write(output, run, 2)
        }

        while remaining < threshold
        {
            threshold >>= 1
            width     -= 1
        }
    }

    bits.flush(output)
}

const AdaptiveStateBits = AdaptiveLog
const AdaptiveStateMask = AdaptiveStates - 1

struct AdaptiveEncodeTable!{Alphabet: u32}
{
    first:  [Alphabet] u8
    packed: [Alphabet, AdaptiveStates] u16
    log:    u32
}

private func buildAdaptiveEncoding!{Alphabet: u32}(table: *AdaptiveEncodeTable!{Alphabet}, counts: [..] const s16)
{
    var fse: FseTable
    expect fse.build(counts, AdaptiveLog)
    table.log = AdaptiveLog
    for next in AdaptiveStates
    {
        let entry = fse.entries[next]
        let width = cast(u32, entry.bits)
        let base  = cast(u32, entry.base)
        let span  = 1_u32 << width
        let end   = base + span

        // Every transition base is aligned to its span, so the low bits of the
        // previous state are the bits emitted for this transition.
        let packed = cast(u16, next | ((span - 1) << AdaptiveStateBits))
        table.first[entry.symbol] = cast(u8, next)
        for previous in base until end
        {
            table.packed[entry.symbol, previous] = packed
        }
    }
}

func writeAdaptiveTable!{Alphabet: u32}(output: *Array!{u8}, table: *AdaptiveEncodeTable!{Alphabet}, frequencies: [..] const u32, total: u32)->u8
    where ends output
{
    for symbol in Alphabet where frequencies[symbol] == total
    {
        output.add(cast(u8, symbol))
        table.first[symbol]     = 0
        table.packed[symbol, 0] = 0
        table.log = 0
        return 1
    }

    let counts = normalizedCounts!{Alphabet}(frequencies, total)
    writeDistribution(output, counts)
    buildAdaptiveEncoding!{Alphabet}(table, counts)
    return 2
}
