//! Format: AV1 directional enhancement filter.
//! Role: Finds the direction of a block of eight by eight luma samples and removes ringing along it.
//
#global namespace Av1
#global internal

using Core, Core.Math

struct BlockDirection
{
    direction: u32     // From 0 to 7, by steps of 22.5 degrees from the one that rises at 45.
    variance:  u32     // How far this direction stands out, 0 when none does.
}

// The sides of a block whose neighbouring samples belong to the frame.
#[Swag.EnumFlags]
enum BlockSides: u8
{
    Left
    Right
    Top
    Bottom
}

// Measures an eight by eight block of luma.
func findDirection!{T}(samples: [*] const T, stride, bitDepth: u32)->BlockDirection
{
    // The sums of a direction and of the one across it lie in both halves of a vector. Each row adds
    // itself, or the sums of its pairs, at the place its lines have reached: backwards for those that
    // rise to the left.
    const Backwards: Simd.U16x8 = [7, 6, 5, 4, 3, 2, 1, 0]
    const Swapped:   Simd.U16x8 = [3, 2, 1, 0, 7, 6, 5, 4]
    var whole: [2, 24] s16
    var pairs: [4, 16] s16
    var down  = Simd.splat(0_s16)
    var costs: [8] u32
    var level = 0_u32
    for row in 8_u32
    {
        #[Swag.Inline]
        func add(sums: [*] s16, values: Simd.S16x8)
        {
            Simd.store(sums, Simd.load(sums) + values)
        }

        let line     = samples + cast(u64, row) * stride
        let values   = (Simd.lowHalf(loadLanes!{T}(line, 8)) >> (bitDepth - 8)) - 128
        let reversed = Simd.permute(values, Backwards)
        let sums     = Simd.mulAddPairs(values, Simd.splat(1_s16))
        let two      = Simd.packSigned(sums, Simd.splat(0_s32))
        let back     = Simd.permute(two, Swapped)
        down += values
        add(whole.buffer + row, values)
        add(whole.buffer + 24 + row, reversed)
        add(pairs.buffer + row, two)
        add(pairs.buffer + 16 + row, back)
        add(pairs.buffer + 32 + 3 - row / 2, values)
        add(pairs.buffer + 48 + row / 2, values)
        let total = Simd.sum(sums)
        level += cast(u32, total * total)
    }

    // 840 divided by the number of samples on each line.
    const Whole:   [2] Simd.S32x8 = [[840, 420, 280, 210, 168, 140, 120, 105], [120, 140, 168, 210, 280, 420, 840, 0]]
    const Partial: [2] Simd.S32x8 = [[420, 210, 140, 105, 105, 105, 105, 105], [140, 210, 420, 0, 0, 0, 0, 0]]

    #[Swag.Inline]
    func weigh(sums: [*] const s16, shares: [2] Simd.S32x8)->u32
    {
        let low  = Simd.widen(Simd.load(sums))
        let high = Simd.widen(Simd.load(sums + 8))
        return cast(u32, Simd.sum(low * low * shares[0] + high * high * shares[1]))
    }

    costs[0] = weigh(whole.buffer, Whole)
    costs[2] = level * 105
    costs[4] = weigh(whole.buffer + 24, Whole)
    costs[6] = cast(u32, Simd.sum(Simd.mulAddPairs(down, down))) * 105
    for half in 4_u32
    {
        costs[2 * half + 1] = weigh(pairs.buffer + half * 16, Partial)
    }

    var best = 0_u32
    for index in 1_u32 until 8
    {
        if costs[index] > costs[best]
        {
            best = index
        }
    }

    return {direction: best, variance: (costs[best] - costs[(best + 4) & 7]) >> 10}
}

// The primary strength of a luma block, which grows with the variance of its direction.
func adjustLumaStrength(strength, variance: u32)->u32
{
    if not variance
    {
        return 0
    }

    let level = variance >> 6
    let steps = level ? min(31 - Swag.leadingZeros(level), 12_u32) : 0_u32
    return (strength * (4 + steps) + 8) >> 4
}

// The direction a chroma block follows for the direction of its luma.
func chromaDirection(direction, subsamplingX, subsamplingY: u32)->u32
{
    const Wide: [8] u8 = [7, 0, 2, 4, 5, 6, 6, 6]
    const Tall: [8] u8 = [1, 2, 2, 2, 3, 4, 6, 0]
    if subsamplingX == subsamplingY
    {
        return direction
    }

    return subsamplingX ? Wide[direction] : Tall[direction]
}

// The words around a block in filtering: twelve in rows of sixteen. Samples that are not known hold a
// value too far from the others to weigh anything.
private const PaddedRow: u32 = 16
private const FarSample: s16 = 30000

private struct TapGroup
{
    sum:     Simd.S16x16
    lowest:  Simd.S16x16
    highest: Simd.S16x16
}

private struct Strength
{
    value: Simd.U16x16
    shift: u32
}

private func strengthOf(value, damping: u32)->Strength
{
    let log = value ? 31 - Swag.leadingZeros(value) : 0_u32
    return {Simd.splatWide(cast(u16, value)), damping > log ? damping - log : 0_u32}
}

// Sixteen words of a block as wide as `Width`, from as many rows as it takes.
#[Swag.Inline]
private func loadBlock!{Width: u32}(source: [*] const s16)->Simd.S16x16
{
    #static if Width == 8
    {
        return Simd.join(Simd.load(source), Simd.load(source + PaddedRow))
    }
    else
    {
        let rows: Simd.U64x4 = [cast([*] const u64, source)[0], cast([*] const u64, source + PaddedRow)[0],
                                cast([*] const u64, source + 2 * PaddedRow)[0], cast([*] const u64, source + 3 * PaddedRow)[0]]
        return cast #bit(Simd.S16x16, rows)
    }
}

// Accounts for the two samples `offset` away from each one of `center`.
#[Swag.Inline]
private func addTaps!{Width: u32, Bounded: bool}(group: *TapGroup, source: [*] const s16, center: Simd.S16x16, offset: s32, strength: Strength, weight: s16)
{
    #[Swag.Inline]
    func constrain(sample, center: Simd.S16x16, strength: Strength)->Simd.S16x16
    {
        let difference = sample - center
        let sign       = difference >> 15
        let magnitude  = cast #bit(Simd.U16x16, abs(difference))
        let limited    = min(magnitude, Simd.subSaturating(strength.value, magnitude >> strength.shift))
        return (cast #bit(Simd.S16x16, limited) ^ sign) - sign
    }

    let after  = loadBlock!{Width}(source + offset)
    let before = loadBlock!{Width}(source - offset)
    group.sum += (constrain(after, center, strength) + constrain(before, center, strength)) * weight
    #static if Bounded
    {
        let far = Simd.splatWide(FarSample)
        let low = Simd.splatWide(0_s16)
        group.lowest  = min(group.lowest, min(after, before))
        group.highest = max(group.highest, max(Simd.select(after == far, low, after), Simd.select(before == far, low, before)))
    }
}

private func filterPadded!{T, Width: u32, Primary: bool, Secondary: bool}(destination: [*] T, stride: u32, source: [*] const s16, height, primary, secondary, damping, direction, bitDepth: u32)
{
    // From a sample to both next ones along a direction, by the direction.
    const Row = cast(s32, PaddedRow)
    const Steps: [8, 2] s32 = [
        [1 - Row, 2 - 2 * Row], [1, 2 - Row], [1, 2], [1, 2 + Row],
        [1 + Row, 2 + 2 * Row], [Row, 1 + 2 * Row], [Row, 2 * Row], [Row, 2 * Row - 1]]
    const Bounded = Primary and Secondary
    const Rows    = 16 / Width
    let along = strengthOf(primary, damping)
    let aside = strengthOf(secondary, damping)
    let heavy = (primary >> (bitDepth - 8)) & 1
    for turn in height / Rows
    {
        let row    = turn * Rows
        let start  = source + row * PaddedRow
        let center = loadBlock!{Width}(start)
        var group  = TapGroup{Simd.splatWide(0_s16), center, center}
        #static if Primary
        {
            addTaps!{Width, Bounded}(ref group, start, center, Steps[direction, 0], along, heavy ? 3 : 4)
            addTaps!{Width, Bounded}(ref group, start, center, Steps[direction, 1], along, heavy ? 3 : 2)
        }

        #static if Secondary
        {
            let left  = (direction + 6) & 7
            let right = (direction + 2) & 7
            addTaps!{Width, Bounded}(ref group, start, center, Steps[left, 0], aside, 2)
            addTaps!{Width, Bounded}(ref group, start, center, Steps[right, 0], aside, 2)
            addTaps!{Width, Bounded}(ref group, start, center, Steps[left, 1], aside, 1)
            addTaps!{Width, Bounded}(ref group, start, center, Steps[right, 1], aside, 1)
        }

        var value = center + ((group.sum + (group.sum >> 15) + 8) >> 4)
        #static if Bounded
        {
            value = max(min(value, group.highest), group.lowest)
        }

        let output = destination + cast(u64, row) * stride
        #static if T == u8
        {
            let bytes = Simd.packUnsigned(value)
            #static if Width == 8
            {
                let halves = cast #bit(Simd.U64x2, bytes)
                cast([*] u64, output)[0] = halves[0]
                cast([*] u64, output + stride)[0] = halves[1]
            }
            else
            {
                let quarters = cast #bit(Simd.U32x4, bytes)
                for index in 4_u32
                {
                    cast([*] u32, output + index * stride)[0] = quarters[index]
                }
            }
        }
        else
        {
            #static if Width == 8
            {
                Simd.store(output, cast #bit(Simd.U16x8, Simd.lowHalf(value)))
                Simd.store(output + stride, cast #bit(Simd.U16x8, Simd.highHalf(value)))
            }
            else
            {
                let quarters = cast #bit(Simd.U64x4, value)
                for index in 4_u32
                {
                    cast([*] u64, output + index * stride)[0] = quarters[index]
                }
            }
        }
    }
}

// Copies a block with the two samples on each of its known sides.
private func padBlock!{T, Width: u32}(padded: [*] s16, source: [*] const T, sourceStride, height: u32, sides: BlockSides)
{
    #[Swag.Inline]
    func copyWords!{Count: u32}(output: [*] s16, input: [*] const T)
    {
        #static if T == u8
        {
            #static if Count == 8
            {
                Simd.store(output, cast #bit(Simd.S16x8, Simd.widenLow(cast #bit(Simd.U8x16, Simd.splat(cast([*] const u64, input)[0])))))
            }
            else if Count == 4
            {
                cast([*] u64, output)[0] = cast #bit(Simd.U64x2, Simd.widenLow(cast #bit(Simd.U8x16, Simd.splat(cast([*] const u32, input)[0]))))[0]
            }
            else
            {
                output[0] = input[0]
                output[1] = input[1]
            }
        }
        else
        {
            #static if Count == 8
            {
                Simd.store(output, cast #bit(Simd.S16x8, Simd.load(input)))
            }
            else if Count == 4
            {
                cast([*] u64, output)[0] = cast([*] const u64, input)[0]
            }
            else
            {
                cast([*] u32, output)[0] = cast([*] const u32, input)[0]
            }
        }
    }

    const Far: u32 = 30000 * 65537
    for row in height + 4
    {
        let output = padded + row * PaddedRow
        if row < 2 and not (sides & .Top) or row >= height + 2 and not (sides & .Bottom)
        {
            Simd.store(output, Simd.splatWide(FarSample))
            continue
        }

        let input = source + (cast(s64, row) - 2) * sourceStride
        copyWords!{Width}(output + 2, input)
        if sides & .Left
        {
            copyWords!{2}(output, input - 2)
        }
        else
        {
            cast([*] u32, output)[0] = Far
        }

        if sides & .Right
        {
            copyWords!{2}(output + 2 + Width, input + Width)
        }
        else
        {
            cast([*] u32, output + 2 + Width)[0] = Far
        }
    }
}

private func filterBlock!{T, Width: u32}(destination: [*] T, stride: u32, source: [*] const T, sourceStride, height, primary, secondary, damping, direction: u32, sides: BlockSides, bitDepth: u32)
{
    var padded: [PaddedRow * 12] s16
    padBlock!{T, Width}(padded.buffer, source, sourceStride, height, sides)
    let start = padded.buffer + 2 * PaddedRow + 2
    if primary and secondary
    {
        filterPadded!{T, Width, true, true}(destination, stride, start, height, primary, secondary, damping, direction, bitDepth)
    }
    else if primary
    {
        filterPadded!{T, Width, true, false}(destination, stride, start, height, primary, secondary, damping, direction, bitDepth)
    }
    else
    {
        filterPadded!{T, Width, false, true}(destination, stride, start, height, primary, secondary, damping, direction, bitDepth)
    }
}

// Filters a block of 4 or 8 samples a side from the unfiltered `source` plane to another one.
//
// `source` addresses the block; two rows and columns around it are read on its known `sides`. The
// strengths are scaled to the bit depth, the primary one by [[adjustLumaStrength]] too for luma, and
// `damping` counts the bits of the depth above 8, less one for chroma. `direction` is 0 without a
// primary strength.
func filterDirectional!{T}(destination: [*] T, stride: u32, source: [*] const T, sourceStride, width, height, primary, secondary, damping, direction: u32, sides: BlockSides, bitDepth: u32)
{
    if width == 8
    {
        filterBlock!{T, 8}(destination, stride, source, sourceStride, height, primary, secondary, damping, direction, sides, bitDepth)
    }
    else
    {
        filterBlock!{T, 4}(destination, stride, source, sourceStride, height, primary, secondary, damping, direction, sides, bitDepth)
    }
}
