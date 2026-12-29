//! Format: MPEG-1 and MPEG-2 video (ISO/IEC 11172-2 and 13818-2) decoder component.
//! Supported: Coefficient decoding with both coefficient tables, inverse quantisation, mismatch control, and reconstruction of 8 by 8 blocks.
//! Not supported: Samples wider than eight bits.
//! Role: This file owns the block layer and the residual it adds to a prediction.
//
// The inverse transform is not specified bit for bit. This decoder uses the one the MPEG-4 Part 2
// decoder uses, whose integer arithmetic is that of the `simple` transform of FFmpeg.
//
#global #[Swag.StrictSafety]
#global namespace Mpeg2
#global internal

using Core, Core.Errors, Core.Math

// What a reconstructed coefficient may reach, clause 7.4.3.
private const CoefficientCeil = 2047_s32

// Where a block in pairs keeps the coefficient of the highest frequencies.
private const LastPosition = Mpeg4.pairedPosition(7, 7)

impl SliceDecoder
{
    // Reads the direct current of an intra block, clause 7.2.1, scaled for the transform.
    private mtd readDc(component: u64)->s32 fail
    {
        let sizes: [..] const s16 = component ? ChromaDcSizes : LumaDcSizes
        var size:  s32
        if not .reader.code(sizes, DcSizeBits, ref size)
        {
            fail InvalidFormatError{"MPEG-2 intra block states an unknown direct current"}
        }

        if size
        {
            // A difference whose first bit is clear is negative.
            let bits  = cast(u32, size)
            let coded = cast(s32, .reader.read(bits))
            let half  = 1_s32 << (bits - 1)
            .dcPredictors[component] += coded >= half ? coded : coded + 1 - 2 * half
        }

        let value     = .dcPredictors[component]
        let precision = .picture.dcPrecision
        if value < 0 or value >= 256_s32 << precision
        {
            fail InvalidFormatError{"MPEG-2 direct current leaves its range"}
        }

        return value << (3 - precision)
    }

    // Reads one coded block and leaves its samples or its residual in `samples`, clause 7.2.
    mtd readBlock!{Intra: bool}(component: u64) fail
    {
        let scan    = .scan
        let scale   = .quantiserScale
        let isMpeg1 = .isMpeg1
        #static if Intra
        {
            let weights: *const WeightMatrix = component ? ref .weights.intraChroma : ref .weights.intra
            let table   = .picture.intraVlcFormat ? ref CoefficientsOne : ref CoefficientsZero
            let dc      = try .readDc(component)
            .block[0] = cast(s16, dc)

            var sum    = dc
            var at     = 1_u64
            var bitPos = .reader.bitPos
        }
        else
        {
            let weights: *const WeightMatrix = component ? ref .weights.interChroma : ref .weights.inter
            let table   = ref CoefficientsZero

            var sum    = 0_s32
            var at     = 0_u64
            var bitPos = .reader.bitPos
        }

        let data = .reader.data
        for
        {
            let window = Swag.byteSwap(Slice.loadAt!{u64}(data, bitPos >> 3)) << cast(u32, bitPos & 7)
            var entry  = table.entries[coefficientIndex(cast(u32, window >> 48))]
            #static if not Intra
            {
                // The first coefficient cannot end the block, so its commonest value takes one
                // bit less, clause 7.2.2.2.
                if not at and window >> 63
                {
                    entry = (1 << 16) | 1
                }
            }

            var level = cast(s32, entry >> 16)
            var isNegative: bool
            if level
            {
                let length = entry & 31
                isNegative = ((window << length) >> 63) != 0
                at         += cast(u64, (entry >> 5) & 31)
                bitPos     += length + 1
            }
            else if entry & CoefficientEnd
            {
                bitPos += entry & 31
                break
            }
            else if entry & CoefficientEscape
            {
                at += cast(u64, (window << 6) >> 58)
                if isMpeg1
                {
                    // Eight bits, or sixteen where the first eight cannot tell, Table 2-B.5g.
                    level  = cast(s32, cast #bit(s64, window << 12) >> 56)
                    bitPos += 20
                    if (level & 127) == 0
                    {
                        let extended = cast(s32, (window << 20) >> 56)
                        level  = level ? extended - 256 : extended
                        bitPos += 8
                    }
                }
                else
                {
                    level  = cast(s32, cast #bit(s64, window << 12) >> 52)
                    bitPos += 24
                }

                if not level or level == -2048
                {
                    fail InvalidFormatError{"MPEG-2 escape states a forbidden level"}
                }

                isNegative = level < 0
                level      = Math.abs(level)
            }
            else
            {
                fail InvalidFormatError{"MPEG-2 block states an unknown coefficient"}
            }

            if at >= 64
            {
                fail InvalidFormatError{"MPEG-2 block codes more coefficients than a block holds"}
            }

            let position = cast(u64, scan[at])
            let weight   = cast(s32, (deref weights)[position])
            #static if Intra
            {
                var value = (level * scale * weight) >> 4
            }
            else
            {
                var value = ((2 * level + 1) * scale * weight) >> 5
            }

            if isMpeg1 and value
            {
                // MPEG-1 keeps the transform inputs odd instead of controlling their sum.
                value = (value - 1) | 1
            }

            value = Math.min(value, CoefficientCeil + cast(s32, isNegative))
            value = isNegative ? -value : value
            .block[position] = cast(s16, value)
            sum   += value
            at    += 1
        }

        .reader.bitPos = bitPos
        if not isMpeg1 and (sum & 1) == 0
        {
            // Mismatch control, clause 7.4.4.
            .block[LastPosition] ^= 1
        }

        Mpeg4.inverseTransformPaired(ref .block, ref .samples)
        let zero = Simd.splatWide(0_s16)
        for part in 4_u64
        {
            Slice.storeAt(.block, part * 16, zero)
        }
    }

    // Writes the samples of an intra block, or adds a residual to the prediction.
    mtd const writeBlock!{Intra: bool}(target: [..] u8, stride: u64)
    {
        for pair in 4_u64
        {
            let rows   = Slice.loadAt!{Simd.S16x16}(.samples, pair * 16)
            let first  = pair * 2 * stride
            let second = first + stride
            var upper  = Simd.lowHalf(rows)
            var lower  = Simd.highHalf(rows)
            #static if not Intra
            {
                upper = Simd.addSaturating(upper, cast #bit(Simd.S16x8, Simd.widenLow(loadPixels(target, first))))
                lower = Simd.addSaturating(lower, cast #bit(Simd.S16x8, Simd.widenLow(loadPixels(target, second))))
            }

            storeLow8(target, first, Simd.packUnsigned(upper, upper))
            storeLow8(target, second, Simd.packUnsigned(lower, lower))
        }
    }
}
