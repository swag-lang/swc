//! Format: ASTC 4x4 LDR block decompression for KTX2.
//! Supported: Every block mode legal for a 4x4 footprint, including weight grids smaller than the block,
//!            one to four partitions, every LDR endpoint mode, dual-plane blocks, and LDR void extents,
//!            decoded to RGBA8 the way the LDR profile defines UNORM8 output.
//! Not supported: Other footprints and 3D blocks. Illegal encodings, HDR endpoint modes, and HDR void
//!                extents decode to the error color, as the LDR profile requires.
//! Role: This file reconstructs the sixteen texels of one 128-bit ASTC block.
//
#global namespace TextureBlocks

using Core, Core.Math

// Magenta, the color of every texel of an illegal block in the LDR profile.
internal const AstcErrorColor = 0xFFFF00FF_u32

// Integer sequence ranges from 2 to 256 levels: the plain bits of each value, and the trit (3) or
// quint (5) that multiplies them, or 1 when the value is plain bits only.
private const AstcRangeBits: [21] u32 = [1, 0, 2, 0, 1, 3, 1, 2, 4, 2, 3, 5, 3, 4, 6, 4, 5, 7, 5, 6, 8]
private const AstcRangeBase: [21] u32 = [1, 3, 1, 5, 3, 1, 5, 3, 1, 5, 3, 1, 5, 3, 1, 5, 3, 1, 5, 3, 1]

// Color endpoints use at least six levels, and at most the largest range that fits.
private const AstcMinColorRange = 4_u32
private const AstcMaxColorRange = 20_u32

// The block footprint, and the weight grid of 4x4 texels with its interpolation padding.
private const AstcBlockSize = 4_u32
private const AstcPlaneSize = 24_u32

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
private func decodeAstcIntegers(stream: *AstcStream, range, count: u32, values: [*] u32)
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

    // Ranges 0 and 1 are reserved, and a 4x4 block holds at most a 4x4 weight grid.
    if range < 2 or result.width > AstcBlockSize or result.height > AstcBlockSize
    {
        return result
    }

    result.weightRange = (precise ? 6_u32 : 0) + range - 2
    result.legal       = true
    return result
}

// Returns the color of a void-extent block, or the error color for an HDR or malformed one.
private func astcVoidExtentColor(block: AstcBits)->u32
{
    // Bit 9 selects HDR, and bits 10 and 11 are reserved ones.
    if block.field(9, 3) != 6
    {
        return AstcErrorColor
    }

    // All-ones coordinates mark a constant block; any other extent must not be empty.
    let lowS    = block.field(12, 13)
    let highS   = block.field(25, 13)
    let lowT    = block.field(38, 13)
    let highT   = block.field(51, 13)
    let allOnes = (lowS & highS & lowT & highT) == 0x1FFF
    if not allOnes and (lowS >= highS or lowT >= highT)
    {
        return AstcErrorColor
    }

    // Keep the top eight bits of each UNORM16 channel.
    return block.field(72, 8) |
           (block.field(88, 8) << 8) |
           (block.field(104, 8) << 16) |
           (block.field(120, 8) << 24)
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
private func transferAstcBits(values: [*] s32, high, low: u32)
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
private func astcEndpoints(mode: u32, v: [*] s32)->AstcEndpointPair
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
private func astcPartition(index, partitions, x, y: u32)->u32
{
    let seed = index + (partitions - 1) * 1024
    let hash = astcHash(seed)

    // Blocks of fewer than 31 texels double their coordinates; a 2D block ignores the depth seeds.
    let column     = x << 1
    let row        = y << 1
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

// Bilinearly samples the `width` x `height` weight grid of one plane at texel (`x`, `y`).
private func astcTexelWeight(grid: [*] const u32, plane, width, height, x, y: u32)->u32
{
    // A 4x4 footprint scales texel coordinates by (1024 + 2) / 3 before mapping them to the grid.
    const Scale = (1024 + AstcBlockSize / 2) / (AstcBlockSize - 1)
    let gridX    = (Scale * x * (width - 1) + 32) >> 6
    let gridY    = (Scale * y * (height - 1) + 32) >> 6
    let fracX    = gridX & 15
    let fracY    = gridY & 15
    let weight11 = (fracX * fracY + 8) >> 4
    let weight10 = fracY - weight11
    let weight01 = fracX - weight11
    let weight00 = 16 + weight11 - fracX - fracY

    // Zero-weight neighbors past the grid edge read the padding after it.
    let first = plane * AstcPlaneSize + (gridX >> 4) + (gridY >> 4) * width
    return (grid[first] * weight00 +
            grid[first + 1] * weight01 +
            grid[first + width] * weight10 +
            grid[first + width + 1] * weight11 + 8) >> 4
}

private func fillAstcBlock(pixels: *[16] u32, color: u32)
{
    for index in 16
    {
        (deref pixels)[index] = color
    }
}

// Decodes one ASTC 4x4 block to sixteen RGBA8 texels, row by row with red in the low byte.
//
// Illegal blocks and HDR content decode to `AstcErrorColor`.
#[Swag.NoInline]
func decodeAstcBlock(source: [*] const u8, pixels: *[16] u32)
{
    let block = AstcBits{loadAlphaBits(source), loadAlphaBits(source + 8)}
    let mode  = block.field(0, 11)
    if (mode & 0x1FF) == 0x1FC
    {
        fillAstcBlock(pixels, astcVoidExtentColor(block))
        return
    }

    let layout     = astcBlockMode(mode)
    let partitions = block.field(11, 2) + 1
    if not layout.legal or (layout.dualPlane and partitions == 4)
    {
        fillAstcBlock(pixels, AstcErrorColor)
        return
    }

    let planes      = layout.dualPlane ? 2_u32 : 1
    let weightCount = layout.width * layout.height * planes
    let weightBits  = astcIntegerBits(layout.weightRange, weightCount)
    if weightBits < 24 or weightBits > 96
    {
        fillAstcBlock(pixels, AstcErrorColor)
        return
    }

    // A shared endpoint mode, or a base class with per-partition choices whose high bits sit
    // below the weights. The dual-plane channel selector sits below them.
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

    var planeChannel = 4_u32
    if layout.dualPlane
    {
        colorEnd     -= 2
        planeChannel = block.field(colorEnd, 2)
    }

    // HDR endpoint modes are errors in the LDR profile.
    var colorCount = 0_u32
    for partition in partitions
    {
        let endpointMode = endpointModes[partition]
        if isAstcHdrEndpointMode(endpointMode)
        {
            fillAstcBlock(pixels, AstcErrorColor)
            return
        }

        colorCount += ((endpointMode >> 2) + 1) * 2
    }

    // Endpoints use the largest range whose integers fit between the configuration and the weights.
    var colorRange = AstcMaxColorRange
    if colorCount <= 18 and colorEnd >= colorStart
    {
        while colorRange >= AstcMinColorRange and astcIntegerBits(colorRange, colorCount) > colorEnd - colorStart
        {
            colorRange -= 1
        }
    }

    if colorCount > 18 or colorEnd < colorStart or colorRange < AstcMinColorRange
    {
        fillAstcBlock(pixels, AstcErrorColor)
        return
    }

    var colorValues: [64] u32
    var colorStream = AstcStream{block, colorStart}
    decodeAstcIntegers(ref colorStream, colorRange, colorCount, cast([*] u32, ref colorValues))

    var endpoints: [4] AstcEndpointPair
    var next = 0_u32
    for partition in partitions
    {
        var values: [8] s32
        let count = ((endpointModes[partition] >> 2) + 1) * 2
        for index in count
        {
            values[index] = cast(s32, unquantizeAstcColor(colorRange, colorValues[next + index]))
        }

        endpoints[partition] = astcEndpoints(endpointModes[partition], cast([*] s32, ref values))
        next += count
    }

    // Weights fill the block downward from its last bit, so read them from the bit-reversed block.
    var weightValues: [64] u32
    var weightStream = AstcStream{AstcBits{Math.reverse(block.high), Math.reverse(block.low)}, 0}
    decodeAstcIntegers(ref weightStream, layout.weightRange, weightCount, cast([*] u32, ref weightValues))

    // The two planes interleave their weights at each grid point.
    var weights: [48] u32
    for index in weightCount
    {
        let plane = index % planes
        weights[plane * AstcPlaneSize + index / planes] = unquantizeAstcWeight(layout.weightRange, weightValues[index])
    }

    let partitionIndex = block.field(13, 10)
    for y in AstcBlockSize
    {
        for x in AstcBlockSize
        {
            let partition = partitions > 1 ? astcPartition(partitionIndex, partitions, x, y) : 0
            let weight0   = astcTexelWeight(cast([*] const u32, ref weights), 0, layout.width, layout.height, x, y)
            let weight1   = layout.dualPlane ? astcTexelWeight(cast([*] const u32, ref weights), 1, layout.width, layout.height, x, y) : weight0
            let pair      = endpoints[partition]

            // Interpolate the UNORM16 expansion of each channel and keep its top eight bits.
            var color = 0_u32
            for channel in 4
            {
                let shift  = cast(u32, channel) * 8
                let weight = cast(u32, channel) == planeChannel ? weight1 : weight0
                let first  = ((pair.first >> shift) & 255) * 257
                let second = ((pair.second >> shift) & 255) * 257
                let value  = (first * (64 - weight) + second * weight + 32) >> 6
                color |= (value >> 8) << shift
            }

            (deref pixels)[y * AstcBlockSize + x] = color
        }
    }
}
