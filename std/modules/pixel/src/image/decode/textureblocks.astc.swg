//! Format: ASTC block decompression for KTX2.
//! Supported: Every block mode of the two-dimensional footprints, including weight grids smaller than the
//!            block, one to four partitions, every endpoint mode, dual-plane blocks, and void extents.
//!            The LDR profile gives RGBA8, and the HDR profile half floats.
//! Not supported: 3D blocks. Illegal encodings, and HDR content in the LDR profile, decode to the error
//!                color.
//! Role: This file parses one 128-bit ASTC block and reconstructs its texels.
//
#global #[Swag.StrictSafety]
#global namespace TextureBlocks

using Core, Core.Math

// Integer sequence ranges from 2 to 256 levels: the plain bits of each value, and the trit (3) or
// quint (5) that multiplies them, or 1 when the value is plain bits only.
private const AstcRangeBits: [21] u32 = [1, 0, 2, 0, 1, 3, 1, 2, 4, 2, 3, 5, 3, 4, 6, 4, 5, 7, 5, 6, 8]
private const AstcRangeBase: [21] u32 = [1, 3, 1, 5, 3, 1, 5, 3, 1, 5, 3, 1, 5, 3, 1, 5, 3, 1, 5, 3, 1]

// Color endpoints use at least six levels, and at most the largest range that fits.
private const AstcMinColorRange = 4_u32
private const AstcMaxColorRange = 20_u32

private const AstcMaxWeights = 64_u32

// Weights of one plane, with the row that interpolation reads past the grid.
private const AstcPlaneSize = 80_u32

// Width and height of a block in texels.
internal struct Footprint
{
    width  = 4_u32
    height = 4_u32
}

private struct AstcBits
{
    low, high: u64
}

private impl AstcBits
{
    // Returns `count` bits, at most 32, starting at bit `start` of the little-endian block.
    mtd const field(start, count: u32)->u32
    {
        var value: u64
        if start >= 128
        {
            return 0
        }

        if start >= 64
        {
            value = .high >> (start - 64)
        }
        else if start == 0
        {
            value = .low
        }
        else
        {
            value = (.low >> start) | (.high << (64 - start))
        }

        return cast(u32, value & ((1_u64 << count) - 1))
    }
}

private struct AstcStream
{
    bits:     AstcBits
    position: u32
}

private impl AstcStream
{
    mtd read(count: u32)->u32
    {
        let value = .bits.field(.position, count)
        .position += count
        return value
    }
}

private struct AstcBlockMode
{
    legal:       bool
    width:       u32
    height:      u32
    dualPlane:   bool
    weightRange: u32
}

private struct AstcEndpointPair
{
    first, second: u32
}

// Everything that the texels of a block share. Endpoints are UNORM16, or twelve-bit logarithmic
// values scaled to 16 bits in the channels that `logarithmic` marks.
private struct AstcBlock
{
    uniform:        bool     // Every texel has the color of the first endpoint.
    failed:         bool
    layout:         AstcBlockMode
    partitions:     u32
    partitionIndex: u32
    planeChannel:   u32
    first, second:  [4] Simd.U32x4     // Endpoints of each partition.
    logarithmic:    [4] u8             // One bit per channel.
    weights:        [2 * AstcPlaneSize] u8
}

// Number of bits of `count` integers of `range` in an integer sequence.
private func astcIntegerBits(range, count: u32)->u32
{
    let plain = count * AstcRangeBits[range]
    switch AstcRangeBase[range]
    {
    case 3:  return plain + (8 * count + 4) / 5
    case 5:  return plain + (7 * count + 2) / 3
    default: return plain
    }
}

// Splits the eight packed bits of a trit group into its five trits.
private func astcTrits(packed: u32)->[5] u32
{
    var result: #returntype
    var low:    u32
    if ((packed >> 2) & 7) == 7
    {
        low       = ((packed >> 5) << 2) | (packed & 3)
        result[3] = 2
        result[4] = 2
    }
    else
    {
        low = packed & 0x1F
        if ((packed >> 5) & 3) == 3
        {
            result[3] = (packed >> 7) & 1
            result[4] = 2
        }
        else
        {
            result[3] = (packed >> 5) & 3
            result[4] = (packed >> 7) & 1
        }
    }

    if (low & 3) == 3
    {
        let high = (low >> 3) & 1
        result[0] = (high << 1) | ((low >> 2) & 1 & ~high)
        result[1] = (low >> 4) & 1
        result[2] = 2
    }
    else if ((low >> 2) & 3) == 3
    {
        result[0] = low & 3
        result[1] = 2
        result[2] = 2
    }
    else
    {
        let high = (low >> 1) & 1
        result[0] = (high << 1) | (low & 1 & ~high)
        result[1] = (low >> 2) & 3
        result[2] = (low >> 4) & 1
    }

    return result
}

// Splits the seven packed bits of a quint group into its three quints.
private func astcQuints(packed: u32)->[3] u32
{
    var result: #returntype
    if ((packed >> 1) & 3) == 3 and ((packed >> 5) & 3) == 0
    {
        let first = packed & 1
        result[0] = 4
        result[1] = 4
        result[2] = (first << 2) | ((((packed >> 4) & 1) & ~first) << 1) | (((packed >> 3) & 1) & ~first)
        return result
    }

    var low: u32
    if ((packed >> 1) & 3) == 3
    {
        low       = (((packed >> 3) & 3) << 3) | ((~(packed >> 5) & 3) << 1) | (packed & 1)
        result[2] = 4
    }
    else
    {
        low       = packed & 0x1F
        result[2] = (packed >> 5) & 3
    }

    if (low & 7) == 5
    {
        result[0] = (low >> 3) & 3
        result[1] = 4
    }
    else
    {
        result[0] = low & 7
        result[1] = (low >> 3) & 3
    }

    return result
}

// Reads `count` integers of `range`. A trit or quint group interleaves its packed bits after each
// value, so a partial final group reads only the bits of its present values.
private func decodeAstcIntegers(stream: *AstcStream, range, count: u32, values: [..] u32)
{
    const TritBits:   [5] u32 = [2, 2, 1, 2, 1]
    const TritShift:  [5] u32 = [0, 2, 4, 5, 7]
    const QuintBits:  [3] u32 = [3, 2, 2]
    const QuintShift: [3] u32 = [0, 3, 5]
    let bits = AstcRangeBits[range]
    let base = AstcRangeBase[range]
    if base == 1
    {
        for index in count
        {
            values[index] = stream.read(bits)
        }

        return
    }

    let groupSize = base == 3 ? 5_u32 : 3
    var first     = 0_u32
    while first < count
    {
        let present = Math.min(groupSize, count - first)
        var plain:  [5] u32
        var packed: u32
        for index in present
        {
            plain[index] = stream.read(bits)
            if base == 3
            {
                packed |= stream.read(TritBits[index]) << TritShift[index]
            }
            else
            {
                packed |= stream.read(QuintBits[index]) << QuintShift[index]
            }
        }

        if base == 3
        {
            let digits = astcTrits(packed)
            for index in present
            {
                values[first + index] = (digits[index] << bits) | plain[index]
            }
        }
        else
        {
            let digits = astcQuints(packed)
            for index in present
            {
                values[first + index] = (digits[index] << bits) | plain[index]
            }
        }

        first += groupSize
    }
}

// Repeats the `bits` low bits of `value` from the most significant end until `width` bits are filled.
private func replicateAstcBits(value, bits, width: u32)->u32
{
    var result = 0_u32
    var filled = 0_u32
    while filled < width
    {
        result = (result << bits) | value
        filled += bits
    }

    return result >> (filled - width)
}

// Maps a color endpoint integer of `range` to 0..255.
private func unquantizeAstcColor(range, value: u32)->u32
{
    let bits = AstcRangeBits[range]
    let low  = value & ((1_u32 << bits) - 1)
    if AstcRangeBase[range] == 1
    {
        return replicateAstcBits(low, bits, 8)
    }

    // The trit or quint scales a constant, and the plain bits spread over a nine-bit pattern.
    const Scales: [21] u32 = [0, 0, 0, 0, 204, 0, 113, 93, 0, 54, 44, 0, 26, 22, 0, 13, 11, 0, 6, 5, 0]
    let b       = (low >> 1) & 1
    let c       = (low >> 2) & 1
    let d       = (low >> 3) & 1
    let e       = (low >> 4) & 1
    let f       = (low >> 5) & 1
    var pattern = 0_u32
    switch range
    {
    case 7:  pattern = b * 0x116
    case 9:  pattern = b * 0x10C
    case 10: pattern = c * 0x10A + b * 0x85
    case 12: pattern = c * 0x105 + b * 0x82
    case 13: pattern = d * 0x104 + c * 0x82 + b * 0x41
    case 15: pattern = d * 0x102 + c * 0x81 + b * 0x40
    case 16: pattern = e * 0x102 + d * 0x81 + c * 0x40 + b * 0x20
    case 18: pattern = e * 0x101 + d * 0x80 + c * 0x40 + b * 0x20
    case 19: pattern = f * 0x101 + e * 0x80 + d * 0x40 + c * 0x20 + b * 0x10
    }

    let invert = (low & 1) * 0x1FF
    let mixed  = ((value >> bits) * Scales[range] + pattern) ^ invert
    return (invert & 0x80) | (mixed >> 2)
}

// Maps a weight integer of `range` to 0..64.
private func unquantizeAstcWeight(range, value: u32)->u32
{
    const ThreeLevels: [3] u32 = [0, 32, 63]
    const FiveLevels:  [5] u32 = [0, 16, 32, 47, 63]
    let bits = AstcRangeBits[range]
    var result: u32
    if AstcRangeBase[range] == 1
    {
        result = replicateAstcBits(value, bits, 6)
    }
    else if bits == 0
    {
        result = range == 1 ? ThreeLevels[value] : FiveLevels[value]
    }
    else
    {
        const Scales: [11] u32 = [0, 0, 0, 0, 50, 0, 28, 23, 0, 13, 11]
        let low     = value & ((1_u32 << bits) - 1)
        var pattern = 0_u32
        switch range
        {
        case 7:  pattern = ((low >> 1) & 1) * 0x45
        case 9:  pattern = ((low >> 1) & 1) * 0x42
        case 10: pattern = ((low >> 2) & 1) * 0x42 + ((low >> 1) & 1) * 0x21
        }

        let invert = (low & 1) * 0x7F
        let mixed  = ((value >> bits) * Scales[range] + pattern) ^ invert
        result = (invert & 0x20) | (mixed >> 2)
    }

    return result > 32 ? result + 1 : result
}

// Decodes the eleven block mode bits: the weight grid, its range, and the dual-plane flag.
private func astcBlockMode(mode: u32)->AstcBlockMode
{
    var result: #returntype
    var range:  u32
    let a = (mode >> 5) & 3
    result.dualPlane = ((mode >> 10) & 1) != 0
    var precise = ((mode >> 9) & 1) != 0
    if mode & 3
    {
        range = ((mode >> 4) & 1) | ((mode & 3) << 1)
        let b = (mode >> 7) & 3
        switch (mode >> 2) & 3
        {
        case 0:
            result.width  = b + 4
            result.height = a + 2

        case 1:
            result.width  = b + 8
            result.height = a + 2

        case 2:
            result.width  = a + 2
            result.height = b + 8

        default:
            if mode & 0x100
            {
                result.width  = (b & 1) + 2
                result.height = a + 2
            }
            else
            {
                result.width  = a + 2
                result.height = (b & 1) + 6
            }
        }
    }
    else
    {
        range = ((mode >> 4) & 1) | (((mode >> 2) & 3) << 1)
        switch (mode >> 7) & 3
        {
        case 0:
            result.width  = 12
            result.height = a + 2

        case 1:
            result.width  = a + 2
            result.height = 12

        case 2:
            result.width     = a + 6
            result.height    = ((mode >> 9) & 3) + 6
            result.dualPlane = false
            precise          = false

        default:
            if a >= 2
            {
                return result
            }

            result.width  = a == 1 ? 10 : 6
            result.height = a == 1 ? 6 : 10
        }
    }

    // Ranges 0 and 1 are reserved.
    if range < 2
    {
        return result
    }

    result.weightRange = (precise ? 6_u32 : 0) + range - 2
    result.legal       = true
    return result
}

// Reads the constant color of a void-extent block.
private func readAstcVoidExtent(result: *AstcBlock, block: AstcBits, hdr: bool)
{
    // Bit 9 selects half floats, and bits 10 and 11 are reserved ones.
    let halves = block.field(9, 1) != 0
    let lowS   = block.field(12, 13)
    let highS  = block.field(25, 13)
    let lowT   = block.field(38, 13)
    let highT  = block.field(51, 13)

    // All-ones coordinates mark a constant block; any other extent must not be empty.
    let allOnes = (lowS & highS & lowT & highT) == 0x1FFF
    let empty   = not allOnes and (lowS >= highS or lowT >= highT)
    result.uniform = true
    result.failed  = block.field(10, 2) != 3 or empty or (halves and not hdr)
    if halves
    {
        result.logarithmic[0] = 15
    }

    result.first[0] = [block.field(64, 16), block.field(80, 16), block.field(96, 16), block.field(112, 16)]
}

private func isAstcHdrEndpointMode(mode: u32)->bool
{
    return mode == 2 or mode == 3 or mode == 7 or mode == 11 or mode == 14 or mode == 15
}

private func packAstcColor(red, green, blue, alpha: s32)->u32
{
    return cast(u32, Math.clamp(red, 0, 255)) |
           (cast(u32, Math.clamp(green, 0, 255)) << 8) |
           (cast(u32, Math.clamp(blue, 0, 255)) << 16) |
           (cast(u32, Math.clamp(alpha, 0, 255)) << 24)
}

// Pulls red and green halfway toward blue, undoing the encoder's blue contraction.
private func packAstcContracted(red, green, blue, alpha: s32)->u32
{
    return packAstcColor((red + blue) >> 1, (green + blue) >> 1, blue, alpha)
}

// Moves the top bit of `values[low]` into `values[high]`, which becomes a six-bit signed offset.
private func transferAstcBits(values: [..] s32, high, low: u32)
{
    values[low]  = (values[low] >> 1) | (values[high] & 0x80)
    values[high] = (values[high] >> 1) & 0x3F
    if values[high] & 0x20
    {
        values[high] -= 0x40
    }
}

// Returns the two RGBA8 endpoints of an LDR endpoint mode from its unquantized values.
// `v` holds the values v0 to v7 of the specification, which the offset modes modify in place.
private func astcEndpoints(mode: u32, v: [..] s32)->AstcEndpointPair
{
    switch mode
    {
    case 0:
        return {packAstcColor(v[0], v[0], v[0], 255), packAstcColor(v[1], v[1], v[1], 255)}

    case 1:
        let low  = (v[0] >> 2) | (v[1] & 0xC0)
        let high = Math.min(low + (v[1] & 0x3F), 255)
        return {packAstcColor(low, low, low, 255), packAstcColor(high, high, high, 255)}

    case 4:
        return {packAstcColor(v[0], v[0], v[0], v[2]), packAstcColor(v[1], v[1], v[1], v[3])}

    case 5:
        transferAstcBits(v, 1, 0)
        transferAstcBits(v, 3, 2)
        let high = v[0] + v[1]
        return {packAstcColor(v[0], v[0], v[0], v[2]), packAstcColor(high, high, high, v[2] + v[3])}

    case 6, 10:

        // The base color scaled by the fourth value gives the first endpoint.
        let alpha0 = mode == 10 ? v[4] : 255
        let alpha1 = mode == 10 ? v[5] : 255
        let first  = packAstcColor((v[0] * v[3]) >> 8, (v[1] * v[3]) >> 8, (v[2] * v[3]) >> 8, alpha0)
        return {first, packAstcColor(v[0], v[1], v[2], alpha1)}

    case 8, 12:
        let alpha0 = mode == 12 ? v[6] : 255
        let alpha1 = mode == 12 ? v[7] : 255
        if v[1] + v[3] + v[5] >= v[0] + v[2] + v[4]
        {
            return {packAstcColor(v[0], v[2], v[4], alpha0), packAstcColor(v[1], v[3], v[5], alpha1)}
        }

        return {packAstcContracted(v[1], v[3], v[5], alpha1), packAstcContracted(v[0], v[2], v[4], alpha0)}

    case 9, 13:
        transferAstcBits(v, 1, 0)
        transferAstcBits(v, 3, 2)
        transferAstcBits(v, 5, 4)
        if mode == 13
        {
            transferAstcBits(v, 7, 6)
        }

        let alpha0 = mode == 13 ? v[6] : 255
        let alpha1 = mode == 13 ? v[6] + v[7] : 255
        if v[1] + v[3] + v[5] >= 0
        {
            return {packAstcColor(v[0], v[2], v[4], alpha0), packAstcColor(v[0] + v[1], v[2] + v[3], v[4] + v[5], alpha1)}
        }

        return {packAstcContracted(v[0] + v[1], v[2] + v[3], v[4] + v[5], alpha1), packAstcContracted(v[0], v[2], v[4], alpha0)}

    default:
        unreachable
    }
}

#[Swag.Inline]
private func astcHash(seed: u32)->u32
{
    var value = seed
    value ^= value >> 15
    value *= #wrap 0xEEDE0891
    value ^= value >> 5
    value += #wrap value << 16
    value ^= value >> 7
    value ^= value >> 3
    value ^= value << 6
    value ^= value >> 17
    return value
}

// Returns the partition of texel (`x`, `y`) with the specification's hash of the partition index.
func astcPartition(index, partitions, x, y: u32, small: bool)->u32
{
    let seed = index + (partitions - 1) * 1024
    let hash = astcHash(seed)

    // Blocks of fewer than 31 texels double their coordinates; a 2D block ignores the depth seeds.
    let column     = small ? x << 1 : x
    let row        = small ? y << 1 : y
    let oddSeed    = (seed & 1) != 0
    let fourShift  = (seed & 2) != 0 ? 4_u32 : 5
    let partsShift = partitions == 3 ? 6_u32 : 5
    let xShift     = oddSeed ? fourShift : partsShift
    let yShift     = oddSeed ? partsShift : fourShift

    func squaredNibble(hash, shift: u32)->u32
    {
        let nibble = (hash >> shift) & 15
        return nibble * nibble
    }

    let a = (((squaredNibble(hash, 0) >> xShift) * column + (squaredNibble(hash, 4) >> yShift) * row + (hash >> 14)) & 0x3F)
    let b = (((squaredNibble(hash, 8) >> xShift) * column + (squaredNibble(hash, 12) >> yShift) * row + (hash >> 10)) & 0x3F)
    var c = (((squaredNibble(hash, 16) >> xShift) * column + (squaredNibble(hash, 20) >> yShift) * row + (hash >> 6)) & 0x3F)
    var d = (((squaredNibble(hash, 24) >> xShift) * column + (squaredNibble(hash, 28) >> yShift) * row + (hash >> 2)) & 0x3F)
    if partitions < 4
    {
        d = 0
    }

    if partitions < 3
    {
        c = 0
    }

    if a >= b and a >= c and a >= d
    {
        return 0
    }

    if b >= c and b >= d
    {
        return 1
    }

    return c >= d ? 2 : 3
}

// Position of a texel on the weight grid, along one axis.
struct AstcGridStep
{
    index:    u32
    fraction: u32
}

#[Swag.Inline]
func astcGridStep(position, size, gridSize: u32)->AstcGridStep
{
    let scaled = ((1024 + size / 2) / (size - 1) * position * (gridSize - 1) + 32) >> 6
    return {scaled >> 4, scaled & 15}
}

#[Swag.Inline]
func interpolateAstcWeight(column, row: AstcGridStep, aboveLeft, aboveRight, belowLeft, belowRight: u32)->u32
{
    let weight11 = (column.fraction * row.fraction + 8) >> 4
    let weight10 = row.fraction - weight11
    let weight01 = column.fraction - weight11
    let weight00 = 16 + weight11 - column.fraction - row.fraction

    return (aboveLeft * weight00 + aboveRight * weight01 + belowLeft * weight10 + belowRight * weight11 + 8) >> 4
}

// Bilinearly samples the weight grid of one plane.
#[Swag.Inline]
private func astcTexelWeight(grid: [..] const u8, width: u32, column, row: AstcGridStep)->u32
{
    // Zero-weight neighbors past the grid edge read the padding after it.
    let at    = column.index + row.index * width
    let above = cast(u32, Math.readLittleEndian!{u16}(grid, at))
    let below = cast(u32, Math.readLittleEndian!{u16}(grid, at + width))
    return interpolateAstcWeight(column, row, above & 255, above >> 8, below & 255, below >> 8)
}

#[Swag.Inline]
func interpolateAstcColor(first, second, weight: Simd.U32x4)->Simd.U32x4 =>
    (first * (64_u32 - weight) + second * weight + 32_u32) >> 6

// Widens packed RGBA8 to UNORM16 channels.
#[Swag.Inline]
func expandAstcColor(color: u32)->Simd.U32x4
{
    let channels: Simd.U32x4 = [color & 255, (color >> 8) & 255, (color >> 16) & 255, color >> 24]
    return channels * 257_u32
}

// Reads the endpoints of every partition, or returns false when the block is illegal.
private func readAstcEndpoints(result: *AstcBlock, block: AstcBits, weightBits: u32, hdr: bool)->bool
{
    // A shared endpoint mode, or a base class with per-partition choices whose high bits sit
    // below the weights. The dual-plane channel selector sits below them.
    let partitions = result.partitions
    var endpointModes: [4] u32
    var colorStart = 17_u32
    var colorEnd   = 128 - weightBits
    if partitions == 1
    {
        endpointModes[0] = block.field(13, 4)
    }
    else
    {
        colorStart = 29
        let selector = block.field(23, 6)
        if (selector & 3) == 0
        {
            for partition in partitions
            {
                endpointModes[partition] = selector >> 2
            }
        }
        else
        {
            let extraBits = 3 * partitions - 4
            colorEnd -= extraBits
            let encoded   = (selector >> 2) | (block.field(colorEnd, extraBits) << 4)
            let baseClass = (selector & 3) - 1
            for partition in partitions
            {
                let modeClass = baseClass + ((encoded >> partition) & 1)
                endpointModes[partition] = (modeClass << 2) | ((encoded >> (partitions + 2 * partition)) & 3)
            }
        }
    }

    result.planeChannel = 4
    if result.layout.dualPlane
    {
        colorEnd -= 2
        result.planeChannel = block.field(colorEnd, 2)
    }

    // HDR endpoint modes are errors in the LDR profile.
    var colorCount = 0_u32
    for partition in partitions
    {
        let endpointMode = endpointModes[partition]
        if not hdr and isAstcHdrEndpointMode(endpointMode)
        {
            return false
        }

        colorCount += ((endpointMode >> 2) + 1) * 2
    }

    if colorCount > 18 or colorEnd < colorStart
    {
        return false
    }

    // Endpoints use the largest range whose integers fit between the configuration and the weights.
    var colorRange = AstcMaxColorRange
    while colorRange >= AstcMinColorRange and astcIntegerBits(colorRange, colorCount) > colorEnd - colorStart
    {
        colorRange -= 1
    }

    if colorRange < AstcMinColorRange
    {
        return false
    }

    var colorValues: [18] u32
    var colorStream = AstcStream{block, colorStart}
    decodeAstcIntegers(ref colorStream, colorRange, colorCount, colorValues)
    var next = 0_u32
    for partition in partitions
    {
        var values: [8] s32
        let endpointMode = endpointModes[partition]
        let count        = ((endpointMode >> 2) + 1) * 2
        for index in count
        {
            values[index] = cast(s32, unquantizeAstcColor(colorRange, colorValues[next + index]))
        }

        next += count
        if isAstcHdrEndpointMode(endpointMode)
        {
            let ends = astcHdrEndpoints(endpointMode, values)
            result.logarithmic[partition] = endpointMode == 14 ? 7 : 15
            result.first[partition]       = ends[0]
            result.second[partition]      = ends[1]
            continue
        }

        let pair = astcEndpoints(endpointMode, values)
        result.first[partition]  = expandAstcColor(pair.first)
        result.second[partition] = expandAstcColor(pair.second)
    }

    return true
}

// Parses a block for a footprint. The result is marked as failed when the profile forbids it.
private func readAstcBlock(result: *AstcBlock, source: [..] const u8, footprint: Footprint, hdr: bool)
{
    let block = AstcBits{Slice.loadAt!{u64}(source, 0), Slice.loadAt!{u64}(source, 8)}
    let mode  = block.field(0, 11)
    if (mode & 0x1FF) == 0x1FC
    {
        readAstcVoidExtent(result, block, hdr)
        return
    }

    let layout = astcBlockMode(mode)
    result.uniform    = true
    result.failed     = true
    result.layout     = layout
    result.partitions = block.field(11, 2) + 1
    if not layout.legal or
       layout.width > footprint.width or
       layout.height > footprint.height or
       (layout.dualPlane and result.partitions == 4)
    {
        return
    }

    let planes      = layout.dualPlane ? 2_u32 : 1
    let weightCount = layout.width * layout.height * planes
    let weightBits  = astcIntegerBits(layout.weightRange, weightCount)
    if weightCount > AstcMaxWeights or weightBits < 24 or weightBits > 96
    {
        return
    }

    if not readAstcEndpoints(result, block, weightBits, hdr)
    {
        return
    }

    // Weights fill the block downward from its last bit, so read them from the bit-reversed block.
    var weightValues: [AstcMaxWeights] u32
    var weightStream = AstcStream{AstcBits{Math.reverse(block.high), Math.reverse(block.low)}, 0}
    decodeAstcIntegers(ref weightStream, layout.weightRange, weightCount, weightValues)

    // The two planes interleave their weights at each grid point.
    for index in weightCount
    {
        let plane = index % planes
        result.weights[plane * AstcPlaneSize + index / planes] = cast(u8, unquantizeAstcWeight(layout.weightRange, weightValues[index]))
    }

    result.partitionIndex = block.field(13, 10)
    result.uniform        = false
    result.failed         = false
}

func astcTexelHalves(color: Simd.U32x4, logarithmic: u32)->Simd.U32x4
{
    switch logarithmic
    {
    case 0:  return astcNormalizedToHalves(color)
    case 15: return astcLogarithmsToHalves(color)

    // A logarithmic color with a normalized alpha.
    default:
        const AlphaOnly = cast(Simd.U32x4, [0_u32, 0, 0, Swag.U32.Max])
        return Simd.select(AlphaOnly, astcNormalizedToHalves(color), astcLogarithmsToHalves(color))
    }
}

// Stores the interpolated channels of a texel, whose `logarithmic` bits tell how to read them.
#[Swag.Inline]
private func storeAstcTexel!{HDR: bool}(target: [..] u8, at: u32, color: Simd.U32x4, logarithmic: u8)
{
    #static if HDR
    {
        let halves = astcTexelHalves(color, cast(u32, logarithmic))
        let words = cast #bit(Simd.S32x4, halves)
        Slice.storeAt(target, at, cast #bit(Simd.U64x2, Simd.packUnsigned(words, words))[0])
    }
    else
    {
        // The LDR profile keeps the top eight bits.
        const HighBytes = cast(Simd.U8x16, [1_u8, 5, 9, 13, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80])
        let packed = Simd.shuffle(cast #bit(Simd.U8x16, color), HighBytes)
        Slice.storeAt(target, at, cast #bit(Simd.U32x4, packed)[0])
    }
}

// Decodes one block to rows of `footprint.width` RGBA texels, in bytes or in half floats.
#[Swag.NoInline]
func decodeAstcBlock!{HDR: bool}(source: [..] const u8, pixels: [..] u8, footprint: Footprint)
{
    const TexelBytes = HDR ? 8_u32 : 4_u32
    var block: AstcBlock
    readAstcBlock(ref block, source, footprint, HDR)
    if block.uniform
    {
        var texel: [8] u8
        if block.failed
        {
            const ErrorColor: Simd.U32x4 = [0xFFFF, 0, 0xFFFF, 0xFFFF]
            storeAstcTexel!{HDR}(texel, 0, ErrorColor, 0)
        }
        else if block.logarithmic[0]
        {
            // A void extent stores half floats directly.
            for channel in 4
            {
                Slice.storeAt(texel, channel * 2, cast(u16, block.first[0][channel]))
            }
        }
        else
        {
            storeAstcTexel!{HDR}(texel, 0, block.first[0], 0)
        }

        for index in footprint.width * footprint.height
        {
            Slice.copy(pixels[index * TexelBytes until (index + 1) * TexelBytes], texel[until TexelBytes])
        }

        return
    }

    // The second plane replaces the weight of one channel.
    var planeMask: Simd.U32x4
    if block.layout.dualPlane
    {
        planeMask[block.planeChannel] = Swag.U32.Max
    }

    let small  = footprint.width * footprint.height < 31
    let plane0 = block.weights[until AstcPlaneSize]
    let plane1 = block.weights[AstcPlaneSize until 2 * AstcPlaneSize]
    var columns: [12] AstcGridStep
    for x in footprint.width
    {
        columns[x] = astcGridStep(x, footprint.width, block.layout.width)
    }

    for y in footprint.height
    {
        let row    = astcGridStep(y, footprint.height, block.layout.height)
        let target = pixels[y * footprint.width * TexelBytes until (y + 1) * footprint.width * TexelBytes]
        for x in footprint.width
        {
            let column    = columns[x]
            let partition = block.partitions > 1 ? astcPartition(block.partitionIndex, block.partitions, x, y, small) : 0
            let weight0   = astcTexelWeight(plane0, block.layout.width, column, row)
            let weight1   = block.layout.dualPlane ? astcTexelWeight(plane1, block.layout.width, column, row) : weight0
            let weight    = Simd.select(planeMask, Simd.splat(weight1), Simd.splat(weight0))
            let color     = interpolateAstcColor(block.first[partition], block.second[partition], weight)
            storeAstcTexel!{HDR}(target, x * TexelBytes, color, block.logarithmic[partition])
        }
    }
}

func decodeAstcRange!{HDR: bool}(pixels: [..] u8, shape: *const BlockShape, source: [..] const u8)
{
    const TexelBytes = HDR ? 8_u64 : 4_u64
    let width     = shape.width
    let columns   = shape.columns
    let stride    = shape.stride
    let footprint = shape.footprint
    let height    = pixels.count / stride
    var texels: [12 * 12 * 8] u8
    for blockY in (height + footprint.height - 1) / footprint.height
    {
        let firstY    = blockY * footprint.height
        let countY    = Math.min(cast(u64, footprint.height), height - firstY)
        let sourceRow = source[blockY * columns * 16 until (blockY + 1) * columns * 16]
        for blockX in columns
        {
            let firstX   = blockX * footprint.width
            let rowBytes = Math.min(cast(u64, footprint.width), width - firstX) * TexelBytes
            decodeAstcBlock!{HDR}(sourceRow[blockX * 16 until (blockX + 1) * 16], texels, footprint)
            for row in countY
            {
                let y    = shape.topDown ? height - 1 - firstY - row : firstY + row
                let into = y * stride + firstX * TexelBytes
                let from = row * footprint.width * TexelBytes
                Slice.copy(pixels[into until into + rowBytes], texels[from until from + rowBytes])
            }
        }
    }
}

func packAstcLdrColor(color: Simd.U32x4)->u32 =>
    (color[0] >> 8) | ((color[1] >> 8) << 8) | ((color[2] >> 8) << 16) | ((color[3] >> 8) << 24)

func packAstcChannels16(color: Simd.U32x4)->Simd.U32x2 =>
    cast(Simd.U32x2, [color[0] | (color[1] << 16), color[2] | (color[3] << 16)])

func unpackAstcChannels16(words: Simd.U32x2)->Simd.U32x4 =>
    cast(Simd.U32x4, [words[0] & 65535, words[0] >> 16, words[1] & 65535, words[1] >> 16])

func isKnownAstcFootprint(footprint: Footprint)->bool
{
    for known in Ktx2.AstcFootprints where footprint.width == known.width and footprint.height == known.height
    {
        return true
    }

    return false
}

// The first word of each record packs grid dimensions, partition count, dual-plane
// channel and partition seed. HDR has an additional logarithmic-channel mask and
// two words per endpoint. A zero first word precedes one packed constant texel.
func prepareAstcBlocks!{HDR: bool}(source: [..] const u8, footprint: Footprint)->Array!{u32} fail
{
    const HeaderWords = HDR ? 2_u32 : 1_u32
    const EndpointWords = HDR ? 4_u32 : 2_u32
    const ConstantWords = HDR ? 3_u32 : 2_u32
    let count = source.count / 16
    let limit = ImageMapStorageBytes / #sizeof(u32)
    if count > limit
    {
        fail ImageProcessingError{"Prepared ASTC blocks exceed the GPU storage limit"}
    }

    // The block index gives an offset into the compact words following the directory.
    var words: #returntype
    words.resize(count)
    for index in count
    {
        var block: AstcBlock
        readAstcBlock(ref block, source[index * 16 until (index + 1) * 16], footprint, HDR)
        words[index] = cast(u32, words.count)
        if block.uniform
        {
            if words.count + ConstantWords > limit
            {
                fail ImageProcessingError{"Prepared ASTC blocks exceed the GPU storage limit"}
            }

            #static if HDR
            {
                const ErrorColor: Simd.U32x4 = [0xFFFF, 0, 0xFFFF, 0xFFFF]
                let color = block.failed ? astcTexelHalves(ErrorColor, 0) :
                            block.logarithmic[0] ? block.first[0] : astcTexelHalves(block.first[0], 0)
                let packed = packAstcChannels16(color)
                words.add([0_u32, packed[0], packed[1]])
            }
            else
            {
                words.add([0_u32, block.failed ? 0xFFFF00FF_u32 : packAstcLdrColor(block.first[0])])
            }
            continue
        }

        let layout = block.layout
        let gridSize = layout.width * layout.height
        let weightCount = gridSize * (layout.dualPlane ? 2_u32 : 1_u32)
        let weightWords = (weightCount + 3) / 4
        if words.count + HeaderWords + block.partitions * EndpointWords + weightWords > limit
        {
            fail ImageProcessingError{"Prepared ASTC blocks exceed the GPU storage limit"}
        }

        let flags = layout.width | (layout.height << 4) | (block.partitions << 8) |
                    (block.planeChannel << 11) | (block.partitionIndex << 14)
        words.add(flags)
        #static if HDR
        {
            var logarithmic: u32
            for partition in block.partitions
            {
                logarithmic |= cast(u32, block.logarithmic[partition]) << (partition * 4)
            }

            words.add(logarithmic)
            for partition in block.partitions
            {
                let first = packAstcChannels16(block.first[partition])
                let second = packAstcChannels16(block.second[partition])
                words.add([first[0], first[1], second[0], second[1]])
            }
        }
        else
        {
            for partition in block.partitions
            {
                words.add([packAstcLdrColor(block.first[partition]), packAstcLdrColor(block.second[partition])])
            }
        }

        // Pack the active weight grids without the native decoder's zero padding.
        for word in weightWords
        {
            var packed: u32
            for lane in Math.min(4_u32, weightCount - word * 4)
            {
                let weight = word * 4 + lane
                let at = weight / gridSize * AstcPlaneSize + weight % gridSize
                packed |= cast(u32, block.weights[at]) << (8 * lane)
            }

            words.add(packed)
        }
    }

    return words
}
