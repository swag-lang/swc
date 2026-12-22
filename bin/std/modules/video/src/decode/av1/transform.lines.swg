//! Format: AV1 inverse transforms.
//! Role: The butterflies of each transform, written out for the lines that hold coefficients.
//
#global namespace Av1
#global internal

using Core, Core.Math

// The range the format clamps the sums of a pass to. Words saturate instead.
struct LaneLimits
{
    low:  Simd.S32x8
    high: Simd.S32x8
}

#[Swag.Inline]
func addLanes!{V}(first, second: V, limits: *const LaneLimits)->V
{
    #static if V == Simd.S32x8
    {
        return max(min(first + second, limits.high), limits.low)
    }
    else
    {
        return Simd.addSaturating(first, second)
    }
}

#[Swag.Inline]
func subLanes!{V}(first, second: V, limits: *const LaneLimits)->V
{
    #static if V == Simd.S32x8
    {
        return max(min(first - second, limits.high), limits.low)
    }
    else
    {
        return Simd.subSaturating(first, second)
    }
}

#[Swag.Inline]
func splatLanes!{V}(value: s32)->V
{
    #static if V == Simd.S32x8
    {
        return Simd.splatWide(value)
    }
    else if V == Simd.S16x16
    {
        return Simd.splatWide(cast(s16, value))
    }
    else
    {
        return Simd.splat(cast(s16, value))
    }
}

#[Swag.Inline]
private func negateLanes!{V}(value: V)->V => splatLanes!{V}(0) - value

// Multiplies by a factor in units of 1 / 4096, below 1, rounding.
#[Swag.Inline]
func scaleLanes!{V, Factor: s32}(value: V)->V
{
    #static if V == Simd.S32x8
    {
        return (value * Factor + 2048) >> 12
    }
    else
    {
        return Swag.vecMulRoundQ15(value, splatLanes!{V}(Factor * 8))
    }
}

// Rounds first * A + second * B then first * C + second * D, by factors in units of 1 / 4096.
#[Swag.Inline]
private func rotateLanes!{V, A: s32, B: s32, C: s32, D: s32}(first, second: V)->[2] V
{
    #static if V == Simd.S32x8
    {
        return [(first * A + second * B + 2048) >> 12, (first * C + second * D + 2048) >> 12]
    }
    else if V == Simd.S16x16
    {
        const Upper = (A & 0xFFFF) | (B << 16)
        const Lower = (C & 0xFFFF) | (D << 16)
        let upper = cast #bit(V, Simd.splatWide(Upper))
        let lower = cast #bit(V, Simd.splatWide(Lower))
        let half  = Simd.splatWide(2048_s32)
        let low   = cast #bit(V, Simd.interleaveLow(cast #bit(Simd.U16x16, first), cast #bit(Simd.U16x16, second)))
        let high  = cast #bit(V, Simd.interleaveHigh(cast #bit(Simd.U16x16, first), cast #bit(Simd.U16x16, second)))
        return [Simd.packSigned((Simd.mulAddPairs(low, upper) + half) >> 12, (Simd.mulAddPairs(high, upper) + half) >> 12),
                Simd.packSigned((Simd.mulAddPairs(low, lower) + half) >> 12, (Simd.mulAddPairs(high, lower) + half) >> 12)]
    }
    else
    {
        const Upper = (A & 0xFFFF) | (B << 16)
        const Lower = (C & 0xFFFF) | (D << 16)
        let upper = cast #bit(V, Simd.splat(Upper))
        let lower = cast #bit(V, Simd.splat(Lower))
        let half  = Simd.splat(2048_s32)
        let low   = cast #bit(V, Simd.interleaveLow(cast #bit(Simd.U16x8, first), cast #bit(Simd.U16x8, second)))
        let high  = cast #bit(V, Simd.interleaveHigh(cast #bit(Simd.U16x8, first), cast #bit(Simd.U16x8, second)))
        return [Simd.packSigned((Simd.mulAddPairs(low, upper) + half) >> 12, (Simd.mulAddPairs(high, upper) + half) >> 12),
                Simd.packSigned((Simd.mulAddPairs(low, lower) + half) >> 12, (Simd.mulAddPairs(high, lower) + half) >> 12)]
    }
}

// The odd half of a cosine transform of the lines `step` apart, of which the first ones named hold
// coefficients. The last line of the transform takes the first result away.
private func dctLines4Of4!{V}(at: [*] const V, step: u32, limits: *const LaneLimits)->[4] V
{
    let v0 = rotateLanes!{V, 2896, -2896, 2896, 2896}(at[0], at[2 * step])
    let v1 = rotateLanes!{V, 1567, -3784, 3784, 1567}(at[step], at[3 * step])
    let v2 = addLanes!{V}(v0[1], v1[1], limits)
    let v3 = subLanes!{V}(v0[1], v1[1], limits)
    let v4 = addLanes!{V}(v0[0], v1[0], limits)
    let v5 = subLanes!{V}(v0[0], v1[0], limits)
    return [v2, v4, v5, v3]
}

private func dctLines4Of2!{V}(at: [*] const V, step: u32, limits: *const LaneLimits)->[4] V
{
    let v0 = scaleLanes!{V, 2896}(at[0])
    let v1 = scaleLanes!{V, 2896}(at[0])
    let v2 = scaleLanes!{V, 1567}(at[step])
    let v3 = scaleLanes!{V, 3784}(at[step])
    let v4 = addLanes!{V}(v1, v3, limits)
    let v5 = subLanes!{V}(v1, v3, limits)
    let v6 = addLanes!{V}(v0, v2, limits)
    let v7 = subLanes!{V}(v0, v2, limits)
    return [v4, v6, v7, v5]
}

private func oddLines8Of8!{V}(at: [*] const V, step: u32, limits: *const LaneLimits)->[4] V
{
    let v0 = rotateLanes!{V, 799, -4017, 4017, 799}(at[step], at[7 * step])
    let v1 = rotateLanes!{V, 3406, -2276, 2276, 3406}(at[5 * step], at[3 * step])
    let v2 = addLanes!{V}(v0[0], v1[0], limits)
    let v3 = subLanes!{V}(v0[0], v1[0], limits)
    let v4 = addLanes!{V}(v1[1], v0[1], limits)
    let v5 = subLanes!{V}(v0[1], v1[1], limits)
    let v6 = rotateLanes!{V, 2896, -2896, 2896, 2896}(v5, v3)
    return [v4, v6[1], v6[0], v2]
}

private func oddLines8Of4!{V}(at: [*] const V, step: u32, limits: *const LaneLimits)->[4] V
{
    let v0 = scaleLanes!{V, 799}(at[step])
    let v1 = scaleLanes!{V, 4017}(at[step])
    let v2 = scaleLanes!{V, -2276}(at[3 * step])
    let v3 = scaleLanes!{V, 3406}(at[3 * step])
    let v4 = addLanes!{V}(v0, v2, limits)
    let v5 = subLanes!{V}(v0, v2, limits)
    let v6 = addLanes!{V}(v3, v1, limits)
    let v7 = subLanes!{V}(v1, v3, limits)
    let v8 = rotateLanes!{V, 2896, -2896, 2896, 2896}(v7, v5)
    return [v6, v8[1], v8[0], v4]
}

private func oddLines8Of2!{V}(at: [*] const V, step: u32, limits: *const LaneLimits)->[4] V
{
    let v0 = scaleLanes!{V, 799}(at[step])
    let v1 = scaleLanes!{V, 4017}(at[step])
    let v2 = rotateLanes!{V, 2896, -2896, 2896, 2896}(v1, v0)
    return [v1, v2[1], v2[0], v0]
}

private func oddLines16Of16!{V}(at: [*] const V, step: u32, limits: *const LaneLimits)->[8] V
{
    let v0  = rotateLanes!{V, 401, -4076, 4076, 401}(at[step], at[15 * step])
    let v1  = rotateLanes!{V, 3166, -2598, 2598, 3166}(at[9 * step], at[7 * step])
    let v2  = rotateLanes!{V, 1931, -3612, 3612, 1931}(at[5 * step], at[11 * step])
    let v3  = rotateLanes!{V, 3920, -1189, 1189, 3920}(at[13 * step], at[3 * step])
    let v4  = addLanes!{V}(v0[0], v1[0], limits)
    let v5  = subLanes!{V}(v0[0], v1[0], limits)
    let v6  = addLanes!{V}(v2[0], v3[0], limits)
    let v7  = subLanes!{V}(v3[0], v2[0], limits)
    let v8  = addLanes!{V}(v3[1], v2[1], limits)
    let v9  = subLanes!{V}(v3[1], v2[1], limits)
    let v10 = addLanes!{V}(v1[1], v0[1], limits)
    let v11 = subLanes!{V}(v0[1], v1[1], limits)
    let v12 = rotateLanes!{V, 1567, -3784, 3784, 1567}(v11, v5)
    let v13 = rotateLanes!{V, -3784, -1567, 1567, -3784}(v9, v7)
    let v14 = addLanes!{V}(v4, v6, limits)
    let v15 = subLanes!{V}(v4, v6, limits)
    let v16 = addLanes!{V}(v12[0], v13[0], limits)
    let v17 = subLanes!{V}(v12[0], v13[0], limits)
    let v18 = addLanes!{V}(v8, v10, limits)
    let v19 = subLanes!{V}(v10, v8, limits)
    let v20 = addLanes!{V}(v13[1], v12[1], limits)
    let v21 = subLanes!{V}(v12[1], v13[1], limits)
    let v22 = rotateLanes!{V, 2896, -2896, 2896, 2896}(v21, v17)
    let v23 = rotateLanes!{V, 2896, -2896, 2896, 2896}(v19, v15)
    return [v18, v20, v22[1], v23[1], v23[0], v22[0], v16, v14]
}

private func oddLines16Of8!{V}(at: [*] const V, step: u32, limits: *const LaneLimits)->[8] V
{
    let v0  = scaleLanes!{V, 401}(at[step])
    let v1  = scaleLanes!{V, 4076}(at[step])
    let v2  = scaleLanes!{V, -2598}(at[7 * step])
    let v3  = scaleLanes!{V, 3166}(at[7 * step])
    let v4  = scaleLanes!{V, 1931}(at[5 * step])
    let v5  = scaleLanes!{V, 3612}(at[5 * step])
    let v6  = scaleLanes!{V, -1189}(at[3 * step])
    let v7  = scaleLanes!{V, 3920}(at[3 * step])
    let v8  = addLanes!{V}(v0, v2, limits)
    let v9  = subLanes!{V}(v0, v2, limits)
    let v10 = addLanes!{V}(v4, v6, limits)
    let v11 = subLanes!{V}(v6, v4, limits)
    let v12 = addLanes!{V}(v7, v5, limits)
    let v13 = subLanes!{V}(v7, v5, limits)
    let v14 = addLanes!{V}(v3, v1, limits)
    let v15 = subLanes!{V}(v1, v3, limits)
    let v16 = rotateLanes!{V, 1567, -3784, 3784, 1567}(v15, v9)
    let v17 = rotateLanes!{V, -3784, -1567, 1567, -3784}(v13, v11)
    let v18 = addLanes!{V}(v8, v10, limits)
    let v19 = subLanes!{V}(v8, v10, limits)
    let v20 = addLanes!{V}(v16[0], v17[0], limits)
    let v21 = subLanes!{V}(v16[0], v17[0], limits)
    let v22 = addLanes!{V}(v12, v14, limits)
    let v23 = subLanes!{V}(v14, v12, limits)
    let v24 = addLanes!{V}(v17[1], v16[1], limits)
    let v25 = subLanes!{V}(v16[1], v17[1], limits)
    let v26 = rotateLanes!{V, 2896, -2896, 2896, 2896}(v25, v21)
    let v27 = rotateLanes!{V, 2896, -2896, 2896, 2896}(v23, v19)
    return [v22, v24, v26[1], v27[1], v27[0], v26[0], v20, v18]
}

private func oddLines16Of4!{V}(at: [*] const V, step: u32, limits: *const LaneLimits)->[8] V
{
    let v0  = scaleLanes!{V, 401}(at[step])
    let v1  = scaleLanes!{V, 4076}(at[step])
    let v2  = scaleLanes!{V, -1189}(at[3 * step])
    let v3  = scaleLanes!{V, 3920}(at[3 * step])
    let v4  = rotateLanes!{V, 1567, -3784, 3784, 1567}(v1, v0)
    let v5  = rotateLanes!{V, -3784, -1567, 1567, -3784}(v3, v2)
    let v6  = addLanes!{V}(v0, v2, limits)
    let v7  = subLanes!{V}(v0, v2, limits)
    let v8  = addLanes!{V}(v4[0], v5[0], limits)
    let v9  = subLanes!{V}(v4[0], v5[0], limits)
    let v10 = addLanes!{V}(v3, v1, limits)
    let v11 = subLanes!{V}(v1, v3, limits)
    let v12 = addLanes!{V}(v5[1], v4[1], limits)
    let v13 = subLanes!{V}(v4[1], v5[1], limits)
    let v14 = rotateLanes!{V, 2896, -2896, 2896, 2896}(v13, v9)
    let v15 = rotateLanes!{V, 2896, -2896, 2896, 2896}(v11, v7)
    return [v10, v12, v14[1], v15[1], v15[0], v14[0], v8, v6]
}

private func oddLines16Of2!{V}(at: [*] const V, step: u32, limits: *const LaneLimits)->[8] V
{
    let v0 = scaleLanes!{V, 401}(at[step])
    let v1 = scaleLanes!{V, 4076}(at[step])
    let v2 = rotateLanes!{V, 1567, -3784, 3784, 1567}(v1, v0)
    let v3 = rotateLanes!{V, 2896, -2896, 2896, 2896}(v2[1], v2[0])
    let v4 = rotateLanes!{V, 2896, -2896, 2896, 2896}(v1, v0)
    return [v1, v2[1], v3[1], v4[1], v4[0], v3[0], v2[0], v0]
}

private func oddLines32Of32!{V}(at: [*] const V, step: u32, limits: *const LaneLimits)->[16] V
{
    let v0  = rotateLanes!{V, 201, -4091, 4091, 201}(at[step], at[31 * step])
    let v1  = rotateLanes!{V, 3035, -2751, 2751, 3035}(at[17 * step], at[15 * step])
    let v2  = rotateLanes!{V, 1751, -3703, 3703, 1751}(at[9 * step], at[23 * step])
    let v3  = rotateLanes!{V, 3857, -1380, 1380, 3857}(at[25 * step], at[7 * step])
    let v4  = rotateLanes!{V, 995, -3973, 3973, 995}(at[5 * step], at[27 * step])
    let v5  = rotateLanes!{V, 3513, -2106, 2106, 3513}(at[21 * step], at[11 * step])
    let v6  = rotateLanes!{V, 2440, -3290, 3290, 2440}(at[13 * step], at[19 * step])
    let v7  = rotateLanes!{V, 4052, -601, 601, 4052}(at[29 * step], at[3 * step])
    let v8  = addLanes!{V}(v0[0], v1[0], limits)
    let v9  = subLanes!{V}(v0[0], v1[0], limits)
    let v10 = addLanes!{V}(v2[0], v3[0], limits)
    let v11 = subLanes!{V}(v3[0], v2[0], limits)
    let v12 = addLanes!{V}(v4[0], v5[0], limits)
    let v13 = subLanes!{V}(v4[0], v5[0], limits)
    let v14 = addLanes!{V}(v6[0], v7[0], limits)
    let v15 = subLanes!{V}(v7[0], v6[0], limits)
    let v16 = addLanes!{V}(v7[1], v6[1], limits)
    let v17 = subLanes!{V}(v7[1], v6[1], limits)
    let v18 = addLanes!{V}(v5[1], v4[1], limits)
    let v19 = subLanes!{V}(v4[1], v5[1], limits)
    let v20 = addLanes!{V}(v3[1], v2[1], limits)
    let v21 = subLanes!{V}(v3[1], v2[1], limits)
    let v22 = addLanes!{V}(v1[1], v0[1], limits)
    let v23 = subLanes!{V}(v0[1], v1[1], limits)
    let v24 = rotateLanes!{V, 799, -4017, 4017, 799}(v23, v9)
    let v25 = rotateLanes!{V, -4017, -799, 799, -4017}(v21, v11)
    let v26 = rotateLanes!{V, 3406, -2276, 2276, 3406}(v19, v13)
    let v27 = rotateLanes!{V, -2276, -3406, 3406, -2276}(v17, v15)
    let v28 = addLanes!{V}(v8, v10, limits)
    let v29 = subLanes!{V}(v8, v10, limits)
    let v30 = addLanes!{V}(v24[0], v25[0], limits)
    let v31 = subLanes!{V}(v24[0], v25[0], limits)
    let v32 = addLanes!{V}(v12, v14, limits)
    let v33 = subLanes!{V}(v14, v12, limits)
    let v34 = addLanes!{V}(v26[0], v27[0], limits)
    let v35 = subLanes!{V}(v27[0], v26[0], limits)
    let v36 = addLanes!{V}(v16, v18, limits)
    let v37 = subLanes!{V}(v16, v18, limits)
    let v38 = addLanes!{V}(v27[1], v26[1], limits)
    let v39 = subLanes!{V}(v27[1], v26[1], limits)
    let v40 = addLanes!{V}(v20, v22, limits)
    let v41 = subLanes!{V}(v22, v20, limits)
    let v42 = addLanes!{V}(v25[1], v24[1], limits)
    let v43 = subLanes!{V}(v24[1], v25[1], limits)
    let v44 = rotateLanes!{V, 1567, -3784, 3784, 1567}(v43, v31)
    let v45 = rotateLanes!{V, 1567, -3784, 3784, 1567}(v41, v29)
    let v46 = rotateLanes!{V, -3784, -1567, 1567, -3784}(v37, v33)
    let v47 = rotateLanes!{V, -3784, -1567, 1567, -3784}(v39, v35)
    let v48 = addLanes!{V}(v28, v32, limits)
    let v49 = subLanes!{V}(v28, v32, limits)
    let v50 = addLanes!{V}(v30, v34, limits)
    let v51 = subLanes!{V}(v30, v34, limits)
    let v52 = addLanes!{V}(v44[0], v47[0], limits)
    let v53 = subLanes!{V}(v44[0], v47[0], limits)
    let v54 = addLanes!{V}(v45[0], v46[0], limits)
    let v55 = subLanes!{V}(v45[0], v46[0], limits)
    let v56 = addLanes!{V}(v36, v40, limits)
    let v57 = subLanes!{V}(v40, v36, limits)
    let v58 = addLanes!{V}(v38, v42, limits)
    let v59 = subLanes!{V}(v42, v38, limits)
    let v60 = addLanes!{V}(v47[1], v44[1], limits)
    let v61 = subLanes!{V}(v44[1], v47[1], limits)
    let v62 = addLanes!{V}(v46[1], v45[1], limits)
    let v63 = subLanes!{V}(v45[1], v46[1], limits)
    let v64 = rotateLanes!{V, 2896, -2896, 2896, 2896}(v63, v55)
    let v65 = rotateLanes!{V, 2896, -2896, 2896, 2896}(v61, v53)
    let v66 = rotateLanes!{V, 2896, -2896, 2896, 2896}(v59, v51)
    let v67 = rotateLanes!{V, 2896, -2896, 2896, 2896}(v57, v49)
    return [v56, v58, v60, v62, v64[1], v65[1], v66[1], v67[1],
            v67[0], v66[0], v65[0], v64[0], v54, v52, v50, v48]
}

private func oddLines32Of16!{V}(at: [*] const V, step: u32, limits: *const LaneLimits)->[16] V
{
    let v0  = scaleLanes!{V, 201}(at[step])
    let v1  = scaleLanes!{V, 4091}(at[step])
    let v2  = scaleLanes!{V, -2751}(at[15 * step])
    let v3  = scaleLanes!{V, 3035}(at[15 * step])
    let v4  = scaleLanes!{V, 1751}(at[9 * step])
    let v5  = scaleLanes!{V, 3703}(at[9 * step])
    let v6  = scaleLanes!{V, -1380}(at[7 * step])
    let v7  = scaleLanes!{V, 3857}(at[7 * step])
    let v8  = scaleLanes!{V, 995}(at[5 * step])
    let v9  = scaleLanes!{V, 3973}(at[5 * step])
    let v10 = scaleLanes!{V, -2106}(at[11 * step])
    let v11 = scaleLanes!{V, 3513}(at[11 * step])
    let v12 = scaleLanes!{V, 2440}(at[13 * step])
    let v13 = scaleLanes!{V, 3290}(at[13 * step])
    let v14 = scaleLanes!{V, -601}(at[3 * step])
    let v15 = scaleLanes!{V, 4052}(at[3 * step])
    let v16 = addLanes!{V}(v0, v2, limits)
    let v17 = subLanes!{V}(v0, v2, limits)
    let v18 = addLanes!{V}(v4, v6, limits)
    let v19 = subLanes!{V}(v6, v4, limits)
    let v20 = addLanes!{V}(v8, v10, limits)
    let v21 = subLanes!{V}(v8, v10, limits)
    let v22 = addLanes!{V}(v12, v14, limits)
    let v23 = subLanes!{V}(v14, v12, limits)
    let v24 = addLanes!{V}(v15, v13, limits)
    let v25 = subLanes!{V}(v15, v13, limits)
    let v26 = addLanes!{V}(v11, v9, limits)
    let v27 = subLanes!{V}(v9, v11, limits)
    let v28 = addLanes!{V}(v7, v5, limits)
    let v29 = subLanes!{V}(v7, v5, limits)
    let v30 = addLanes!{V}(v3, v1, limits)
    let v31 = subLanes!{V}(v1, v3, limits)
    let v32 = rotateLanes!{V, 799, -4017, 4017, 799}(v31, v17)
    let v33 = rotateLanes!{V, -4017, -799, 799, -4017}(v29, v19)
    let v34 = rotateLanes!{V, 3406, -2276, 2276, 3406}(v27, v21)
    let v35 = rotateLanes!{V, -2276, -3406, 3406, -2276}(v25, v23)
    let v36 = addLanes!{V}(v16, v18, limits)
    let v37 = subLanes!{V}(v16, v18, limits)
    let v38 = addLanes!{V}(v32[0], v33[0], limits)
    let v39 = subLanes!{V}(v32[0], v33[0], limits)
    let v40 = addLanes!{V}(v20, v22, limits)
    let v41 = subLanes!{V}(v22, v20, limits)
    let v42 = addLanes!{V}(v34[0], v35[0], limits)
    let v43 = subLanes!{V}(v35[0], v34[0], limits)
    let v44 = addLanes!{V}(v24, v26, limits)
    let v45 = subLanes!{V}(v24, v26, limits)
    let v46 = addLanes!{V}(v35[1], v34[1], limits)
    let v47 = subLanes!{V}(v35[1], v34[1], limits)
    let v48 = addLanes!{V}(v28, v30, limits)
    let v49 = subLanes!{V}(v30, v28, limits)
    let v50 = addLanes!{V}(v33[1], v32[1], limits)
    let v51 = subLanes!{V}(v32[1], v33[1], limits)
    let v52 = rotateLanes!{V, 1567, -3784, 3784, 1567}(v51, v39)
    let v53 = rotateLanes!{V, 1567, -3784, 3784, 1567}(v49, v37)
    let v54 = rotateLanes!{V, -3784, -1567, 1567, -3784}(v45, v41)
    let v55 = rotateLanes!{V, -3784, -1567, 1567, -3784}(v47, v43)
    let v56 = addLanes!{V}(v36, v40, limits)
    let v57 = subLanes!{V}(v36, v40, limits)
    let v58 = addLanes!{V}(v38, v42, limits)
    let v59 = subLanes!{V}(v38, v42, limits)
    let v60 = addLanes!{V}(v52[0], v55[0], limits)
    let v61 = subLanes!{V}(v52[0], v55[0], limits)
    let v62 = addLanes!{V}(v53[0], v54[0], limits)
    let v63 = subLanes!{V}(v53[0], v54[0], limits)
    let v64 = addLanes!{V}(v44, v48, limits)
    let v65 = subLanes!{V}(v48, v44, limits)
    let v66 = addLanes!{V}(v46, v50, limits)
    let v67 = subLanes!{V}(v50, v46, limits)
    let v68 = addLanes!{V}(v55[1], v52[1], limits)
    let v69 = subLanes!{V}(v52[1], v55[1], limits)
    let v70 = addLanes!{V}(v54[1], v53[1], limits)
    let v71 = subLanes!{V}(v53[1], v54[1], limits)
    let v72 = rotateLanes!{V, 2896, -2896, 2896, 2896}(v71, v63)
    let v73 = rotateLanes!{V, 2896, -2896, 2896, 2896}(v69, v61)
    let v74 = rotateLanes!{V, 2896, -2896, 2896, 2896}(v67, v59)
    let v75 = rotateLanes!{V, 2896, -2896, 2896, 2896}(v65, v57)
    return [v64, v66, v68, v70, v72[1], v73[1], v74[1], v75[1],
            v75[0], v74[0], v73[0], v72[0], v62, v60, v58, v56]
}

private func oddLines32Of8!{V}(at: [*] const V, step: u32, limits: *const LaneLimits)->[16] V
{
    let v0  = scaleLanes!{V, 201}(at[step])
    let v1  = scaleLanes!{V, 4091}(at[step])
    let v2  = scaleLanes!{V, -1380}(at[7 * step])
    let v3  = scaleLanes!{V, 3857}(at[7 * step])
    let v4  = scaleLanes!{V, 995}(at[5 * step])
    let v5  = scaleLanes!{V, 3973}(at[5 * step])
    let v6  = scaleLanes!{V, -601}(at[3 * step])
    let v7  = scaleLanes!{V, 4052}(at[3 * step])
    let v8  = rotateLanes!{V, 799, -4017, 4017, 799}(v1, v0)
    let v9  = rotateLanes!{V, -4017, -799, 799, -4017}(v3, v2)
    let v10 = rotateLanes!{V, 3406, -2276, 2276, 3406}(v5, v4)
    let v11 = rotateLanes!{V, -2276, -3406, 3406, -2276}(v7, v6)
    let v12 = addLanes!{V}(v0, v2, limits)
    let v13 = subLanes!{V}(v0, v2, limits)
    let v14 = addLanes!{V}(v8[0], v9[0], limits)
    let v15 = subLanes!{V}(v8[0], v9[0], limits)
    let v16 = addLanes!{V}(v4, v6, limits)
    let v17 = subLanes!{V}(v6, v4, limits)
    let v18 = addLanes!{V}(v10[0], v11[0], limits)
    let v19 = subLanes!{V}(v11[0], v10[0], limits)
    let v20 = addLanes!{V}(v7, v5, limits)
    let v21 = subLanes!{V}(v7, v5, limits)
    let v22 = addLanes!{V}(v11[1], v10[1], limits)
    let v23 = subLanes!{V}(v11[1], v10[1], limits)
    let v24 = addLanes!{V}(v3, v1, limits)
    let v25 = subLanes!{V}(v1, v3, limits)
    let v26 = addLanes!{V}(v9[1], v8[1], limits)
    let v27 = subLanes!{V}(v8[1], v9[1], limits)
    let v28 = rotateLanes!{V, 1567, -3784, 3784, 1567}(v27, v15)
    let v29 = rotateLanes!{V, 1567, -3784, 3784, 1567}(v25, v13)
    let v30 = rotateLanes!{V, -3784, -1567, 1567, -3784}(v21, v17)
    let v31 = rotateLanes!{V, -3784, -1567, 1567, -3784}(v23, v19)
    let v32 = addLanes!{V}(v12, v16, limits)
    let v33 = subLanes!{V}(v12, v16, limits)
    let v34 = addLanes!{V}(v14, v18, limits)
    let v35 = subLanes!{V}(v14, v18, limits)
    let v36 = addLanes!{V}(v28[0], v31[0], limits)
    let v37 = subLanes!{V}(v28[0], v31[0], limits)
    let v38 = addLanes!{V}(v29[0], v30[0], limits)
    let v39 = subLanes!{V}(v29[0], v30[0], limits)
    let v40 = addLanes!{V}(v20, v24, limits)
    let v41 = subLanes!{V}(v24, v20, limits)
    let v42 = addLanes!{V}(v22, v26, limits)
    let v43 = subLanes!{V}(v26, v22, limits)
    let v44 = addLanes!{V}(v31[1], v28[1], limits)
    let v45 = subLanes!{V}(v28[1], v31[1], limits)
    let v46 = addLanes!{V}(v30[1], v29[1], limits)
    let v47 = subLanes!{V}(v29[1], v30[1], limits)
    let v48 = rotateLanes!{V, 2896, -2896, 2896, 2896}(v47, v39)
    let v49 = rotateLanes!{V, 2896, -2896, 2896, 2896}(v45, v37)
    let v50 = rotateLanes!{V, 2896, -2896, 2896, 2896}(v43, v35)
    let v51 = rotateLanes!{V, 2896, -2896, 2896, 2896}(v41, v33)
    return [v40, v42, v44, v46, v48[1], v49[1], v50[1], v51[1],
            v51[0], v50[0], v49[0], v48[0], v38, v36, v34, v32]
}

private func oddLines32Of4!{V}(at: [*] const V, step: u32, limits: *const LaneLimits)->[16] V
{
    let v0  = scaleLanes!{V, 201}(at[step])
    let v1  = scaleLanes!{V, 4091}(at[step])
    let v2  = scaleLanes!{V, -601}(at[3 * step])
    let v3  = scaleLanes!{V, 4052}(at[3 * step])
    let v4  = rotateLanes!{V, 799, -4017, 4017, 799}(v1, v0)
    let v5  = rotateLanes!{V, -2276, -3406, 3406, -2276}(v3, v2)
    let v6  = rotateLanes!{V, 1567, -3784, 3784, 1567}(v4[1], v4[0])
    let v7  = rotateLanes!{V, 1567, -3784, 3784, 1567}(v1, v0)
    let v8  = rotateLanes!{V, -3784, -1567, 1567, -3784}(v3, v2)
    let v9  = rotateLanes!{V, -3784, -1567, 1567, -3784}(v5[1], v5[0])
    let v10 = addLanes!{V}(v0, v2, limits)
    let v11 = subLanes!{V}(v0, v2, limits)
    let v12 = addLanes!{V}(v4[0], v5[0], limits)
    let v13 = subLanes!{V}(v4[0], v5[0], limits)
    let v14 = addLanes!{V}(v6[0], v9[0], limits)
    let v15 = subLanes!{V}(v6[0], v9[0], limits)
    let v16 = addLanes!{V}(v7[0], v8[0], limits)
    let v17 = subLanes!{V}(v7[0], v8[0], limits)
    let v18 = addLanes!{V}(v3, v1, limits)
    let v19 = subLanes!{V}(v1, v3, limits)
    let v20 = addLanes!{V}(v5[1], v4[1], limits)
    let v21 = subLanes!{V}(v4[1], v5[1], limits)
    let v22 = addLanes!{V}(v9[1], v6[1], limits)
    let v23 = subLanes!{V}(v6[1], v9[1], limits)
    let v24 = addLanes!{V}(v8[1], v7[1], limits)
    let v25 = subLanes!{V}(v7[1], v8[1], limits)
    let v26 = rotateLanes!{V, 2896, -2896, 2896, 2896}(v25, v17)
    let v27 = rotateLanes!{V, 2896, -2896, 2896, 2896}(v23, v15)
    let v28 = rotateLanes!{V, 2896, -2896, 2896, 2896}(v21, v13)
    let v29 = rotateLanes!{V, 2896, -2896, 2896, 2896}(v19, v11)
    return [v18, v20, v22, v24, v26[1], v27[1], v28[1], v29[1],
            v29[0], v28[0], v27[0], v26[0], v16, v14, v12, v10]
}

private func oddLines64Of32!{V}(at: [*] const V, step: u32, limits: *const LaneLimits)->[32] V
{
    let v0   = scaleLanes!{V, 101}(at[step])
    let v1   = scaleLanes!{V, 4095}(at[step])
    let v2   = scaleLanes!{V, -2824}(at[31 * step])
    let v3   = scaleLanes!{V, 2967}(at[31 * step])
    let v4   = scaleLanes!{V, 1660}(at[17 * step])
    let v5   = scaleLanes!{V, 3745}(at[17 * step])
    let v6   = scaleLanes!{V, -1474}(at[15 * step])
    let v7   = scaleLanes!{V, 3822}(at[15 * step])
    let v8   = scaleLanes!{V, 897}(at[9 * step])
    let v9   = scaleLanes!{V, 3996}(at[9 * step])
    let v10  = scaleLanes!{V, -2191}(at[23 * step])
    let v11  = scaleLanes!{V, 3461}(at[23 * step])
    let v12  = scaleLanes!{V, 2359}(at[25 * step])
    let v13  = scaleLanes!{V, 3349}(at[25 * step])
    let v14  = scaleLanes!{V, -700}(at[7 * step])
    let v15  = scaleLanes!{V, 4036}(at[7 * step])
    let v16  = scaleLanes!{V, 501}(at[5 * step])
    let v17  = scaleLanes!{V, 4065}(at[5 * step])
    let v18  = scaleLanes!{V, -2520}(at[27 * step])
    let v19  = scaleLanes!{V, 3229}(at[27 * step])
    let v20  = scaleLanes!{V, 2019}(at[21 * step])
    let v21  = scaleLanes!{V, 3564}(at[21 * step])
    let v22  = scaleLanes!{V, -1092}(at[11 * step])
    let v23  = scaleLanes!{V, 3948}(at[11 * step])
    let v24  = scaleLanes!{V, 1285}(at[13 * step])
    let v25  = scaleLanes!{V, 3889}(at[13 * step])
    let v26  = scaleLanes!{V, -1842}(at[19 * step])
    let v27  = scaleLanes!{V, 3659}(at[19 * step])
    let v28  = scaleLanes!{V, 2675}(at[29 * step])
    let v29  = scaleLanes!{V, 3102}(at[29 * step])
    let v30  = scaleLanes!{V, -301}(at[3 * step])
    let v31  = scaleLanes!{V, 4085}(at[3 * step])
    let v32  = addLanes!{V}(v0, v2, limits)
    let v33  = subLanes!{V}(v0, v2, limits)
    let v34  = addLanes!{V}(v4, v6, limits)
    let v35  = subLanes!{V}(v6, v4, limits)
    let v36  = addLanes!{V}(v8, v10, limits)
    let v37  = subLanes!{V}(v8, v10, limits)
    let v38  = addLanes!{V}(v12, v14, limits)
    let v39  = subLanes!{V}(v14, v12, limits)
    let v40  = addLanes!{V}(v16, v18, limits)
    let v41  = subLanes!{V}(v16, v18, limits)
    let v42  = addLanes!{V}(v20, v22, limits)
    let v43  = subLanes!{V}(v22, v20, limits)
    let v44  = addLanes!{V}(v24, v26, limits)
    let v45  = subLanes!{V}(v24, v26, limits)
    let v46  = addLanes!{V}(v28, v30, limits)
    let v47  = subLanes!{V}(v30, v28, limits)
    let v48  = addLanes!{V}(v31, v29, limits)
    let v49  = subLanes!{V}(v31, v29, limits)
    let v50  = addLanes!{V}(v27, v25, limits)
    let v51  = subLanes!{V}(v25, v27, limits)
    let v52  = addLanes!{V}(v23, v21, limits)
    let v53  = subLanes!{V}(v23, v21, limits)
    let v54  = addLanes!{V}(v19, v17, limits)
    let v55  = subLanes!{V}(v17, v19, limits)
    let v56  = addLanes!{V}(v15, v13, limits)
    let v57  = subLanes!{V}(v15, v13, limits)
    let v58  = addLanes!{V}(v11, v9, limits)
    let v59  = subLanes!{V}(v9, v11, limits)
    let v60  = addLanes!{V}(v7, v5, limits)
    let v61  = subLanes!{V}(v7, v5, limits)
    let v62  = addLanes!{V}(v3, v1, limits)
    let v63  = subLanes!{V}(v1, v3, limits)
    let v64  = rotateLanes!{V, 401, -4076, 4076, 401}(v63, v33)
    let v65  = rotateLanes!{V, -4076, -401, 401, -4076}(v61, v35)
    let v66  = rotateLanes!{V, 3166, -2598, 2598, 3166}(v59, v37)
    let v67  = rotateLanes!{V, -2598, -3166, 3166, -2598}(v57, v39)
    let v68  = rotateLanes!{V, 1931, -3612, 3612, 1931}(v55, v41)
    let v69  = rotateLanes!{V, -3612, -1931, 1931, -3612}(v53, v43)
    let v70  = rotateLanes!{V, 3920, -1189, 1189, 3920}(v51, v45)
    let v71  = rotateLanes!{V, -1189, -3920, 3920, -1189}(v49, v47)
    let v72  = addLanes!{V}(v32, v34, limits)
    let v73  = subLanes!{V}(v32, v34, limits)
    let v74  = addLanes!{V}(v64[0], v65[0], limits)
    let v75  = subLanes!{V}(v64[0], v65[0], limits)
    let v76  = addLanes!{V}(v36, v38, limits)
    let v77  = subLanes!{V}(v38, v36, limits)
    let v78  = addLanes!{V}(v66[0], v67[0], limits)
    let v79  = subLanes!{V}(v67[0], v66[0], limits)
    let v80  = addLanes!{V}(v40, v42, limits)
    let v81  = subLanes!{V}(v40, v42, limits)
    let v82  = addLanes!{V}(v68[0], v69[0], limits)
    let v83  = subLanes!{V}(v68[0], v69[0], limits)
    let v84  = addLanes!{V}(v44, v46, limits)
    let v85  = subLanes!{V}(v46, v44, limits)
    let v86  = addLanes!{V}(v70[0], v71[0], limits)
    let v87  = subLanes!{V}(v71[0], v70[0], limits)
    let v88  = addLanes!{V}(v48, v50, limits)
    let v89  = subLanes!{V}(v48, v50, limits)
    let v90  = addLanes!{V}(v71[1], v70[1], limits)
    let v91  = subLanes!{V}(v71[1], v70[1], limits)
    let v92  = addLanes!{V}(v52, v54, limits)
    let v93  = subLanes!{V}(v54, v52, limits)
    let v94  = addLanes!{V}(v69[1], v68[1], limits)
    let v95  = subLanes!{V}(v68[1], v69[1], limits)
    let v96  = addLanes!{V}(v56, v58, limits)
    let v97  = subLanes!{V}(v56, v58, limits)
    let v98  = addLanes!{V}(v67[1], v66[1], limits)
    let v99  = subLanes!{V}(v67[1], v66[1], limits)
    let v100 = addLanes!{V}(v60, v62, limits)
    let v101 = subLanes!{V}(v62, v60, limits)
    let v102 = addLanes!{V}(v65[1], v64[1], limits)
    let v103 = subLanes!{V}(v64[1], v65[1], limits)
    let v104 = rotateLanes!{V, 799, -4017, 4017, 799}(v103, v75)
    let v105 = rotateLanes!{V, 799, -4017, 4017, 799}(v101, v73)
    let v106 = rotateLanes!{V, -4017, -799, 799, -4017}(v97, v77)
    let v107 = rotateLanes!{V, -4017, -799, 799, -4017}(v99, v79)
    let v108 = rotateLanes!{V, 3406, -2276, 2276, 3406}(v95, v83)
    let v109 = rotateLanes!{V, 3406, -2276, 2276, 3406}(v93, v81)
    let v110 = rotateLanes!{V, -2276, -3406, 3406, -2276}(v89, v85)
    let v111 = rotateLanes!{V, -2276, -3406, 3406, -2276}(v91, v87)
    let v112 = addLanes!{V}(v72, v76, limits)
    let v113 = subLanes!{V}(v72, v76, limits)
    let v114 = addLanes!{V}(v74, v78, limits)
    let v115 = subLanes!{V}(v74, v78, limits)
    let v116 = addLanes!{V}(v104[0], v107[0], limits)
    let v117 = subLanes!{V}(v104[0], v107[0], limits)
    let v118 = addLanes!{V}(v105[0], v106[0], limits)
    let v119 = subLanes!{V}(v105[0], v106[0], limits)
    let v120 = addLanes!{V}(v80, v84, limits)
    let v121 = subLanes!{V}(v84, v80, limits)
    let v122 = addLanes!{V}(v82, v86, limits)
    let v123 = subLanes!{V}(v86, v82, limits)
    let v124 = addLanes!{V}(v108[0], v111[0], limits)
    let v125 = subLanes!{V}(v111[0], v108[0], limits)
    let v126 = addLanes!{V}(v109[0], v110[0], limits)
    let v127 = subLanes!{V}(v110[0], v109[0], limits)
    let v128 = addLanes!{V}(v88, v92, limits)
    let v129 = subLanes!{V}(v88, v92, limits)
    let v130 = addLanes!{V}(v90, v94, limits)
    let v131 = subLanes!{V}(v90, v94, limits)
    let v132 = addLanes!{V}(v111[1], v108[1], limits)
    let v133 = subLanes!{V}(v111[1], v108[1], limits)
    let v134 = addLanes!{V}(v110[1], v109[1], limits)
    let v135 = subLanes!{V}(v110[1], v109[1], limits)
    let v136 = addLanes!{V}(v96, v100, limits)
    let v137 = subLanes!{V}(v100, v96, limits)
    let v138 = addLanes!{V}(v98, v102, limits)
    let v139 = subLanes!{V}(v102, v98, limits)
    let v140 = addLanes!{V}(v107[1], v104[1], limits)
    let v141 = subLanes!{V}(v104[1], v107[1], limits)
    let v142 = addLanes!{V}(v106[1], v105[1], limits)
    let v143 = subLanes!{V}(v105[1], v106[1], limits)
    let v144 = rotateLanes!{V, 1567, -3784, 3784, 1567}(v143, v119)
    let v145 = rotateLanes!{V, 1567, -3784, 3784, 1567}(v141, v117)
    let v146 = rotateLanes!{V, 1567, -3784, 3784, 1567}(v139, v115)
    let v147 = rotateLanes!{V, 1567, -3784, 3784, 1567}(v137, v113)
    let v148 = rotateLanes!{V, -3784, -1567, 1567, -3784}(v129, v121)
    let v149 = rotateLanes!{V, -3784, -1567, 1567, -3784}(v131, v123)
    let v150 = rotateLanes!{V, -3784, -1567, 1567, -3784}(v133, v125)
    let v151 = rotateLanes!{V, -3784, -1567, 1567, -3784}(v135, v127)
    let v152 = addLanes!{V}(v112, v120, limits)
    let v153 = subLanes!{V}(v112, v120, limits)
    let v154 = addLanes!{V}(v128, v136, limits)
    let v155 = subLanes!{V}(v136, v128, limits)
    let v156 = addLanes!{V}(v114, v122, limits)
    let v157 = subLanes!{V}(v114, v122, limits)
    let v158 = addLanes!{V}(v130, v138, limits)
    let v159 = subLanes!{V}(v138, v130, limits)
    let v160 = addLanes!{V}(v116, v124, limits)
    let v161 = subLanes!{V}(v116, v124, limits)
    let v162 = addLanes!{V}(v132, v140, limits)
    let v163 = subLanes!{V}(v140, v132, limits)
    let v164 = addLanes!{V}(v118, v126, limits)
    let v165 = subLanes!{V}(v118, v126, limits)
    let v166 = addLanes!{V}(v134, v142, limits)
    let v167 = subLanes!{V}(v142, v134, limits)
    let v168 = addLanes!{V}(v144[0], v151[0], limits)
    let v169 = subLanes!{V}(v144[0], v151[0], limits)
    let v170 = addLanes!{V}(v151[1], v144[1], limits)
    let v171 = subLanes!{V}(v144[1], v151[1], limits)
    let v172 = addLanes!{V}(v145[0], v150[0], limits)
    let v173 = subLanes!{V}(v145[0], v150[0], limits)
    let v174 = addLanes!{V}(v150[1], v145[1], limits)
    let v175 = subLanes!{V}(v145[1], v150[1], limits)
    let v176 = addLanes!{V}(v146[0], v149[0], limits)
    let v177 = subLanes!{V}(v146[0], v149[0], limits)
    let v178 = addLanes!{V}(v149[1], v146[1], limits)
    let v179 = subLanes!{V}(v146[1], v149[1], limits)
    let v180 = addLanes!{V}(v147[0], v148[0], limits)
    let v181 = subLanes!{V}(v147[0], v148[0], limits)
    let v182 = addLanes!{V}(v148[1], v147[1], limits)
    let v183 = subLanes!{V}(v147[1], v148[1], limits)
    let v184 = rotateLanes!{V, 2896, -2896, 2896, 2896}(v183, v181)
    let v185 = rotateLanes!{V, 2896, -2896, 2896, 2896}(v179, v177)
    let v186 = rotateLanes!{V, 2896, -2896, 2896, 2896}(v175, v173)
    let v187 = rotateLanes!{V, 2896, -2896, 2896, 2896}(v171, v169)
    let v188 = rotateLanes!{V, 2896, -2896, 2896, 2896}(v167, v165)
    let v189 = rotateLanes!{V, 2896, -2896, 2896, 2896}(v163, v161)
    let v190 = rotateLanes!{V, 2896, -2896, 2896, 2896}(v159, v157)
    let v191 = rotateLanes!{V, 2896, -2896, 2896, 2896}(v155, v153)
    return [v154, v158, v162, v166, v170, v174, v178, v182,
            v184[1], v185[1], v186[1], v187[1], v188[1], v189[1], v190[1], v191[1],
            v191[0], v190[0], v189[0], v188[0], v187[0], v186[0], v185[0], v184[0],
            v180, v176, v172, v168, v164, v160, v156, v152]
}

private func oddLines64Of16!{V}(at: [*] const V, step: u32, limits: *const LaneLimits)->[32] V
{
    let v0   = scaleLanes!{V, 101}(at[step])
    let v1   = scaleLanes!{V, 4095}(at[step])
    let v2   = scaleLanes!{V, -1474}(at[15 * step])
    let v3   = scaleLanes!{V, 3822}(at[15 * step])
    let v4   = scaleLanes!{V, 897}(at[9 * step])
    let v5   = scaleLanes!{V, 3996}(at[9 * step])
    let v6   = scaleLanes!{V, -700}(at[7 * step])
    let v7   = scaleLanes!{V, 4036}(at[7 * step])
    let v8   = scaleLanes!{V, 501}(at[5 * step])
    let v9   = scaleLanes!{V, 4065}(at[5 * step])
    let v10  = scaleLanes!{V, -1092}(at[11 * step])
    let v11  = scaleLanes!{V, 3948}(at[11 * step])
    let v12  = scaleLanes!{V, 1285}(at[13 * step])
    let v13  = scaleLanes!{V, 3889}(at[13 * step])
    let v14  = scaleLanes!{V, -301}(at[3 * step])
    let v15  = scaleLanes!{V, 4085}(at[3 * step])
    let v16  = rotateLanes!{V, 401, -4076, 4076, 401}(v1, v0)
    let v17  = rotateLanes!{V, -4076, -401, 401, -4076}(v3, v2)
    let v18  = rotateLanes!{V, 3166, -2598, 2598, 3166}(v5, v4)
    let v19  = rotateLanes!{V, -2598, -3166, 3166, -2598}(v7, v6)
    let v20  = rotateLanes!{V, 1931, -3612, 3612, 1931}(v9, v8)
    let v21  = rotateLanes!{V, -3612, -1931, 1931, -3612}(v11, v10)
    let v22  = rotateLanes!{V, 3920, -1189, 1189, 3920}(v13, v12)
    let v23  = rotateLanes!{V, -1189, -3920, 3920, -1189}(v15, v14)
    let v24  = addLanes!{V}(v0, v2, limits)
    let v25  = subLanes!{V}(v0, v2, limits)
    let v26  = addLanes!{V}(v16[0], v17[0], limits)
    let v27  = subLanes!{V}(v16[0], v17[0], limits)
    let v28  = addLanes!{V}(v4, v6, limits)
    let v29  = subLanes!{V}(v6, v4, limits)
    let v30  = addLanes!{V}(v18[0], v19[0], limits)
    let v31  = subLanes!{V}(v19[0], v18[0], limits)
    let v32  = addLanes!{V}(v8, v10, limits)
    let v33  = subLanes!{V}(v8, v10, limits)
    let v34  = addLanes!{V}(v20[0], v21[0], limits)
    let v35  = subLanes!{V}(v20[0], v21[0], limits)
    let v36  = addLanes!{V}(v12, v14, limits)
    let v37  = subLanes!{V}(v14, v12, limits)
    let v38  = addLanes!{V}(v22[0], v23[0], limits)
    let v39  = subLanes!{V}(v23[0], v22[0], limits)
    let v40  = addLanes!{V}(v15, v13, limits)
    let v41  = subLanes!{V}(v15, v13, limits)
    let v42  = addLanes!{V}(v23[1], v22[1], limits)
    let v43  = subLanes!{V}(v23[1], v22[1], limits)
    let v44  = addLanes!{V}(v11, v9, limits)
    let v45  = subLanes!{V}(v9, v11, limits)
    let v46  = addLanes!{V}(v21[1], v20[1], limits)
    let v47  = subLanes!{V}(v20[1], v21[1], limits)
    let v48  = addLanes!{V}(v7, v5, limits)
    let v49  = subLanes!{V}(v7, v5, limits)
    let v50  = addLanes!{V}(v19[1], v18[1], limits)
    let v51  = subLanes!{V}(v19[1], v18[1], limits)
    let v52  = addLanes!{V}(v3, v1, limits)
    let v53  = subLanes!{V}(v1, v3, limits)
    let v54  = addLanes!{V}(v17[1], v16[1], limits)
    let v55  = subLanes!{V}(v16[1], v17[1], limits)
    let v56  = rotateLanes!{V, 799, -4017, 4017, 799}(v55, v27)
    let v57  = rotateLanes!{V, 799, -4017, 4017, 799}(v53, v25)
    let v58  = rotateLanes!{V, -4017, -799, 799, -4017}(v49, v29)
    let v59  = rotateLanes!{V, -4017, -799, 799, -4017}(v51, v31)
    let v60  = rotateLanes!{V, 3406, -2276, 2276, 3406}(v47, v35)
    let v61  = rotateLanes!{V, 3406, -2276, 2276, 3406}(v45, v33)
    let v62  = rotateLanes!{V, -2276, -3406, 3406, -2276}(v41, v37)
    let v63  = rotateLanes!{V, -2276, -3406, 3406, -2276}(v43, v39)
    let v64  = addLanes!{V}(v24, v28, limits)
    let v65  = subLanes!{V}(v24, v28, limits)
    let v66  = addLanes!{V}(v26, v30, limits)
    let v67  = subLanes!{V}(v26, v30, limits)
    let v68  = addLanes!{V}(v56[0], v59[0], limits)
    let v69  = subLanes!{V}(v56[0], v59[0], limits)
    let v70  = addLanes!{V}(v57[0], v58[0], limits)
    let v71  = subLanes!{V}(v57[0], v58[0], limits)
    let v72  = addLanes!{V}(v32, v36, limits)
    let v73  = subLanes!{V}(v36, v32, limits)
    let v74  = addLanes!{V}(v34, v38, limits)
    let v75  = subLanes!{V}(v38, v34, limits)
    let v76  = addLanes!{V}(v60[0], v63[0], limits)
    let v77  = subLanes!{V}(v63[0], v60[0], limits)
    let v78  = addLanes!{V}(v61[0], v62[0], limits)
    let v79  = subLanes!{V}(v62[0], v61[0], limits)
    let v80  = addLanes!{V}(v40, v44, limits)
    let v81  = subLanes!{V}(v40, v44, limits)
    let v82  = addLanes!{V}(v42, v46, limits)
    let v83  = subLanes!{V}(v42, v46, limits)
    let v84  = addLanes!{V}(v63[1], v60[1], limits)
    let v85  = subLanes!{V}(v63[1], v60[1], limits)
    let v86  = addLanes!{V}(v62[1], v61[1], limits)
    let v87  = subLanes!{V}(v62[1], v61[1], limits)
    let v88  = addLanes!{V}(v48, v52, limits)
    let v89  = subLanes!{V}(v52, v48, limits)
    let v90  = addLanes!{V}(v50, v54, limits)
    let v91  = subLanes!{V}(v54, v50, limits)
    let v92  = addLanes!{V}(v59[1], v56[1], limits)
    let v93  = subLanes!{V}(v56[1], v59[1], limits)
    let v94  = addLanes!{V}(v58[1], v57[1], limits)
    let v95  = subLanes!{V}(v57[1], v58[1], limits)
    let v96  = rotateLanes!{V, 1567, -3784, 3784, 1567}(v95, v71)
    let v97  = rotateLanes!{V, 1567, -3784, 3784, 1567}(v93, v69)
    let v98  = rotateLanes!{V, 1567, -3784, 3784, 1567}(v91, v67)
    let v99  = rotateLanes!{V, 1567, -3784, 3784, 1567}(v89, v65)
    let v100 = rotateLanes!{V, -3784, -1567, 1567, -3784}(v81, v73)
    let v101 = rotateLanes!{V, -3784, -1567, 1567, -3784}(v83, v75)
    let v102 = rotateLanes!{V, -3784, -1567, 1567, -3784}(v85, v77)
    let v103 = rotateLanes!{V, -3784, -1567, 1567, -3784}(v87, v79)
    let v104 = addLanes!{V}(v64, v72, limits)
    let v105 = subLanes!{V}(v64, v72, limits)
    let v106 = addLanes!{V}(v80, v88, limits)
    let v107 = subLanes!{V}(v88, v80, limits)
    let v108 = addLanes!{V}(v66, v74, limits)
    let v109 = subLanes!{V}(v66, v74, limits)
    let v110 = addLanes!{V}(v82, v90, limits)
    let v111 = subLanes!{V}(v90, v82, limits)
    let v112 = addLanes!{V}(v68, v76, limits)
    let v113 = subLanes!{V}(v68, v76, limits)
    let v114 = addLanes!{V}(v84, v92, limits)
    let v115 = subLanes!{V}(v92, v84, limits)
    let v116 = addLanes!{V}(v70, v78, limits)
    let v117 = subLanes!{V}(v70, v78, limits)
    let v118 = addLanes!{V}(v86, v94, limits)
    let v119 = subLanes!{V}(v94, v86, limits)
    let v120 = addLanes!{V}(v96[0], v103[0], limits)
    let v121 = subLanes!{V}(v96[0], v103[0], limits)
    let v122 = addLanes!{V}(v103[1], v96[1], limits)
    let v123 = subLanes!{V}(v96[1], v103[1], limits)
    let v124 = addLanes!{V}(v97[0], v102[0], limits)
    let v125 = subLanes!{V}(v97[0], v102[0], limits)
    let v126 = addLanes!{V}(v102[1], v97[1], limits)
    let v127 = subLanes!{V}(v97[1], v102[1], limits)
    let v128 = addLanes!{V}(v98[0], v101[0], limits)
    let v129 = subLanes!{V}(v98[0], v101[0], limits)
    let v130 = addLanes!{V}(v101[1], v98[1], limits)
    let v131 = subLanes!{V}(v98[1], v101[1], limits)
    let v132 = addLanes!{V}(v99[0], v100[0], limits)
    let v133 = subLanes!{V}(v99[0], v100[0], limits)
    let v134 = addLanes!{V}(v100[1], v99[1], limits)
    let v135 = subLanes!{V}(v99[1], v100[1], limits)
    let v136 = rotateLanes!{V, 2896, -2896, 2896, 2896}(v135, v133)
    let v137 = rotateLanes!{V, 2896, -2896, 2896, 2896}(v131, v129)
    let v138 = rotateLanes!{V, 2896, -2896, 2896, 2896}(v127, v125)
    let v139 = rotateLanes!{V, 2896, -2896, 2896, 2896}(v123, v121)
    let v140 = rotateLanes!{V, 2896, -2896, 2896, 2896}(v119, v117)
    let v141 = rotateLanes!{V, 2896, -2896, 2896, 2896}(v115, v113)
    let v142 = rotateLanes!{V, 2896, -2896, 2896, 2896}(v111, v109)
    let v143 = rotateLanes!{V, 2896, -2896, 2896, 2896}(v107, v105)
    return [v106, v110, v114, v118, v122, v126, v130, v134,
            v136[1], v137[1], v138[1], v139[1], v140[1], v141[1], v142[1], v143[1],
            v143[0], v142[0], v141[0], v140[0], v139[0], v138[0], v137[0], v136[0],
            v132, v128, v124, v120, v116, v112, v108, v104]
}

private func oddLines64Of8!{V}(at: [*] const V, step: u32, limits: *const LaneLimits)->[32] V
{
    let v0  = scaleLanes!{V, 101}(at[step])
    let v1  = scaleLanes!{V, 4095}(at[step])
    let v2  = scaleLanes!{V, -700}(at[7 * step])
    let v3  = scaleLanes!{V, 4036}(at[7 * step])
    let v4  = scaleLanes!{V, 501}(at[5 * step])
    let v5  = scaleLanes!{V, 4065}(at[5 * step])
    let v6  = scaleLanes!{V, -301}(at[3 * step])
    let v7  = scaleLanes!{V, 4085}(at[3 * step])
    let v8  = rotateLanes!{V, 401, -4076, 4076, 401}(v1, v0)
    let v9  = rotateLanes!{V, -2598, -3166, 3166, -2598}(v3, v2)
    let v10 = rotateLanes!{V, 1931, -3612, 3612, 1931}(v5, v4)
    let v11 = rotateLanes!{V, -1189, -3920, 3920, -1189}(v7, v6)
    let v12 = rotateLanes!{V, 799, -4017, 4017, 799}(v8[1], v8[0])
    let v13 = rotateLanes!{V, 799, -4017, 4017, 799}(v1, v0)
    let v14 = rotateLanes!{V, -4017, -799, 799, -4017}(v3, v2)
    let v15 = rotateLanes!{V, -4017, -799, 799, -4017}(v9[1], v9[0])
    let v16 = rotateLanes!{V, 3406, -2276, 2276, 3406}(v10[1], v10[0])
    let v17 = rotateLanes!{V, 3406, -2276, 2276, 3406}(v5, v4)
    let v18 = rotateLanes!{V, -2276, -3406, 3406, -2276}(v7, v6)
    let v19 = rotateLanes!{V, -2276, -3406, 3406, -2276}(v11[1], v11[0])
    let v20 = addLanes!{V}(v0, v2, limits)
    let v21 = subLanes!{V}(v0, v2, limits)
    let v22 = addLanes!{V}(v8[0], v9[0], limits)
    let v23 = subLanes!{V}(v8[0], v9[0], limits)
    let v24 = addLanes!{V}(v12[0], v15[0], limits)
    let v25 = subLanes!{V}(v12[0], v15[0], limits)
    let v26 = addLanes!{V}(v13[0], v14[0], limits)
    let v27 = subLanes!{V}(v13[0], v14[0], limits)
    let v28 = addLanes!{V}(v4, v6, limits)
    let v29 = subLanes!{V}(v6, v4, limits)
    let v30 = addLanes!{V}(v10[0], v11[0], limits)
    let v31 = subLanes!{V}(v11[0], v10[0], limits)
    let v32 = addLanes!{V}(v16[0], v19[0], limits)
    let v33 = subLanes!{V}(v19[0], v16[0], limits)
    let v34 = addLanes!{V}(v17[0], v18[0], limits)
    let v35 = subLanes!{V}(v18[0], v17[0], limits)
    let v36 = addLanes!{V}(v7, v5, limits)
    let v37 = subLanes!{V}(v7, v5, limits)
    let v38 = addLanes!{V}(v11[1], v10[1], limits)
    let v39 = subLanes!{V}(v11[1], v10[1], limits)
    let v40 = addLanes!{V}(v19[1], v16[1], limits)
    let v41 = subLanes!{V}(v19[1], v16[1], limits)
    let v42 = addLanes!{V}(v18[1], v17[1], limits)
    let v43 = subLanes!{V}(v18[1], v17[1], limits)
    let v44 = addLanes!{V}(v3, v1, limits)
    let v45 = subLanes!{V}(v1, v3, limits)
    let v46 = addLanes!{V}(v9[1], v8[1], limits)
    let v47 = subLanes!{V}(v8[1], v9[1], limits)
    let v48 = addLanes!{V}(v15[1], v12[1], limits)
    let v49 = subLanes!{V}(v12[1], v15[1], limits)
    let v50 = addLanes!{V}(v14[1], v13[1], limits)
    let v51 = subLanes!{V}(v13[1], v14[1], limits)
    let v52 = rotateLanes!{V, 1567, -3784, 3784, 1567}(v51, v27)
    let v53 = rotateLanes!{V, 1567, -3784, 3784, 1567}(v49, v25)
    let v54 = rotateLanes!{V, 1567, -3784, 3784, 1567}(v47, v23)
    let v55 = rotateLanes!{V, 1567, -3784, 3784, 1567}(v45, v21)
    let v56 = rotateLanes!{V, -3784, -1567, 1567, -3784}(v37, v29)
    let v57 = rotateLanes!{V, -3784, -1567, 1567, -3784}(v39, v31)
    let v58 = rotateLanes!{V, -3784, -1567, 1567, -3784}(v41, v33)
    let v59 = rotateLanes!{V, -3784, -1567, 1567, -3784}(v43, v35)
    let v60 = addLanes!{V}(v20, v28, limits)
    let v61 = subLanes!{V}(v20, v28, limits)
    let v62 = addLanes!{V}(v36, v44, limits)
    let v63 = subLanes!{V}(v44, v36, limits)
    let v64 = addLanes!{V}(v22, v30, limits)
    let v65 = subLanes!{V}(v22, v30, limits)
    let v66 = addLanes!{V}(v38, v46, limits)
    let v67 = subLanes!{V}(v46, v38, limits)
    let v68 = addLanes!{V}(v24, v32, limits)
    let v69 = subLanes!{V}(v24, v32, limits)
    let v70 = addLanes!{V}(v40, v48, limits)
    let v71 = subLanes!{V}(v48, v40, limits)
    let v72 = addLanes!{V}(v26, v34, limits)
    let v73 = subLanes!{V}(v26, v34, limits)
    let v74 = addLanes!{V}(v42, v50, limits)
    let v75 = subLanes!{V}(v50, v42, limits)
    let v76 = addLanes!{V}(v52[0], v59[0], limits)
    let v77 = subLanes!{V}(v52[0], v59[0], limits)
    let v78 = addLanes!{V}(v59[1], v52[1], limits)
    let v79 = subLanes!{V}(v52[1], v59[1], limits)
    let v80 = addLanes!{V}(v53[0], v58[0], limits)
    let v81 = subLanes!{V}(v53[0], v58[0], limits)
    let v82 = addLanes!{V}(v58[1], v53[1], limits)
    let v83 = subLanes!{V}(v53[1], v58[1], limits)
    let v84 = addLanes!{V}(v54[0], v57[0], limits)
    let v85 = subLanes!{V}(v54[0], v57[0], limits)
    let v86 = addLanes!{V}(v57[1], v54[1], limits)
    let v87 = subLanes!{V}(v54[1], v57[1], limits)
    let v88 = addLanes!{V}(v55[0], v56[0], limits)
    let v89 = subLanes!{V}(v55[0], v56[0], limits)
    let v90 = addLanes!{V}(v56[1], v55[1], limits)
    let v91 = subLanes!{V}(v55[1], v56[1], limits)
    let v92 = rotateLanes!{V, 2896, -2896, 2896, 2896}(v91, v89)
    let v93 = rotateLanes!{V, 2896, -2896, 2896, 2896}(v87, v85)
    let v94 = rotateLanes!{V, 2896, -2896, 2896, 2896}(v83, v81)
    let v95 = rotateLanes!{V, 2896, -2896, 2896, 2896}(v79, v77)
    let v96 = rotateLanes!{V, 2896, -2896, 2896, 2896}(v75, v73)
    let v97 = rotateLanes!{V, 2896, -2896, 2896, 2896}(v71, v69)
    let v98 = rotateLanes!{V, 2896, -2896, 2896, 2896}(v67, v65)
    let v99 = rotateLanes!{V, 2896, -2896, 2896, 2896}(v63, v61)
    return [v62, v66, v70, v74, v78, v82, v86, v90,
            v92[1], v93[1], v94[1], v95[1], v96[1], v97[1], v98[1], v99[1],
            v99[0], v98[0], v97[0], v96[0], v95[0], v94[0], v93[0], v92[0],
            v88, v84, v80, v76, v72, v68, v64, v60]
}

func adstLines8Of8!{V}(at: [*] const V, limits: *const LaneLimits)->[8] V
{
    let v0  = rotateLanes!{V, 401, -4076, 4076, 401}(at[7], at[0])
    let v1  = rotateLanes!{V, 1931, -3612, 3612, 1931}(at[5], at[2])
    let v2  = rotateLanes!{V, 3166, -2598, 2598, 3166}(at[3], at[4])
    let v3  = rotateLanes!{V, 3920, -1189, 1189, 3920}(at[1], at[6])
    let v4  = addLanes!{V}(v0[1], v2[1], limits)
    let v5  = subLanes!{V}(v0[1], v2[1], limits)
    let v6  = addLanes!{V}(v0[0], v2[0], limits)
    let v7  = subLanes!{V}(v0[0], v2[0], limits)
    let v8  = addLanes!{V}(v1[1], v3[1], limits)
    let v9  = subLanes!{V}(v1[1], v3[1], limits)
    let v10 = addLanes!{V}(v1[0], v3[0], limits)
    let v11 = subLanes!{V}(v1[0], v3[0], limits)
    let v12 = rotateLanes!{V, 1567, -3784, 3784, 1567}(v5, v7)
    let v13 = rotateLanes!{V, 3784, -1567, 1567, 3784}(v11, v9)
    let v14 = addLanes!{V}(v4, v8, limits)
    let v15 = subLanes!{V}(v4, v8, limits)
    let v16 = addLanes!{V}(v6, v10, limits)
    let v17 = subLanes!{V}(v6, v10, limits)
    let v18 = rotateLanes!{V, 2896, -2896, 2896, 2896}(v15, v17)
    let v19 = addLanes!{V}(v12[1], v13[0], limits)
    let v20 = subLanes!{V}(v12[1], v13[0], limits)
    let v21 = addLanes!{V}(v12[0], v13[1], limits)
    let v22 = subLanes!{V}(v12[0], v13[1], limits)
    let v23 = rotateLanes!{V, 2896, -2896, 2896, 2896}(v20, v22)
    return [v14, negateLanes!{V}(v19), v23[1], negateLanes!{V}(v18[1]), v18[0], negateLanes!{V}(v23[0]), v21, negateLanes!{V}(v16)]
}

func adstLines16Of16!{V}(at: [*] const V, limits: *const LaneLimits)->[16] V
{
    let v0  = rotateLanes!{V, 201, -4091, 4091, 201}(at[15], at[0])
    let v1  = rotateLanes!{V, 995, -3973, 3973, 995}(at[13], at[2])
    let v2  = rotateLanes!{V, 1751, -3703, 3703, 1751}(at[11], at[4])
    let v3  = rotateLanes!{V, 2440, -3290, 3290, 2440}(at[9], at[6])
    let v4  = rotateLanes!{V, 3035, -2751, 2751, 3035}(at[7], at[8])
    let v5  = rotateLanes!{V, 3513, -2106, 2106, 3513}(at[5], at[10])
    let v6  = rotateLanes!{V, 3857, -1380, 1380, 3857}(at[3], at[12])
    let v7  = rotateLanes!{V, 4052, -601, 601, 4052}(at[1], at[14])
    let v8  = addLanes!{V}(v0[1], v4[1], limits)
    let v9  = subLanes!{V}(v0[1], v4[1], limits)
    let v10 = addLanes!{V}(v0[0], v4[0], limits)
    let v11 = subLanes!{V}(v0[0], v4[0], limits)
    let v12 = addLanes!{V}(v1[1], v5[1], limits)
    let v13 = subLanes!{V}(v1[1], v5[1], limits)
    let v14 = addLanes!{V}(v1[0], v5[0], limits)
    let v15 = subLanes!{V}(v1[0], v5[0], limits)
    let v16 = addLanes!{V}(v2[1], v6[1], limits)
    let v17 = subLanes!{V}(v2[1], v6[1], limits)
    let v18 = addLanes!{V}(v2[0], v6[0], limits)
    let v19 = subLanes!{V}(v2[0], v6[0], limits)
    let v20 = addLanes!{V}(v3[1], v7[1], limits)
    let v21 = subLanes!{V}(v3[1], v7[1], limits)
    let v22 = addLanes!{V}(v3[0], v7[0], limits)
    let v23 = subLanes!{V}(v3[0], v7[0], limits)
    let v24 = rotateLanes!{V, 799, -4017, 4017, 799}(v9, v11)
    let v25 = rotateLanes!{V, 4017, -799, 799, 4017}(v19, v17)
    let v26 = rotateLanes!{V, 3406, -2276, 2276, 3406}(v13, v15)
    let v27 = rotateLanes!{V, 2276, -3406, 3406, 2276}(v23, v21)
    let v28 = addLanes!{V}(v8, v16, limits)
    let v29 = subLanes!{V}(v8, v16, limits)
    let v30 = addLanes!{V}(v10, v18, limits)
    let v31 = subLanes!{V}(v10, v18, limits)
    let v32 = addLanes!{V}(v12, v20, limits)
    let v33 = subLanes!{V}(v12, v20, limits)
    let v34 = addLanes!{V}(v14, v22, limits)
    let v35 = subLanes!{V}(v14, v22, limits)
    let v36 = rotateLanes!{V, 1567, -3784, 3784, 1567}(v29, v31)
    let v37 = rotateLanes!{V, 3784, -1567, 1567, 3784}(v35, v33)
    let v38 = addLanes!{V}(v24[1], v25[0], limits)
    let v39 = subLanes!{V}(v24[1], v25[0], limits)
    let v40 = addLanes!{V}(v24[0], v25[1], limits)
    let v41 = subLanes!{V}(v24[0], v25[1], limits)
    let v42 = addLanes!{V}(v26[1], v27[0], limits)
    let v43 = subLanes!{V}(v26[1], v27[0], limits)
    let v44 = addLanes!{V}(v26[0], v27[1], limits)
    let v45 = subLanes!{V}(v26[0], v27[1], limits)
    let v46 = rotateLanes!{V, 1567, -3784, 3784, 1567}(v39, v41)
    let v47 = rotateLanes!{V, 3784, -1567, 1567, 3784}(v45, v43)
    let v48 = addLanes!{V}(v28, v32, limits)
    let v49 = subLanes!{V}(v28, v32, limits)
    let v50 = addLanes!{V}(v30, v34, limits)
    let v51 = subLanes!{V}(v30, v34, limits)
    let v52 = rotateLanes!{V, 2896, -2896, 2896, 2896}(v49, v51)
    let v53 = addLanes!{V}(v36[1], v37[0], limits)
    let v54 = subLanes!{V}(v36[1], v37[0], limits)
    let v55 = addLanes!{V}(v36[0], v37[1], limits)
    let v56 = subLanes!{V}(v36[0], v37[1], limits)
    let v57 = rotateLanes!{V, 2896, -2896, 2896, 2896}(v54, v56)
    let v58 = addLanes!{V}(v38, v42, limits)
    let v59 = subLanes!{V}(v38, v42, limits)
    let v60 = addLanes!{V}(v40, v44, limits)
    let v61 = subLanes!{V}(v40, v44, limits)
    let v62 = rotateLanes!{V, 2896, -2896, 2896, 2896}(v59, v61)
    let v63 = addLanes!{V}(v46[1], v47[0], limits)
    let v64 = subLanes!{V}(v46[1], v47[0], limits)
    let v65 = addLanes!{V}(v46[0], v47[1], limits)
    let v66 = subLanes!{V}(v46[0], v47[1], limits)
    let v67 = rotateLanes!{V, 2896, -2896, 2896, 2896}(v64, v66)
    return [v48, negateLanes!{V}(v58), v63, negateLanes!{V}(v53), v57[1], negateLanes!{V}(v67[1]), v62[1], negateLanes!{V}(v52[1]),
            v52[0], negateLanes!{V}(v62[0]), v67[0], negateLanes!{V}(v57[0]), v55, negateLanes!{V}(v65), v60, negateLanes!{V}(v50)]
}

func adstLines16Of8!{V}(at: [*] const V, limits: *const LaneLimits)->[16] V
{
    let v0  = scaleLanes!{V, -4091}(at[0])
    let v1  = scaleLanes!{V, 201}(at[0])
    let v2  = scaleLanes!{V, -3973}(at[2])
    let v3  = scaleLanes!{V, 995}(at[2])
    let v4  = scaleLanes!{V, -3703}(at[4])
    let v5  = scaleLanes!{V, 1751}(at[4])
    let v6  = scaleLanes!{V, -3290}(at[6])
    let v7  = scaleLanes!{V, 2440}(at[6])
    let v8  = scaleLanes!{V, 3035}(at[7])
    let v9  = scaleLanes!{V, 2751}(at[7])
    let v10 = scaleLanes!{V, 3513}(at[5])
    let v11 = scaleLanes!{V, 2106}(at[5])
    let v12 = scaleLanes!{V, 3857}(at[3])
    let v13 = scaleLanes!{V, 1380}(at[3])
    let v14 = scaleLanes!{V, 4052}(at[1])
    let v15 = scaleLanes!{V, 601}(at[1])
    let v16 = addLanes!{V}(v1, v9, limits)
    let v17 = subLanes!{V}(v1, v9, limits)
    let v18 = addLanes!{V}(v0, v8, limits)
    let v19 = subLanes!{V}(v0, v8, limits)
    let v20 = addLanes!{V}(v3, v11, limits)
    let v21 = subLanes!{V}(v3, v11, limits)
    let v22 = addLanes!{V}(v2, v10, limits)
    let v23 = subLanes!{V}(v2, v10, limits)
    let v24 = addLanes!{V}(v5, v13, limits)
    let v25 = subLanes!{V}(v5, v13, limits)
    let v26 = addLanes!{V}(v4, v12, limits)
    let v27 = subLanes!{V}(v4, v12, limits)
    let v28 = addLanes!{V}(v7, v15, limits)
    let v29 = subLanes!{V}(v7, v15, limits)
    let v30 = addLanes!{V}(v6, v14, limits)
    let v31 = subLanes!{V}(v6, v14, limits)
    let v32 = rotateLanes!{V, 799, -4017, 4017, 799}(v17, v19)
    let v33 = rotateLanes!{V, 4017, -799, 799, 4017}(v27, v25)
    let v34 = rotateLanes!{V, 3406, -2276, 2276, 3406}(v21, v23)
    let v35 = rotateLanes!{V, 2276, -3406, 3406, 2276}(v31, v29)
    let v36 = addLanes!{V}(v16, v24, limits)
    let v37 = subLanes!{V}(v16, v24, limits)
    let v38 = addLanes!{V}(v18, v26, limits)
    let v39 = subLanes!{V}(v18, v26, limits)
    let v40 = addLanes!{V}(v20, v28, limits)
    let v41 = subLanes!{V}(v20, v28, limits)
    let v42 = addLanes!{V}(v22, v30, limits)
    let v43 = subLanes!{V}(v22, v30, limits)
    let v44 = rotateLanes!{V, 1567, -3784, 3784, 1567}(v37, v39)
    let v45 = rotateLanes!{V, 3784, -1567, 1567, 3784}(v43, v41)
    let v46 = addLanes!{V}(v32[1], v33[0], limits)
    let v47 = subLanes!{V}(v32[1], v33[0], limits)
    let v48 = addLanes!{V}(v32[0], v33[1], limits)
    let v49 = subLanes!{V}(v32[0], v33[1], limits)
    let v50 = addLanes!{V}(v34[1], v35[0], limits)
    let v51 = subLanes!{V}(v34[1], v35[0], limits)
    let v52 = addLanes!{V}(v34[0], v35[1], limits)
    let v53 = subLanes!{V}(v34[0], v35[1], limits)
    let v54 = rotateLanes!{V, 1567, -3784, 3784, 1567}(v47, v49)
    let v55 = rotateLanes!{V, 3784, -1567, 1567, 3784}(v53, v51)
    let v56 = addLanes!{V}(v36, v40, limits)
    let v57 = subLanes!{V}(v36, v40, limits)
    let v58 = addLanes!{V}(v38, v42, limits)
    let v59 = subLanes!{V}(v38, v42, limits)
    let v60 = rotateLanes!{V, 2896, -2896, 2896, 2896}(v57, v59)
    let v61 = addLanes!{V}(v44[1], v45[0], limits)
    let v62 = subLanes!{V}(v44[1], v45[0], limits)
    let v63 = addLanes!{V}(v44[0], v45[1], limits)
    let v64 = subLanes!{V}(v44[0], v45[1], limits)
    let v65 = rotateLanes!{V, 2896, -2896, 2896, 2896}(v62, v64)
    let v66 = addLanes!{V}(v46, v50, limits)
    let v67 = subLanes!{V}(v46, v50, limits)
    let v68 = addLanes!{V}(v48, v52, limits)
    let v69 = subLanes!{V}(v48, v52, limits)
    let v70 = rotateLanes!{V, 2896, -2896, 2896, 2896}(v67, v69)
    let v71 = addLanes!{V}(v54[1], v55[0], limits)
    let v72 = subLanes!{V}(v54[1], v55[0], limits)
    let v73 = addLanes!{V}(v54[0], v55[1], limits)
    let v74 = subLanes!{V}(v54[0], v55[1], limits)
    let v75 = rotateLanes!{V, 2896, -2896, 2896, 2896}(v72, v74)
    return [v56, negateLanes!{V}(v66), v71, negateLanes!{V}(v61), v65[1], negateLanes!{V}(v75[1]), v70[1], negateLanes!{V}(v60[1]),
            v60[0], negateLanes!{V}(v70[0]), v75[0], negateLanes!{V}(v65[0]), v63, negateLanes!{V}(v73), v68, negateLanes!{V}(v58)]
}

// Transforms `Size` lines `step` apart, of which the first `Active` ones may differ from zero.
func inverseDct!{V, Size: u32, Active: u32}(at: [*] const V, step: u32, limits: *const LaneLimits)->[Size] V
{
    var result: [Size] V
    #static if Active == 1
    {
        let flat = scaleLanes!{V, 2896}(at[0])
        for index in Size
        {
            result[index] = flat
        }
    }
    else if Size == 4
    {
        result = Active == 2 ? dctLines4Of2!{V}(at, step, limits) : dctLines4Of4!{V}(at, step, limits)
    }
    else
    {
        const Half = Size / 2
        let even = inverseDct!{V, Half, Active / 2}(at, 2 * step, limits)
        var odd: [Half] V
        #static if Size == 8 and Active == 8
        {
            odd = oddLines8Of8!{V}(at, step, limits)
        }
        else if Size == 8 and Active == 4
        {
            odd = oddLines8Of4!{V}(at, step, limits)
        }
        else if Size == 8 and Active == 2
        {
            odd = oddLines8Of2!{V}(at, step, limits)
        }
        else if Size == 16 and Active == 16
        {
            odd = oddLines16Of16!{V}(at, step, limits)
        }
        else if Size == 16 and Active == 8
        {
            odd = oddLines16Of8!{V}(at, step, limits)
        }
        else if Size == 16 and Active == 4
        {
            odd = oddLines16Of4!{V}(at, step, limits)
        }
        else if Size == 16 and Active == 2
        {
            odd = oddLines16Of2!{V}(at, step, limits)
        }
        else if Size == 32 and Active == 32
        {
            odd = oddLines32Of32!{V}(at, step, limits)
        }
        else if Size == 32 and Active == 16
        {
            odd = oddLines32Of16!{V}(at, step, limits)
        }
        else if Size == 32 and Active == 8
        {
            odd = oddLines32Of8!{V}(at, step, limits)
        }
        else if Size == 32 and Active == 4
        {
            odd = oddLines32Of4!{V}(at, step, limits)
        }
        else if Size == 64 and Active == 32
        {
            odd = oddLines64Of32!{V}(at, step, limits)
        }
        else if Size == 64 and Active == 16
        {
            odd = oddLines64Of16!{V}(at, step, limits)
        }
        else if Size == 64 and Active == 8
        {
            odd = oddLines64Of8!{V}(at, step, limits)
        }

        for index in Half
        {
            result[index] = addLanes!{V}(even[index], odd[index], limits)
            result[Size - 1 - index] = subLanes!{V}(even[index], odd[index], limits)
        }
    }

    return result
}
