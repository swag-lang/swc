//! Format: Complex Fourier transforms of composite lengths.
//! Supported: Lengths of 15 times a power of two, of two signals at once.
//! Not supported: Other lengths, and the inverse direction.
//! Role: This file owns the transform under the blocks of 120, 240, 480 and 960 samples that Opus and AAC have.
//
#global #[Swag.StrictSafety]
#global internal

using Core, Core.Math

// A forward Fourier transform of 15 times a power of two points. Decimation in time puts all
// five-point butterflies first, then the three-point butterflies and the radix-two stages.
struct CompositeFft
{
    n:      u32
    cosine: Array!{f32}
    sine:   Array!{f32}
    order:  Array!{u32}
}

impl CompositeFft
{
    func create(n: u32)->CompositeFft
        where never locks
    {
        var result: #returntype
        result.n = n
        result.cosine.resize(n)
        result.sine.resize(n)
        result.order.resize(n)

        let binarySize = n / 15
        for k in n
        {
            let angle = -2.0 * Math.ConstF64.Pi * cast(f64, k) / cast(f64, n)
            result.cosine[k] = cast(f32, Math.cos(angle))
            result.sine[k]   = cast(f32, Math.sin(angle))

            // Reverse the binary digits, then place the mixed-radix digits at the low end.
            var bits     = k % binarySize
            var reversed = 0_u32
            var width    = binarySize
            while width > 1
            {
                reversed = (reversed << 1) | (bits & 1)
                bits     >>= 1
                width    >>= 1
            }

            let mixed = k / binarySize
            result.order[k] = reversed * 15 + (mixed % 3) * 5 + mixed / 3
        }

        return result
    }

    // A packed point keeps its real and imaginary components in the first two lanes.
    // Multiplication by i exchanges the components and flips the new real component's sign.
    #[Swag.Inline]
    func quarterTurn(point: Simd.F32x4)->Simd.F32x4
    {
        const Swap = cast(Simd.U32x4, [1_u32, 0, 3, 2])
        const Sign = cast(Simd.U32x4, [0x8000_0000_u32, 0, 0x8000_0000, 0])
        let exchanged = Swag.vecShuffle(point, Swap)
        return cast #bit(Simd.F32x4, (cast #bit(Simd.U32x4, exchanged) ^ Sign))
    }

    #[Swag.Inline]
    func rotate(point: Simd.F32x4, cosine, sine: f32)->Simd.F32x4
        => point * cosine + quarterTurn(point) * sine

    // The input is already in the digit-reversed order stored in `.order`.
    mtd const transform(points: [..] Simd.F32x4)
    {
        const Cos72  = 0.30901699437494745_f32
        const Cos144 = -0.80901699437494734_f32
        const Sin72  = 0.95105651629515353_f32
        const Sin144 = 0.58778525229247324_f32
        const Sin120 = 0.86602540378443865_f32

        // Pair conjugate weights so the two outputs share each sum and difference.
        for group in .n / 5
        {
            let p      = points[group * 5 to]
            let sum14  = p[1] + p[4]
            let sum23  = p[2] + p[3]
            let diff14 = p[1] - p[4]
            let diff23 = p[2] - p[3]
            let a      = p[0] + Cos72 * sum14 + Cos144 * sum23
            let b      = p[0] + Cos144 * sum14 + Cos72 * sum23
            let c      = Sin72 * diff14 + Sin144 * diff23
            let d      = Sin144 * diff14 - Sin72 * diff23
            let ci     = quarterTurn(c)
            let di     = quarterTurn(d)
            p[0] = p[0] + sum14 + sum23
            p[1] = a - ci
            p[2] = b - di
            p[3] = b + di
            p[4] = a + ci
        }

        // Rotate the three five-point transforms into their fifteen-point group.
        let cosine = .cosine.toSlice()
        let sine   = .sine.toSlice()
        let radixThreeGroups = .n / 15
        for group in radixThreeGroups
        {
            let p = points[group * 15 to]
            for k in 5
            {
                let index = k * radixThreeGroups
                let b     = rotate(p[k + 5], cosine[index], sine[index])
                let c     = rotate(p[k + 10], cosine[2 * index], sine[2 * index])
                let sum   = b + c
                let mid   = p[k] - 0.5 * sum
                let diff  = b - c
                let cross = quarterTurn(diff) * Sin120
                p[k]      += sum
                p[k + 5]  = mid - cross
                p[k + 10] = mid + cross
            }
        }

        // The remaining stages double the transformed span at each step.
        var width  = 15_u32
        var groups = .n / 30
        while width < .n
        {
            for group in groups
            {
                let even = points[group * 2 * width to]
                let odd  = even[width to]
                for k in width
                {
                    let a     = even[k]
                    let index = k * groups
                    let b     = rotate(odd[k], cosine[index], sine[index])
                    even[k] = a + b
                    odd[k]  = a - b
                }
            }

            width  *= 2
            groups /= 2
        }
    }
}
