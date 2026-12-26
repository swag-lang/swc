#global #[Swag.StrictSafety]

//! MSB-first output and reversible forward transform for JPEG XR.
#global namespace Jxr

using Swag, Core

internal struct BitOutput
{
    #[Swag.View]
    output:  *ConcatBuffer
    staging: [4096]u8
    written: u64
    pending: u32
    word:    u64
}

internal impl BitOutput
{
    private mtd flush()
    {
        .output.addBytes(.staging[until .written], false)
        .written = 0
    }

    #[Swag.Inline]
    mtd put(value, width: u32)
        where ends any ConcatBuffer.firstBucket
    {
        .word    = (.word << width) | value
        .pending += width
        if .pending >= 32
        {
            .pending -= 32
            Slice.storeAt(.staging, .written, Math.nativeToBigEndian(cast(u32, (.word >> .pending) & 0xFFFFFFFF)))
            .written += 4
            if .written == .staging.count
            {
                .flush()
            }
        }
    }

    #[Swag.Inline]
    mtd bit(condition: bool)
        where ends any ConcatBuffer.firstBucket
    {
        .put(condition ? 1_u32 : 0_u32, 1)
    }

    #[Swag.Inline]
    mtd code(value: VlcCode)
        where ends any ConcatBuffer.firstBucket
    {
        .put(value.bits, value.size)
    }

    #[Swag.Inline]
    mtd codeWithSuffix(value: VlcCode, suffix, width: u32)
        where ends any ConcatBuffer.firstBucket
    {
        .put((cast(u32, value.bits) << width) | suffix, cast(u32, value.size) + width)
    }

    mtd align()
        where ends any ConcatBuffer.firstBucket
    {
        let padding = (8 - (.pending & 7)) & 7
        .put(0, padding)
    }

    mtd finish()
        where ends any ConcatBuffer.firstBucket
    {
        .align()
        while .pending
        {
            .pending -= 8
            .staging[.written] = cast(u8, (.word >> .pending) & 255)
            .written += 1
        }

        .flush()
    }
}

#[Swag.Inline]
private func undoOdd(samples: *[16]s64, i, j, k, l: u64)
{
    var a = (deref samples)[i] + (deref samples)[l]
    var b = (deref samples)[j] - (deref samples)[k]
    var c = (deref samples)[k] + ((b + 1) >> 1)
    var d = ((a + 1) >> 1) - (deref samples)[l]
    d                  -= (3 * c + 4) >> 3
    c                  += (3 * d + 4) >> 3
    b                  -= (3 * a + 4) >> 3
    a                  += (3 * b + 4) >> 3
    c                  -= (a + 1) >> 1
    d                  += b >> 1
    (deref samples)[i] = a + c
    (deref samples)[j] = b - d
    (deref samples)[k] = c
    (deref samples)[l] = d
}

#[Swag.Inline]
private func undoOddOdd(samples: *[16]s64)
{
    let pairA = (deref samples)[15] + (deref samples)[10]
    let pairB = (deref samples)[11] - (deref samples)[14]
    let halfA = pairA >> 1
    let halfB = pairB >> 1
    var a     = (deref samples)[10] - halfA
    var b     = -(deref samples)[11] + halfB
    a                   += (b * 3 + 4) >> 3
    b                   -= (a * 3 + 3) >> 2
    a                   += (b * 3 + 3) >> 3
    a                   += halfA
    b                   -= halfB
    (deref samples)[10] = a
    (deref samples)[11] = b
    (deref samples)[14] = b + pairB
    (deref samples)[15] = pairA - a
}

#[Swag.Inline]
private func liftDc(a, b, c, d, round: s64)->s64
{
    let sum = a + d
    return sum + c - ((sum - b + c + round) >> 1)
}

#[Swag.Inline]
internal func forwardDc4x4(input: *const ([16]s64))->s64
{
    let a = liftDc((deref input)[0], (deref input)[3], (deref input)[12], (deref input)[15], 0)
    let b = liftDc((deref input)[1], (deref input)[2], (deref input)[13], (deref input)[14], 0)
    let c = liftDc((deref input)[4], (deref input)[7], (deref input)[8], (deref input)[11], 0)
    let d = liftDc((deref input)[5], (deref input)[6], (deref input)[9], (deref input)[10], 0)
    return liftDc(a, b, c, d, 1)
}

internal func forward4x4(input: *[16]s64)->[16]s64
{
    liftEven(input, 0, 3, 12, 15, 0)
    liftEven(input, 5, 6, 9, 10, 0)
    liftEven(input, 1, 2, 13, 14, 0)
    liftEven(input, 4, 7, 8, 11, 0)
    liftEven(input, 0, 1, 4, 5, 1)
    undoOdd(input, 2, 3, 6, 7)
    undoOdd(input, 8, 12, 9, 13)
    undoOddOdd(input)

    var coefficients: [16]s64
    for index in TransformOrder.count
    {
        coefficients[index] = (deref input)[TransformOrder[index]]
    }

    return coefficients
}

internal func forwardChromaLow(values: *[16]s64, rows: u32)
{
    let first = (deref values)[1]
    (deref values)[1] = (deref values)[2]
    (deref values)[2] = first
    liftEven(values, 0, 1, 2, 3, 0)
    if rows == 4
    {
        let second = (deref values)[5]
        (deref values)[5] = (deref values)[6]
        (deref values)[6] = second
        liftEven(values, 4, 6, 5, 7, 0)
        (deref values)[4] -= (deref values)[0]
        (deref values)[0] += ((deref values)[4] + 1) >> 1
    }
}
