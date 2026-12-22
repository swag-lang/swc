//! Format: AV1 inverse transforms.
//! Role: Turns dequantized coefficients into a residual and adds it to the prediction.
//
#global namespace Av1
#global internal

using Core, Core.Math

// Width by height, numbered as in the format.
enum TransformSize: u8
{
    Size4x4
    Size8x8
    Size16x16
    Size32x32
    Size64x64
    Size4x8
    Size8x4
    Size8x16
    Size16x8
    Size16x32
    Size32x16
    Size32x64
    Size64x32
    Size4x16
    Size16x4
    Size8x32
    Size32x8
    Size16x64
    Size64x16
}

// The transform down the columns, then the one along the rows, numbered as in the format.
enum TransformType: u8
{
    DctDct
    AdstDct
    DctAdst
    AdstAdst
    FlipAdstDct
    DctFlipAdst
    FlipAdstFlipAdst
    AdstFlipAdst
    FlipAdstAdst
    Identity
    DctIdentity
    IdentityDct
    AdstIdentity
    IdentityAdst
    FlipAdstIdentity
    IdentityFlipAdst
}

const TransformWidthLog2:  [19] u8 = [2, 3, 4, 5, 6, 2, 3, 3, 4, 4, 5, 5, 6, 2, 4, 3, 5, 4, 6]
const TransformHeightLog2: [19] u8 = [2, 3, 4, 5, 6, 3, 2, 4, 3, 5, 4, 6, 5, 4, 2, 5, 3, 6, 4]

private enum LineTransform: u8
{
    Dct
    Adst
    FlipAdst
    Identity
}

private const ColumnTransforms: [16] LineTransform = [
    .Dct, .Adst, .Dct, .Adst, .FlipAdst, .Dct, .FlipAdst, .Adst, .FlipAdst, .Identity,
    .Dct, .Identity, .Adst, .Identity, .FlipAdst, .Identity]
private const RowTransforms: [16] LineTransform = [
    .Dct, .Dct, .Adst, .Adst, .Dct, .FlipAdst, .FlipAdst, .FlipAdst, .Adst, .Identity,
    .Identity, .Dct, .Identity, .Adst, .Identity, .FlipAdst]

// Bits dropped between the two passes, by transform size.
private const RowShifts: [19] u8 = [0, 1, 2, 2, 2, 0, 0, 1, 1, 1, 1, 1, 1, 1, 1, 2, 2, 2, 2]

// 4096 times the cosine of index * pi / 128.
private const Cosines: [65] s32 = [
    4096, 4095, 4091, 4085, 4076, 4065, 4052, 4036, 4017, 3996, 3973, 3948, 3920, 3889, 3857, 3822,
    3784, 3745, 3703, 3659, 3612, 3564, 3513, 3461, 3406, 3349, 3290, 3229, 3166, 3102, 3035, 2967,
    2896, 2824, 2751, 2675, 2598, 2520, 2440, 2359, 2276, 2191, 2106, 2019, 1931, 1842, 1751, 1660,
    1567, 1474, 1380, 1285, 1189, 1092, 995, 897, 799, 700, 601, 501, 401, 301, 201, 101, 0]

private func cosine(angle: s32)->s32
{
    let turn = angle & 255
    if turn <= 64
    {
        return Cosines[turn]
    }

    return turn <= 192 ? -Cosines[abs(turn - 128)] : Cosines[256 - turn]
}

private func reverseBits(count: u32, value: s32)->s32
{
    var result = 0_s32
    for bit in count
    {
        result = (result << 1) | ((value >> bit) & 1)
    }

    return result
}

// Four lines of a transform side by side. Sums past 32 bits wrap, which only corrupt streams reach.
private struct Lines
{
    at:   [64] Simd.S32x4
    low:  Simd.S32x4
    high: Simd.S32x4
}

private impl Lines
{
    mtd rotate(a, b, angle: s32, exchange = false)
    {
        let cos    = cosine(angle)
        let sin    = cosine(angle - 64)
        let first  = (.at[a] * cos - .at[b] * sin + 2048) >> 12
        let second = (.at[a] * sin + .at[b] * cos + 2048) >> 12
        .at[a] = exchange ? second : first
        .at[b] = exchange ? first : second
    }

    mtd combine(a, b: s32, exchange = false)
    {
        let sum        = .limit(.at[a] + .at[b])
        let difference = .limit(exchange ? .at[b] - .at[a] : .at[a] - .at[b])
        .at[a] = exchange ? difference : sum
        .at[b] = exchange ? sum : difference
    }

    #[Swag.Inline]
    mtd const limit(value: Simd.S32x4)->Simd.S32x4 => max(min(value, .high), .low)

    mtd dct(n: u32)
    {
        let input = .at
        for index in 1_s32 << n
        {
            .at[index] = input[reverseBits(n, index)]
        }

        if n == 6
        {
            for i in 16_s32
            {
                .rotate(32 + i, 63 - i, 63 - 4 * reverseBits(4, i))
            }
        }

        if n >= 5
        {
            for i in 8_s32
            {
                .rotate(16 + i, 31 - i, 6 + (reverseBits(3, 7 - i) << 3))
            }
        }

        if n == 6
        {
            for i in 16_s32
            {
                .combine(32 + i * 2, 33 + i * 2, (i & 1) != 0)
            }
        }

        if n >= 4
        {
            for i in 4_s32
            {
                .rotate(8 + i, 15 - i, 12 + (reverseBits(2, 3 - i) << 4))
            }
        }

        if n >= 5
        {
            for i in 8_s32
            {
                .combine(16 + 2 * i, 17 + 2 * i, (i & 1) != 0)
            }
        }

        if n == 6
        {
            for i in 4_s32
            {
                for j in 2_s32
                {
                    .rotate(62 - i * 4 - j, 33 + i * 4 + j, 60 - 16 * reverseBits(2, i) + 64 * j, true)
                }
            }
        }

        if n >= 3
        {
            for i in 2_s32
            {
                .rotate(4 + i, 7 - i, 56 - 32 * i)
            }
        }

        if n >= 4
        {
            for i in 4_s32
            {
                .combine(8 + 2 * i, 9 + 2 * i, (i & 1) != 0)
            }
        }

        if n >= 5
        {
            for i in 2_s32
            {
                for j in 2_s32
                {
                    .rotate(30 - 4 * i - j, 17 + 4 * i + j, 24 + (j << 6) + ((1 - i) << 5), true)
                }
            }
        }

        if n == 6
        {
            for i in 8_s32
            {
                for j in 2_s32
                {
                    .combine(32 + i * 4 + j, 35 + i * 4 - j, (i & 1) != 0)
                }
            }
        }

        for i in 2_s32
        {
            .rotate(2 * i, 2 * i + 1, 32 + 16 * i, i == 0)
        }

        if n >= 3
        {
            for i in 2_s32
            {
                .combine(4 + 2 * i, 5 + 2 * i, i != 0)
            }
        }

        if n >= 4
        {
            for i in 2_s32
            {
                .rotate(14 - i, 9 + i, 48 + 64 * i, true)
            }
        }

        if n >= 5
        {
            for i in 4_s32
            {
                for j in 2_s32
                {
                    .combine(16 + 4 * i + j, 19 + 4 * i - j, (i & 1) != 0)
                }
            }
        }

        if n == 6
        {
            for i in 2_s32
            {
                for j in 4_s32
                {
                    .rotate(61 - i * 8 - j, 34 + i * 8 + j, 56 - i * 32 + (j >> 1) * 64, true)
                }
            }
        }

        for i in 2_s32
        {
            .combine(i, 3 - i)
        }

        if n >= 3
        {
            .rotate(6, 5, 32, true)
        }

        if n >= 4
        {
            for i in 2_s32
            {
                for j in 2_s32
                {
                    .combine(8 + 4 * i + j, 11 + 4 * i - j, i != 0)
                }
            }
        }

        if n >= 5
        {
            for i in 4_s32
            {
                .rotate(29 - i, 18 + i, 48 + (i >> 1) * 64, true)
            }
        }

        if n == 6
        {
            for i in 4_s32
            {
                for j in 4_s32
                {
                    .combine(32 + 8 * i + j, 39 + 8 * i - j, (i & 1) != 0)
                }
            }
        }

        if n >= 3
        {
            for i in 4_s32
            {
                .combine(i, 7 - i)
            }
        }

        if n >= 4
        {
            for i in 2_s32
            {
                .rotate(13 - i, 10 + i, 32, true)
            }
        }

        if n >= 5
        {
            for i in 2_s32
            {
                for j in 4_s32
                {
                    .combine(16 + i * 8 + j, 23 + i * 8 - j, i != 0)
                }
            }
        }

        if n == 6
        {
            for i in 8_s32
            {
                .rotate(59 - i, 36 + i, i < 4 ? 48 : 112, true)
            }
        }

        if n >= 4
        {
            for i in 8_s32
            {
                .combine(i, 15 - i)
            }
        }

        if n >= 5
        {
            for i in 4_s32
            {
                .rotate(27 - i, 20 + i, 32, true)
            }
        }

        if n == 6
        {
            for i in 8_s32
            {
                .combine(32 + i, 47 - i)
                .combine(48 + i, 63 - i, true)
            }
        }

        if n >= 5
        {
            for i in 16_s32
            {
                .combine(i, 31 - i)
            }
        }

        if n == 6
        {
            for i in 8_s32
            {
                .rotate(55 - i, 40 + i, 32, true)
            }

            for i in 32_s32
            {
                .combine(i, 63 - i)
            }
        }
    }

    mtd adst4()
    {
        const Sin1 = 1321_s32
        const Sin2 = 2482_s32
        const Sin3 = 3344_s32
        const Sin4 = 3803_s32
        let first  = .at[0] * Sin1 + .at[2] * Sin4 + .at[3] * Sin2
        let second = .at[0] * Sin2 - .at[2] * Sin1 - .at[3] * Sin4
        let middle = .at[1] * Sin3
        let third  = (.at[0] - .at[2] + .at[3]) * Sin3
        .at[0] = (first + middle + 2048) >> 12
        .at[1] = (second + middle + 2048) >> 12
        .at[2] = (third + 2048) >> 12
        .at[3] = (first + second - middle + 2048) >> 12
    }

    mtd adst(n: u32)
    {
        if n == 2
        {
            .adst4()
            return
        }

        let count = 1_s32 << n
        var copy  = .at
        for index in count
        {
            .at[index] = copy[index & 1 ? index - 1 : count - index - 1]
        }

        if n == 3
        {
            for i in 4_s32
            {
                .rotate(2 * i, 2 * i + 1, 60 - 16 * i, true)
            }

            for i in 4_s32
            {
                .combine(i, 4 + i)
            }

            for i in 2_s32
            {
                .rotate(4 + 3 * i, 5 + i, 48 - 32 * i, true)
            }
        }
        else
        {
            for i in 8_s32
            {
                .rotate(2 * i, 2 * i + 1, 62 - 8 * i, true)
            }

            for i in 8_s32
            {
                .combine(i, 8 + i)
            }

            for i in 2_s32
            {
                .rotate(8 + 2 * i, 9 + 2 * i, 56 - 32 * i, true)
                .rotate(13 + 2 * i, 12 + 2 * i, 8 + 32 * i, true)
            }

            for j in 2_s32
            {
                for i in 4_s32
                {
                    .combine(8 * j + i, 4 + 8 * j + i)
                }

                for i in 2_s32
                {
                    .rotate(4 + 8 * j + 3 * i, 5 + 8 * j + i, 48 - 32 * i, true)
                }
            }
        }

        for j in count / 4
        {
            for i in 2_s32
            {
                .combine(4 * j + i, 2 + 4 * j + i)
            }

            .rotate(2 + 4 * j, 3 + 4 * j, 32, true)
        }

        copy = .at
        for i in count
        {
            let a      = (i >> 3) & 1
            let b      = ((i >> 2) ^ (i >> 3)) & 1
            let c      = ((i >> 1) ^ (i >> 2)) & 1
            let d      = (i ^ (i >> 1)) & 1
            let source = ((d << 3) | (c << 2) | (b << 1) | a) >> (4 - n)
            .at[i] = i & 1 ? -copy[source] : copy[source]
        }
    }

    mtd identity(n: u32)
    {
        for index in 1_u32 << n
        {
            let value = .at[index]
            switch n
            {
            // The multiples of 4096 stay out of the products, which fit 32 bits at every depth.
            case 2:  .at[index] = value + ((value * 1697 + 2048) >> 12)
            case 3:  .at[index] = value + value
            case 4:  .at[index] = value + value + ((value * 3394 + 2048) >> 12)
            default: .at[index] = value << 2
            }
        }
    }

    mtd hadamard(shift: u8)
    {
        var a = .at[0] >> shift
        var c = .at[1] >> shift
        var d = .at[2] >> shift
        var b = .at[3] >> shift
        a += c
        d -= b
        let e = (a - d) >> 1
        b      = e - b
        c      = e - c
        .at[0] = a - b
        .at[1] = b
        .at[2] = c
        .at[3] = d + c
    }

    mtd apply(kind: LineTransform, n: u32)
    {
        switch kind
        {
        case .Dct:             .dct(n)
        case .Adst, .FlipAdst: .adst(n)
        case .Identity:        .identity(n)
        }
    }

    mtd setRange(bits: u32)
    {
        .low  = Simd.splat(-(1_s32 << (bits - 1)))
        .high = Simd.splat((1_s32 << (bits - 1)) - 1)
    }
}

// Adds the inverse transform of a block to its prediction, and clears the coefficients it read.
//
// `coefficients` holds the dequantized block row by row, each limited to `bitDepth` + 8 signed bits.
// A row holds min(32, width) of them, as sides of 64 samples only code their first 32.
// `columns` and `rows` count the leading ones that may differ from zero, from 1 to 32: the smaller,
// the faster. A lossless block is always 4x4 and ignores `kind`.
func addInverseTransform!{T}(destination: [*] T, stride: u32, coefficients: [*] s32, size: TransformSize, kind: TransformType, lossless: bool, columns, rows, bitDepth: u32)
{
    let widthLog2  = cast(u32, TransformWidthLog2[cast(u32, size)])
    let heightLog2 = cast(u32, TransformHeightLog2[cast(u32, size)])
    let width      = 1_u32 << widthLog2
    let height     = 1_u32 << heightLog2
    let codedWidth = min(width, 32_u32)
    let codedRows  = min((rows + 3) & ~3_u32, height)
    let rowKind    = RowTransforms[cast(u32, kind)]
    let columnKind = ColumnTransforms[cast(u32, kind)]
    let skewed     = widthLog2 + 1 == heightLog2 or heightLog2 + 1 == widthLog2
    let rowShift   = lossless ? 0_u32 : cast(u32, RowShifts[cast(u32, size)])
    let columnBits = max(bitDepth + 6, 16_u32)

    // Four rows go through the lines at a time, a lane each. The block keeps them turned, so that
    // four consecutive values are a column of the group.
    var lines:  Lines = undefined
    var passed: [16, 64] Simd.S32x4
    lines.setRange(bitDepth + 8)
    let columnLow  = Simd.splat(-(1_s32 << (columnBits - 1)))
    let columnHigh = Simd.splat((1_s32 << (columnBits - 1)) - 1)
    for group in codedRows / 4
    {
        let source = coefficients + group * 4 * codedWidth
        for column in width
        {
            var line = Simd.splat(0_s32)
            if column < columns
            {
                line = [source[column], source[codedWidth + column], source[2 * codedWidth + column], source[3 * codedWidth + column]]
            }

            lines.at[column] = skewed ? (line * 2896 + 2048) >> 12 : line
        }

        if lossless
        {
            lines.hadamard(2)
        }
        else
        {
            lines.apply(rowKind, widthLog2)
        }

        let half = Simd.splat(rowShift ? 1_s32 << (rowShift - 1) : 0_s32)
        for column in width
        {
            let value = (lines.at[column] + half) >> cast(u8, rowShift)
            passed[group, column] = max(min(value, columnHigh), columnLow)
        }
    }

    Memory.clear(coefficients, codedRows * codedWidth * #sizeof(s32))

    lines.setRange(columnBits)
    let maximum   = maximumSample!{T}(bitDepth)
    let flipRows  = not lossless and columnKind == .FlipAdst
    let flipWidth = not lossless and rowKind == .FlipAdst
    for group in width / 4
    {
        for row in height / 4
        {
            var square: [4] Simd.U32x4
            for column in 4_u32
            {
                square[column] = cast #bit(Simd.U32x4, passed[row, group * 4 + column])
            }

            Simd.transpose4x4(ref square)
            for index in 4_u32
            {
                lines.at[row * 4 + index] = cast #bit(Simd.S32x4, square[index])
            }
        }

        if lossless
        {
            lines.hadamard(0)
        }
        else
        {
            lines.apply(columnKind, heightLog2)
        }

        for row in height
        {
            let line     = destination + cast(u64, flipRows ? height - 1 - row : row) * stride
            let residual = lossless ? lines.at[row] : (lines.at[row] + 8) >> 4
            for lane in 4_u32
            {
                let column = group * 4 + lane
                let output = line + (flipWidth ? width - 1 - column : column)
                output[0] = cast(T, clamp(cast(s32, output[0]) + residual[lane], 0, maximum))
            }
        }
    }
}
