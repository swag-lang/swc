#global #[Swag.StrictSafety]
#global private

using Swag, Math

// The wide aliases name the 32-byte '#simd' types.
#test
{
    var native: #simd [16] u16
    var named:  Simd.U16x16
    Swag.require(#typeof(named) == #typeof(native))
    Swag.require(#sizeof(Simd.F32x8) == 32 and #sizeof(Simd.F64x4) == 32)
}

// Wide loads and stores move thirty-two unaligned bytes; halves and joins move between widths.
#test
{
    var source: [33] u8
    for i in 33
    {
        source[i] = cast(u8, i)
    }

    var v: Simd.U8x32
    #[Swag.Trusted("The array has thirty three bytes, so thirty two follow the second one")]
    {
        v = Simd.loadWide(source.buffer + 1)
    }

    Swag.require(v[0] == 1 and v[31] == 32)

    var copy: [32] u8
    #[Swag.Trusted("The array has the thirty two bytes that the store writes")]
    {
        Simd.store(copy.buffer, v)
    }

    Swag.require(copy[0] == 1 and copy[31] == 32)

    let low  = Simd.lowHalf(v)
    let high = Simd.highHalf(v)
    Swag.require(low[15] == 16 and high[0] == 17)

    let again = Simd.join(high, low)
    Swag.require(again[0] == 17 and again[16] == 1)
}

// Splats fill every lane; per-lane arithmetic matches the 16-byte forms.
#test
{
    let big   = Simd.splatWide(200_u8)
    let small = Simd.splatWide(100_u8)
    Swag.require(Simd.addSaturating(big, small)[31] == 255)
    Swag.require(Simd.subSaturating(small, big)[17] == 0)
    Swag.require(Simd.average(big, small)[20] == 150)

    let values: Simd.F32x8 = [-2.5, -1.5, -0.5, 0.5, 1.5, 2.5, 4, 9]
    let rounded = Math.round(values)
    Swag.require(rounded[0] == -3 and rounded[3] == 1 and rounded[5] == 3)
    Swag.require(Math.sqrt(values)[7] == 3)
    Swag.require(Simd.sum(values) == 13)
    Swag.require(Simd.minimum(values) == -2.5 and Simd.maximum(values) == 9)
}

// Packing and widening work within each 16-byte half; the one-vector forms keep lane order.
#test
{
    var words: [16] s16
    for i in 16
    {
        words[i] = cast(s16, i) * 20 - 40
    }

    let packed = Simd.packUnsigned(cast(Simd.S16x16, words))
    for i in 16
    {
        Swag.require(packed[i] == cast(u8, Math.clamp(words[i], 0_s16, 255_s16)))
    }

    var bytes: [16] u8
    for i in 16
    {
        bytes[i] = cast(u8, i * 16 + 3)
    }

    let widened = Simd.widen(cast(Simd.U8x16, bytes))
    for i in 16
    {
        Swag.require(widened[i] == bytes[i])
    }

    let wide  = Simd.join(cast(Simd.U8x16, bytes), cast(Simd.U8x16, bytes))
    let lower = Simd.widenLow(wide)
    Swag.require(lower[0] == bytes[0] and lower[7] == bytes[7] and lower[8] == bytes[0])
}

// Lane permutations cross the halves, and masks report every lane.
#test
{
    let value:   Simd.U64x4 = [10, 20, 30, 40]
    let pattern: Simd.U64x4 = [3, 2, 1, 0]
    let reversed = Simd.permute(value, pattern)
    Swag.require(reversed[0] == 40 and reversed[3] == 10)

    let other: Simd.U64x4 = [50, 60, 70, 80]
    let mixed = Simd.permute2(value, other, pattern + 2)
    Swag.require(mixed[0] == 60 and mixed[1] == 50 and mixed[2] == 40)

    let left:  Simd.U32x8 = [1, 2, 3, 4, 5, 6, 7, 8]
    let right: Simd.U32x8 = [1, 0, 3, 0, 5, 0, 7, 9]
    let equal = left == right
    Swag.require(Simd.bitmask(equal) == 0b0101_0101)
    Swag.require(Simd.countTrue(equal) == 4)
    Swag.require(Simd.anyTrue(equal) and not Simd.allTrue(equal))
}

// A gather reads eight indices; the absolute-difference sum covers all thirty-two bytes.
#test
{
    var table: [20] s32
    for i in 20
    {
        table[i] = cast(s32, i * i)
    }

    let indices:  Simd.U32x8 = [19, 0, 4, 4, 9, 1, 2, 3]
    var gathered: Simd.S32x8
    #[Swag.Trusted("The table has twenty numbers, and no index is above nineteen")]
    {
        gathered = Simd.gather(table.buffer, indices)
    }

    Swag.require(gathered[0] == 361 and gathered[4] == 81 and gathered[7] == 9)

    let ones  = Simd.splatWide(1_u8)
    let fours = Simd.splatWide(4_u8)
    Swag.require(Simd.sumAbsoluteDifferences(ones, fours) == 96)
    Swag.require(Simd.sumWide(fours) == 128)
}

// Rounding never gives the upper end, which the interval excludes.
#test
{
    let single = Math.wrap(Simd.splatWide(-1e-9_f32), Simd.splatWide(0_f32), Simd.splatWide(1_f32))
    let double = Math.wrap(Simd.splatWide(-1e-20_f64), Simd.splatWide(0_f64), Simd.splatWide(1_f64))
    Swag.require(single[0] == 0 and single[7] == 0)
    Swag.require(double[0] == 0 and double[3] == 0)
}

// Every lane rounds as a number does, next to one half and where the numbers have no fraction left.
#test
{
    let singles: [?] Simd.F32x8 = [[0.49999997, 8_388_609, -8_388_609, -0.49999997, 2.5, -2.5, 16_777_215, -3.25]]
    let doubles: [?] Simd.F64x4 = [[0.49999999999999994, 4_503_599_627_370_497, -4_503_599_627_370_497, -2.5]]
    for values in singles
    {
        let rounded = Math.round(values)
        for lane in 8
        {
            Swag.require(rounded[lane] == Math.round(values[lane]))
        }
    }

    for values in doubles
    {
        let rounded = Math.round(values)
        for lane in 4
        {
            Swag.require(rounded[lane] == Math.round(values[lane]))
        }
    }
}
