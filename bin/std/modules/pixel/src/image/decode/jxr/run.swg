//! Run/level variable-length coding shared by lowpass and highpass bands.
#global namespace Jxr

using Swag, Core, Core.Errors

private const FirstCodes: [5] [12] VlcCode = [
    [{bits: 1, size: 5}, {bits: 1, size: 6}, {bits: 0, size: 7}, {bits: 1, size: 7}, {bits: 4, size: 5}, {bits: 2, size: 3}, {bits: 5, size: 5}, {bits: 1, size: 1}, {bits: 6, size: 5}, {bits: 1, size: 4}, {bits: 7, size: 5}, {bits: 3, size: 3}],
    [{bits: 2, size: 4}, {bits: 2, size: 5}, {bits: 0, size: 6}, {bits: 1, size: 6}, {bits: 3, size: 4}, {bits: 2, size: 3}, {bits: 3, size: 5}, {bits: 3, size: 2}, {bits: 3, size: 3}, {bits: 4, size: 3}, {bits: 1, size: 5}, {bits: 5, size: 3}],
    [{bits: 3, size: 2}, {bits: 1, size: 3}, {bits: 0, size: 7}, {bits: 1, size: 7}, {bits: 1, size: 5}, {bits: 2, size: 3}, {bits: 2, size: 7}, {bits: 3, size: 3}, {bits: 4, size: 3}, {bits: 5, size: 3}, {bits: 3, size: 7}, {bits: 1, size: 4}],
    [{bits: 1, size: 3}, {bits: 3, size: 2}, {bits: 0, size: 7}, {bits: 1, size: 5}, {bits: 2, size: 5}, {bits: 2, size: 3}, {bits: 1, size: 7}, {bits: 3, size: 3}, {bits: 3, size: 5}, {bits: 4, size: 3}, {bits: 1, size: 6}, {bits: 5, size: 3}],
    [{bits: 2, size: 3}, {bits: 1, size: 1}, {bits: 1, size: 7}, {bits: 1, size: 4}, {bits: 2, size: 7}, {bits: 3, size: 3}, {bits: 0, size: 8}, {bits: 2, size: 4}, {bits: 3, size: 7}, {bits: 3, size: 4}, {bits: 1, size: 8}, {bits: 1, size: 5}]]

private const NextCodes: [4] [6] VlcCode = [
    [{bits: 1, size: 1}, {bits: 0, size: 5}, {bits: 1, size: 3}, {bits: 1, size: 5}, {bits: 1, size: 2}, {bits: 1, size: 4}],
    [{bits: 1, size: 2}, {bits: 0, size: 4}, {bits: 2, size: 2}, {bits: 1, size: 4}, {bits: 3, size: 2}, {bits: 1, size: 3}],
    [{bits: 0, size: 4}, {bits: 1, size: 4}, {bits: 1, size: 2}, {bits: 2, size: 2}, {bits: 3, size: 2}, {bits: 1, size: 3}],
    [{bits: 0, size: 5}, {bits: 1, size: 5}, {bits: 1, size: 2}, {bits: 1, size: 1}, {bits: 1, size: 4}, {bits: 1, size: 3}]]

private const FirstDelta: [4] [12] s32 = [
    [1, 1, 1, 1, 1, 0, 0, -1, 2, 1, 0, 0],
    [2, 2, -1, -1, -1, 0, -2, -1, 0, 0, -2, -1],
    [-1, 1, 0, 2, 0, 0, 0, 0, -2, 0, 1, 1],
    [0, 1, 0, 1, -2, 0, -1, -1, -2, -1, -2, -2]]
private const NextDelta: [3] [6] s32 = [
    [-1, 1, 1, 1, 0, 1],
    [-2, 0, 0, 2, 0, 0],
    [-1, -1, 0, 1, -2, 0]]
private const PenultimateCodes: [4] VlcCode = [{bits: 0, size: 1}, {bits: 6, size: 3}, {bits: 2, size: 2}, {bits: 7, size: 3}]
private const RunCodes:         [5] VlcCode = [{bits: 1, size: 1}, {bits: 1, size: 2}, {bits: 1, size: 3}, {bits: 0, size: 4}, {bits: 1, size: 4}]

private const FirstLookup       = #run compileVlcSet!{8, 5, 12}(FirstCodes)
private const NextLookup        = #run compileVlcSet!{5, 4, 6}(NextCodes)
private const PenultimateLookup = #run compileVlc!{3}(PenultimateCodes)
private const RunLookup         = #run compileVlc!{4}(RunCodes)

private struct VariableVlc
{
    table: u32 = 1
    lower: s32
    upper: s32
}

private impl VariableVlc
{
    mtd read(input: *BitInput, first: bool)->u32
    {
        let maxTable = first ? 4_u32 : 3_u32
        let down     = .table ? .table - 1 : 0_u32
        let up       = Math.min(maxTable - 1, .table)
        if first
        {
            let symbol = readVlc!{8}(input, FirstLookup[.table])
            .lower += FirstDelta[down][symbol]
            .upper += FirstDelta[up][symbol]
            return symbol
        }

        let symbol = readVlc!{5}(input, NextLookup[.table])
        .lower += NextDelta[down][symbol]
        .upper += NextDelta[up][symbol]
        return symbol
    }

    mtd adapt(maxTable: u32)
    {
        if .lower < -8 and .table
        {
            .table -= 1
            .lower = 0
            .upper = 0
        }
        else if .upper > 8 and .table < maxTable
        {
            .table += 1
            .lower = 0
            .upper = 0
        }
        else
        {
            .lower = Math.clamp(.lower, -64, 64)
            .upper = Math.clamp(.upper, -64, 64)
        }
    }
}

internal struct RunLevels
{
    first:     [2] VariableVlc
    next:      [2] [2] VariableVlc
    magnitude: [2] BinaryVlc
}

private func readRun(input: *BitInput, maxRun: u32)->u32 fail
{
    if maxRun == 0
    {
        fail InvalidFormatError{"JPEG XR run exceeds its transform block"}
    }

    if maxRun < 5
    {
        for count in 1 until maxRun
        {
            if input.entropyFlag()
            {
                return count
            }
        }

        return maxRun
    }

    const RunClass: [15] u8  = [0, 0, 0, 0, 2, 2, 2, 1, 1, 1, 1, 0, 0, 0, 0]
    const RunBase:  [15] u32 = [1, 2, 3, 5, 7, 1, 2, 3, 5, 7, 1, 2, 3, 4, 5]
    const RunBits:  [15] u32 = [0, 0, 1, 1, 3, 0, 0, 1, 1, 2, 0, 0, 0, 0, 1]
    let symbol = (readVlc!{4}(input, RunLookup)) + 5 * RunClass[maxRun]
    let run    = RunBase[symbol] + (input.entropy(RunBits[symbol]))
    if run > maxRun
    {
        fail InvalidFormatError{"JPEG XR run exceeds its transform block"}
    }

    return run
}

internal impl RunLevels
{
    mtd(Adaptive: bool) decode(input: *BitInput, group, start: u32, scan: *ScanOrder?, values: *[16] s64)->u32 fail
    {
        let first    = .first[group].read(input, true)
        let minus    = input.entropyFlag()
        var next     = first >> 2
        var context  = first & next & 1
        let level    = (first & 2) ? .magnitude[context].magnitude(input) : 1_u32
        var position = start
        if not (first & 1)
        {
            position += try readRun(input, 15 - position)
        }

        let value = minus ? -cast(s64, level) : cast(s64, level)
        #static if Adaptive
        {
            (unwrap scan).place(values, position, value)
        }
        else
        {
            discard scan
            values[][position] = value
        }

        position += 1
        var count = 1_u32
        while next
        {
            if position > 15
            {
                fail InvalidFormatError{"JPEG XR coefficient list exceeds its transform block"}
            }

            if not (next & 1)
            {
                position += try readRun(input, 15 - position)
            }

            var index: u32
            if position < 14
            {
                index = .next[group][context].read(input, false)
            }
            else if position == 14
            {
                index = readVlc!{3}(input, PenultimateLookup)
            }
            else
            {
                index = input.entropy(1)
            }

            next    = index >> 1
            context &= next
            let negative    = input.entropyFlag()
            let magnitude   = (index & 1) ? .magnitude[context].magnitude(input) : 1_u32
            let coefficient = negative ? -cast(s64, magnitude) : cast(s64, magnitude)
            #static if Adaptive
            {
                (unwrap scan).place(values, position, coefficient)
            }
            else
            {
                values[][position] = coefficient
            }

            position += 1
            count    += 1
        }

        return count
    }

    mtd adapt()
    {
        for group in 2
        {
            .first[group].adapt(4)
            .magnitude[group].adapt()
            .next[group][0].adapt(3)
            .next[group][1].adapt(3)
        }
    }
}

internal struct ScanOrder
{
    order:  [16] u8
    totals: [16] u32
}

internal impl ScanOrder
{
    mtd reset(vertical: bool)
    {
        const Horizontal: [16] u8 = [0, 4, 1, 5, 8, 2, 9, 6, 12, 3, 10, 13, 7, 14, 11, 15]
        const Vertical:   [16] u8 = [0, 1, 2, 5, 4, 3, 6, 9, 8, 7, 12, 15, 13, 10, 11, 14]
        .order = vertical ? Vertical : Horizontal
        .resetTotals()
    }

    mtd resetTotals()
    {
        for index in 1 until 16
        {
            .totals[index] = cast(u32, (17 - index) * 2)
        }
    }

    #[Swag.Inline]
    mtd place(dest: *[16]s64, index: u32, value: s64)
    {
        let slot = .order[index]
        dest[][slot] = value
        let updatedTotal = .totals[index] + 1
        .totals[index] = updatedTotal
        if index > 1 and updatedTotal > .totals[index - 1]
        {
            .totals[index]     = .totals[index - 1]
            .order[index]      = .order[index - 1]
            .totals[index - 1] = updatedTotal
            .order[index - 1]  = slot
        }
    }
}
