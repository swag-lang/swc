#global #[Swag.StrictSafety]

//! Run/level variable-length coding shared by lowpass and highpass bands.
#global namespace Jxr

using Swag, Core, Core.Errors, Core.Serialization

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
private const RunClass:         [15] u8     = [0, 0, 0, 0, 2, 2, 2, 1, 1, 1, 1, 0, 0, 0, 0]
private const RunBase:          [15] u32    = [1, 2, 3, 5, 7, 1, 2, 3, 5, 7, 1, 2, 3, 4, 5]
private const RunBits:          [15] u32    = [0, 0, 1, 1, 3, 0, 0, 1, 1, 2, 0, 0, 0, 0, 1]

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

    #[Swag.Inline]
    mtd write!{First: bool}(output: *BitOutput, symbol, sign: u32)
    {
        let down = .table ? .table - 1 : 0_u32
        #static if First
        {
            let up = Math.min(3_u32, .table)
            output.codeWithSuffix(FirstCodes[.table][symbol], sign, 1)
            .lower += FirstDelta[down][symbol]
            .upper += FirstDelta[up][symbol]
        }
        else
        {
            let up = Math.min(2_u32, .table)
            output.codeWithSuffix(NextCodes[.table][symbol], sign, 1)
            .lower += NextDelta[down][symbol]
            .upper += NextDelta[up][symbol]
        }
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

    let symbol = (readVlc!{4}(input, RunLookup)) + 5 * RunClass[maxRun]
    let run    = RunBase[symbol] + (input.entropy(RunBits[symbol]))
    if run > maxRun
    {
        fail InvalidFormatError{"JPEG XR run exceeds its transform block"}
    }

    return run
}

private func writeRun(output: *BitOutput, run, maxRun: u32)
{
    if maxRun < 5
    {
        let terminated = run < maxRun
        output.put(terminated ? 1_u32 : 0_u32, terminated ? run : run - 1)
        return
    }

    let first = cast(u32, RunClass[maxRun]) * 5
    for symbol in 5
    {
        let base = RunBase[first + symbol]
        let size = RunBits[first + symbol]
        if run >= base and run < base + (1_u32 << size)
        {
            output.codeWithSuffix(RunCodes[symbol], run - base, size)
            return
        }
    }
}

#[Swag.Inline]
private func encoderSlot!{Adaptive: bool}(scan: maybe *const ScanOrder, index: u32)->u32
{
    #static if Adaptive
    {
        return (unwrap scan).order[index]
    }
    else
    {
        discard scan
        return index
    }
}

private func nextOccupied!{Adaptive: bool}(scan: maybe *const ScanOrder, values: *const ([16]s64), start: u32)->u32
{
    for index in start until 16
    {
        if (deref values)[encoderSlot!{Adaptive}(scan, cast(u32, index))]
        {
            return cast(u32, index)
        }
    }

    return 16
}

private func followingCode(current, next: u32)->u32 => next == 16 ? 0_u32 : next == current + 1 ? 1_u32 : 2_u32

#[Swag.Inline]
private func signedCoefficient!{Value}(magnitude: u32, negative: bool, step, bound: s64)->Value fail
{
    #static if Value == s32
    {
        if magnitude > bound
        {
            fail InvalidFormatError{"JPEG XR highpass coefficient exceeds the supported range"}
        }

        let level = cast(s32, cast(s64, magnitude) * step)
        return negative ? -level : level
    }
    else
    {
        discard step
        discard bound
        return negative ? -cast(s64, magnitude) : cast(s64, magnitude)
    }
}

internal impl RunLevels
{
    mtd decode!{Adaptive: bool, Value = s64}(input: *BitInput, group, start: u32, scan: maybe *ScanOrder, values: *[16]Value, step = 1_s64, bound = 0x7FFFFFFF_s64)->u32 fail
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

        let value = try signedCoefficient!{Value}(level, minus, step, bound)
        #static if Adaptive
        {
            (unwrap scan).place(values, position, value)
        }
        else
        {
            discard scan
            (deref values)[position] = value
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
            let coefficient = try signedCoefficient!{Value}(magnitude, negative, step, bound)
            #static if Adaptive
            {
                (unwrap scan).place(values, position, coefficient)
            }
            else
            {
                (deref values)[position] = coefficient
            }

            position += 1
            count    += 1
        }

        return count
    }

    mtd encode!{Adaptive: bool}(output: *BitOutput, group: u32, scan: maybe *ScanOrder, values: *const ([16]s64), start = 1_u32)->u32
        where ends any ConcatBuffer.firstBucket
    {
        var current = nextOccupied!{Adaptive}(scan, values, start)
        var value   = (deref values)[encoderSlot!{Adaptive}(scan, current)]
        #static if Adaptive
        {
            (unwrap scan).record(current)
        }

        var next    = nextOccupied!{Adaptive}(scan, values, current + 1)
        var code    = followingCode(current, next)
        let large   = value < -1 or value > 1
        let first   = (code << 2) | (large ? 2_u32 : 0_u32) | (current == start ? 1_u32 : 0_u32)
        var context = first & code & 1
        .first[group].write!{true}(output, first, cast(u32, value < 0))
        if large
        {
            .magnitude[context].writeMagnitude(output, cast(u32, Math.abs(value)))
        }

        if current > start
        {
            writeRun(output, current - start, 15 - start)
        }

        var count = 1_u32
        while code
        {
            if code == 2
            {
                writeRun(output, next - current - 1, 14 - current)
            }

            current = next
            value   = (deref values)[encoderSlot!{Adaptive}(scan, current)]
            #static if Adaptive
            {
                (unwrap scan).record(current)
            }

            next = nextOccupied!{Adaptive}(scan, values, current + 1)
            code = followingCode(current, next)
            let largeNext = value < -1 or value > 1
            let symbol    = (code << 1) | (largeNext ? 1_u32 : 0_u32)
            let sign      = cast(u32, value < 0)
            if current < 14
            {
                .next[group][context].write!{false}(output, symbol, sign)
            }
            else if current == 14
            {
                output.codeWithSuffix(PenultimateCodes[symbol], sign, 1)
            }
            else
            {
                output.put((symbol << 1) | sign, 2)
            }

            context &= code
            if largeNext
            {
                .magnitude[context].writeMagnitude(output, cast(u32, Math.abs(value)))
            }

            count += 1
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
    mtd place!{Value}(dest: *[16]Value, index: u32, value: Value)
    {
        (deref dest)[.order[index]] = value
        .record(index)
    }

    #[Swag.Inline]
    mtd record(index: u32)
    {
        let slot         = .order[index]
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
