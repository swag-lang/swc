//! Format: JPEG XL variable-size inverse transforms.
//! Role: Turns dequantized coefficients of every block shape into samples.

#global namespace Jxl
#global private

using Core.Math.Simd, Core.Math
using Swag, Core

const MaximumTransformSide = 256_u32

#[Swag.Compiler]
func buildInverseFactors()->[254] f32
{
    // Factors of each even and odd split, from length 4 to length 256.
    var result: [254] f32
    var index:  u32
    var half = 2_u32
    while half <= MaximumTransformSide / 2
    {
        for i in half
        {
            result[index] = cast(f32, 0.5 / Math.cos((2 * cast(f64, i) + 1) * Math.ConstF64.Pi / (4 * cast(f64, half))))
            index         += 1
        }

        half *= 2
    }

    return result
}

const InverseFactors: [254] f32 = #run buildInverseFactors()
const Root2 = 1.41421356237_f32

// Transforms four or eight columns at a time. `N` is a power of two up to 256.
func inverseColumns!{N: u32, V}(source: [*] const f32, sourceStride: u32, target: [*] f32, targetStride: u32)
{
    const Lanes = cast(u32, #sizeof(V) / #sizeof(f32))

    #[Swag.Inline]
    func load(from: [*] const f32)->V => cast([*] const V, from)[0]

    #[Swag.Inline]
    func store(into: [*] f32, value: V) { cast([*] V, into)[0] = value; }

    #static switch N
    {
    case 1:
        store(target, load(source))

    case 2:
        let a = load(source)
        let b = load(source + sourceStride)
        store(target, a + b)
        store(target + targetStride, a - b)

    case 4:

        // The two halves of length two are expanded in place, which keeps them in registers.
        let first  = load(source)
        let second = load(source + sourceStride)
        let third  = load(source + 2 * sourceStride)
        let fourth = load(source + 3 * sourceStride)
        let start  = second * Root2
        let rest   = fourth + second
        let a      = first + third
        let b      = first - third
        let c      = (start + rest) * InverseFactors[0]
        let d      = (start - rest) * InverseFactors[1]
        store(target, a + c)
        store(target + targetStride, b + d)
        store(target + 2 * targetStride, b - d)
        store(target + 3 * targetStride, a - c)

    default:
        const Half = N / 2
        var work: [N * Lanes] f32
        let even = work.buffer
        let odd  = even + Half * Lanes
        for i in Half
        {
            store(even + i * Lanes, load(source + 2 * i * sourceStride))
        }

        var previous = load(source + sourceStride)
        store(odd, previous * Root2)
        for i in 1 until Half
        {
            let value = load(source + (2 * i + 1) * sourceStride)
            store(odd + i * Lanes, value + previous)
            previous = value
        }

        inverseColumns!{Half, V}(even, Lanes, even, Lanes)
        inverseColumns!{Half, V}(odd, Lanes, odd, Lanes)
        for i in Half
        {
            let a = load(even + i * Lanes)
            let b = load(odd + i * Lanes) * InverseFactors[Half - 2 + i]
            store(target + i * targetStride, a + b)
            store(target + (N - 1 - i) * targetStride, a - b)
        }
    }
}

// Every width is a power of two from four to 256.
func inverseLines(length, width: u32, source: [*] const f32, sourceStride: u32, target: [*] f32, targetStride: u32)
{
    func run!{V}(length, width: u32, source: [*] const f32, sourceStride: u32, target: [*] f32, targetStride: u32)
    {
        const Lanes = cast(u32, #sizeof(V) / #sizeof(f32))
        var x: u32
        while x < width
        {
            let from   = source + x
            let output = target + x
            switch length
            {
            case 4:   inverseColumns!{4, V}(from, sourceStride, output, targetStride)
            case 8:   inverseColumns!{8, V}(from, sourceStride, output, targetStride)
            case 16:  inverseColumns!{16, V}(from, sourceStride, output, targetStride)
            case 32:  inverseColumns!{32, V}(from, sourceStride, output, targetStride)
            case 64:  inverseColumns!{64, V}(from, sourceStride, output, targetStride)
            case 128: inverseColumns!{128, V}(from, sourceStride, output, targetStride)
            default:  inverseColumns!{256, V}(from, sourceStride, output, targetStride)
            }

            x += Lanes
        }
    }

    if width >= 8
    {
        run!{F32x8}(length, width, source, sourceStride, target, targetStride)
    }
    else
    {
        run!{F32x4}(length, width, source, sourceStride, target, targetStride)
    }
}

// Transposes a dense matrix whose sides are multiples of four.
func transpose(source: [*] const f32, rows, columns: u32, target: [*] f32)
{
    if rows & 7 or columns & 7
    {
        transposeSmall(source, rows, columns, target)
        return
    }

    let words  = cast([*] const u32, source)
    let output = cast([*] u32, target)
    for blockY in rows / 8
    {
        for column in columns / 4
        {
            // Each half of a vector transposes four rows of four columns.
            let x     = column * 4
            let y     = blockY * 8
            let first = words + y * columns + x
            let last  = first + 4 * columns
            let row0  = join(Simd.load(first), Simd.load(last))
            let row1  = join(Simd.load(first + columns), Simd.load(last + columns))
            let row2  = join(Simd.load(first + 2 * columns), Simd.load(last + 2 * columns))
            let row3  = join(Simd.load(first + 3 * columns), Simd.load(last + 3 * columns))
            let pair0 = cast #bit(U64x4, interleaveLow(row0, row1))
            let pair1 = cast #bit(U64x4, interleaveLow(row2, row3))
            let pair2 = cast #bit(U64x4, interleaveHigh(row0, row1))
            let pair3 = cast #bit(U64x4, interleaveHigh(row2, row3))
            let into  = output + x * rows + y
            Simd.store(into, cast #bit(U32x8, interleaveLow(pair0, pair1)))
            Simd.store(into + rows, cast #bit(U32x8, interleaveHigh(pair0, pair1)))
            Simd.store(into + 2 * rows, cast #bit(U32x8, interleaveLow(pair2, pair3)))
            Simd.store(into + 3 * rows, cast #bit(U32x8, interleaveHigh(pair2, pair3)))
        }
    }
}

func transposeSmall(source: [*] const f32, rows, columns: u32, target: [*] f32)
{
    var y: u32
    while y < rows
    {
        var x: u32
        while x < columns
        {
            var block: [4] U32x4
            for i in 4_u32
            {
                block[i] = cast #bit(U32x4, Simd.load(source + (y + i) * columns + x))
            }

            Simd.transpose4x4(ref block)
            for i in 4_u32
            {
                Simd.store(target + (x + i) * rows + y, cast #bit(F32x4, block[i]))
            }

            x += 4
        }

        y += 4
    }
}

// Coefficients lie with their longer side along each line. Square and tall blocks are therefore transposed.
func inverseCosine(coefficients: [*] f32, rows, columns: u32, target: [*] f32, stride: u32, scratch: [*] f32)
{
    if rows < columns
    {
        transpose(coefficients, rows, columns, scratch)
        inverseLines(columns, rows, scratch, rows, coefficients, rows)
        transpose(coefficients, columns, rows, scratch)
        inverseLines(rows, columns, scratch, columns, target, stride)
    }
    else
    {
        inverseLines(columns, rows, coefficients, rows, scratch, rows)
        transpose(scratch, columns, rows, coefficients)
        inverseLines(rows, columns, coefficients, columns, target, stride)
    }
}

const CornerBasis: [16][16] f32 = [
    [0.25, 0.25, 0.25, 0.25, 0.25, 0.25, 0.25, 0.25,
     0.25, 0.25, 0.25, 0.25, 0.25, 0.25, 0.25, 0.25],
    [0.8769029298, 0.2206518107, -0.1014005039, -0.1014005039, 0.2206518107, -0.1014005039, -0.1014005039, -0.1014005039,
     -0.1014005039, -0.1014005039, -0.1014005039, -0.1014005039, -0.1014005039, -0.1014005039, -0.1014005039, -0.1014005039],
    [0, 0, 0.4067007583, 0.4444481662, 0, 0, 0.1957439937, 0.2929100137,
     -0.4067007583, -0.1957439937, 0, 0.1137907446, -0.4444481662, -0.2929100137, -0.1137907446, 0],
    [0, 0, -0.2125574806, 0.3085497063, 0, 0.4706702259, -0.1621205196, 0,
     -0.2125574806, -0.1621205196, -0.4706702259, -0.1464291867, 0.3085497063, 0, -0.1464291867, 0.4251149612],
    [0, -0.7071067812, 0, 0, 0.7071067812, 0, 0, 0,
     0, 0, 0, 0, 0, 0, 0, 0],
    [-0.4105377592, 0.6235485374, -0.0643507166, -0.0643507166, 0.6235485374, -0.0643507166, -0.0643507166, -0.0643507166,
     -0.0643507166, -0.0643507166, -0.0643507166, -0.0643507166, -0.0643507166, -0.0643507166, -0.0643507166, -0.0643507166],
    [0, 0, -0.451755659, 0.1585450355, 0, -0.0403851516, 0.0074182264, 0.3935103427,
     -0.451755659, 0.0074182264, 0.1107416575, 0.0829816309, 0.1585450355, 0.3935103427, 0.0829816309, -0.451755659],
    [0, 0, -0.3046847507, 0.5112616137, 0, 0, -0.2904801297, -0.0657870155,
     0.3046847507, 0.2904801297, 0, -0.2388977352, -0.5112616137, 0.0657870155, 0.2388977352, 0],
    [0, 0, 0.3017929517, 0.257923628, 0, 0.1627234014, 0.0952002265, 0,
     0.3017929517, 0.0952002265, -0.1627234014, -0.3531238545, 0.257923628, 0, -0.3531238545, -0.6035859033],
    [0, 0, 0.4082482905, 0, 0, 0, 0, -0.4082482905,
     -0.4082482905, 0, 0, -0.4082482905, 0, 0.4082482905, 0.4082482905, 0],
    [0, 0, 0.1747866975, 0.0812611177, 0, 0, -0.367539801, -0.307882214,
     -0.1747866975, 0.367539801, 0, 0.4826689115, -0.0812611177, 0.307882214, -0.4826689115, 0],
    [0, 0, -0.2110560105, 0.1856718092, 0, 0, 0.4921585901, -0.3852501371,
     0.2110560105, -0.4921585901, 0, 0.1741941266, -0.1856718092, 0.3852501371, -0.1741941266, 0],
    [0, 0, -0.1426608481, -0.3416446842, 0, 0.7367497537, 0.2462710772, -0.0857401904,
     -0.1426608481, 0.2462710772, 0.1488339923, -0.0476868035, -0.3416446842, -0.0857401904, -0.0476868035, -0.1426608481],
    [0, 0, -0.1381354035, 0.330228255, 0, 0.08755115, -0.0794670661, -0.4613374887,
     -0.1381354035, -0.0794670661, 0.4972464711, 0.1253805945, 0.330228255, -0.4613374887, 0.1253805945, -0.1381354035],
    [0, 0, -0.174376026, 0.0702790691, 0, -0.2921026642, 0.3623817334, 0,
     -0.174376026, 0.3623817334, 0.2921026642, -0.4326608025, 0.0702790691, 0, -0.4326608025, 0.348752052],
    [0, 0, 0.1135498731, -0.074175046, 0, 0.1940289303, -0.4351904965, 0.2191868484,
     0.1135498731, -0.4351904965, 0.5550443809, -0.2546827712, -0.074175046, 0.2191868484, -0.2546827712, 0.1135498731]]

func invertCorner(source: [*] const f32, target: [*] f32, stride, corner: u32, scratch: [*] f32)
{
    let right  = corner & 1
    let bottom = corner >> 1
    let mean   = source[0] + source[8]
    var pixels: [16] f32
    for i in 16_u32
    {
        let weight = i ? source[i / 4 * 16 + (i & 3) * 2] : (mean + source[1]) * 4
        for ref pixel, position in pixels
        {
            deref pixel += weight * CornerBasis[i][position]
        }
    }

    for y in 4_u32
    {
        for x in 4_u32
        {
            // The irregular corner is mirrored to face the block corner it belongs to.
            let line   = bottom ? 3 - y : y
            let column = right ? 3 - x : x
            target[(y + bottom * 4) * stride + right * 4 + x] = pixels[line * 4 + column]
        }
    }

    var block: [32] f32
    for i in 16_u32
    {
        block[i] = i ? source[i / 4 * 16 + (i & 3) * 2 + 1] : mean - source[1]
    }

    inverseCosine(block.buffer, 4, 4, target + bottom * 4 * stride + (right ? 0 : 4), stride, scratch)
    for i in 32_u32
    {
        block[i] = i ? source[i / 8 * 16 + 8 + (i & 7)] : source[0] - source[8]
    }

    inverseCosine(block.buffer, 4, 8, target + (bottom ? 0 : 4) * stride, stride, scratch)
}

func invertPairs(source: [*] const f32, target: [*] f32, stride: u32)
{
    var values: [64] f32
    for i in 64_u32
    {
        values[i] = source[i]
    }

    var half = 1_u32
    while half < 8
    {
        var next = values
        for y in half
        {
            for x in half
            {
                let a = values[y * 8 + x]
                let b = values[y * 8 + half + x]
                let c = values[(y + half) * 8 + x]
                let d = values[(y + half) * 8 + half + x]
                next[y * 16 + x * 2]     = a + b + c + d
                next[y * 16 + x * 2 + 1] = a + b - c - d
                next[y * 16 + x * 2 + 8] = a - b + c - d
                next[y * 16 + x * 2 + 9] = a - b - c + d
            }
        }

        values = next
        half   *= 2
    }

    for y in 8_u32
    {
        for x in 8_u32
        {
            target[y * stride + x] = values[y * 8 + x]
        }
    }
}

// Splits the block in quarters, each with its own average.
func quarterMeans(source: [*] const f32)->[4] f32
{
    let a = source[0]
    let b = source[1]
    let c = source[8]
    let d = source[9]
    return [a + b + c + d, a + b - c - d, a - b + c - d, a - b - c + d]
}

func invertQuarters(source: [*] const f32, target: [*] f32, stride: u32, cosine: bool, scratch: [*] f32)
{
    let means = quarterMeans(source)
    for quarter in 4_u32
    {
        let x      = quarter & 1
        let y      = quarter >> 1
        let output = target + y * 4 * stride + x * 4
        var block: [16] f32
        for i in 1 until 16_u32
        {
            block[i] = source[(y + i / 4 * 2) * 8 + x + (i & 3) * 2]
        }

        if cosine
        {
            block[0] = means[quarter]
            inverseCosine(block.buffer, 4, 4, output, stride, scratch)
            continue
        }

        // Samples are differences to the one at (1, 1), whose own slot is taken by the first sample.
        var sum: f32
        for value in block
        {
            sum += value
        }

        let center = means[quarter] - sum / 16
        block[0] = block[5]
        block[5] = 0
        for i in 16_u32
        {
            output[i / 4 * stride + (i & 3)] = block[i] + center
        }
    }
}

func invertHalves(source: [*] const f32, target: [*] f32, stride: u32, tall: bool, scratch: [*] f32)
{
    for half in 2_u32
    {
        var block: [32] f32
        block[0] = half ? source[0] - source[8] : source[0] + source[8]
        for i in 1 until 32_u32
        {
            block[i] = source[(half + i / 8 * 2) * 8 + (i & 7)]
        }

        if tall
        {
            inverseCosine(block.buffer, 8, 4, target + half * 4, stride, scratch)
        }
        else
        {
            inverseCosine(block.buffer, 4, 8, target + half * 4 * stride, stride, scratch)
        }
    }
}

internal func invertBlock(kind: u32, coefficients, target: [*] f32, stride: u32, scratch: [*] f32)
{
    switch kind
    {
    case BlockPlain:
        invertQuarters(coefficients, target, stride, false, scratch)

    case Block2x2:
        invertPairs(coefficients, target, stride)

    case Block4x4:
        invertQuarters(coefficients, target, stride, true, scratch)

    case Block4x8:
        invertHalves(coefficients, target, stride, false, scratch)

    case Block8x4:
        invertHalves(coefficients, target, stride, true, scratch)

    case BlockCorners until Block64x64:
        invertCorner(coefficients, target, stride, kind - BlockCorners, scratch)

    default:
        let shape = BlockShapes[kind]
        inverseCosine(coefficients, 8 * cast(u32, shape.rows), 8 * cast(u32, shape.columns), target, stride, scratch)
    }
}

#[Swag.Compiler]
func buildForwardBasis()->[32 * 64] f32
{
    // Rows of cosines for each power-of-two length, stored at an offset equal to its square.
    var result: [32 * 64] f32
    var length = 1_u32
    while length <= 32
    {
        for k in length
        {
            for n in length
            {
                let angle = cast(f64, k) * (2 * cast(f64, n) + 1) * Math.ConstF64.Pi / (2 * cast(f64, length))
                let scale = k ? 1.4142135623730951 : 1.0
                result[length * length + k * length + n] = cast(f32, scale * Math.cos(angle) / cast(f64, length))
            }
        }

        length *= 2
    }

    return result
}

#[Swag.Compiler]
func buildResampleScales()->[64] f32
{
    // Corrects the averages of eight samples into the matching low frequencies of the full transform.
    var result: [64] f32
    var length = 1_u32
    while length <= 32
    {
        for k in length
        {
            let angle = cast(f64, k) * Math.ConstF64.Pi / (16 * cast(f64, length))
            result[length + k] = cast(f32, 1 / (Math.cos(angle) * Math.cos(2 * angle) * Math.cos(4 * angle)))
        }

        length *= 2
    }

    return result
}

const ForwardBasis:   [32 * 64] f32 = #run buildForwardBasis()
const ResampleScales: [64] f32      = #run buildResampleScales()

// Replaces the lowest frequencies of a block by those of the averages it covers.
internal func placeLowFrequencies(kind: u32, low: [*] const f32, lowStride: u32, coefficients: [*] f32)
{
    let shape   = BlockShapes[kind]
    let columns = cast(u32, shape.columns)
    let rows    = cast(u32, shape.rows)
    if columns == 1 and rows == 1
    {
        coefficients[0] = low[0]
        return
    }

    var lines: [32 * 32] f32
    for y in rows
    {
        for u in columns
        {
            var sum: f32
            for x in columns
            {
                sum += low[y * lowStride + x] * ForwardBasis[columns * columns + u * columns + x]
            }

            lines[y * columns + u] = sum * ResampleScales[columns + u]
        }
    }

    let stride = 8 * Math.max(columns, rows)
    for v in rows
    {
        for u in columns
        {
            var sum: f32
            for y in rows
            {
                sum += lines[y * columns + u] * ForwardBasis[rows * rows + v * rows + y]
            }

            let place = rows < columns ? v * stride + u : u * stride + v
            coefficients[place] = sum * ResampleScales[rows + v]
        }
    }
}
