//! Format: FITS HCOMPRESS_1 tile packets.
//! Role: Unpacks signed quadtree coefficients and reverses the integer H-transform.

#global #[Swag.StrictSafety]
#global namespace Fits

using Swag, Core, Core.Errors

internal struct HSize
{
    width, height: u64
}

internal struct HCompressDecoder
{
    coefficients, intermediate: Array!{s64}
    tree, expanded: Array!{u8}
}

internal const HCodes: [16] u8 = [0x3E, 0x00, 0x01, 0x08, 0x02, 0x09, 0x1A, 0x1B,
                                  0x03, 0x1C, 0x0A, 0x1D, 0x0B, 0x1E, 0x3F, 0x0C]
internal const HLengths: [16] u8 = [6, 3, 3, 4, 3, 4, 5, 5, 3, 5, 4, 5, 4, 5, 6, 4]

// Entries pack the prefix length and its four child-presence flags.
private func buildHCodebook()->[64] u8
{
    var result: #returntype
    for symbol in HCodes.count
    {
        let length = HLengths[symbol]
        let suffix = 6 - length
        let start  = HCodes[symbol] << suffix
        for index in 1_u8 << suffix
        {
            result[start + index] = (length << 4) | cast(u8, symbol)
        }
    }

    return result
}

private const HCodebook = #run buildHCodebook()

#[Swag.Inline]
private func readHCode(bits: *TileBits)->u8 fail
{
    try bits.fill(6)
    let entry = HCodebook[bits.window >> 58]
    bits.drop(entry >> 4)
    return entry & 15
}

internal func hLevels(levels: [..] HSize, width, height: u64)->u64
{
    var size  = HSize{width, height}
    var count = 1_u64
    levels[0] = size
    while size.width > 1 or size.height > 1
    {
        size.width    = (size.width + 1) / 2
        size.height   = (size.height + 1) / 2
        levels[count] = size
        count         += 1
    }

    return count
}

private func writeHPlane(target: [..] s64, map: [..] const u8, width, height, stride: u64, bit: u32)
{
    let pairsWide = width / 2
    let pairsHigh = height / 2
    let mapWidth  = (width + 1) / 2
    for row in pairsHigh
    {
        let symbols = map[row * mapWidth until (row + 1) * mapWidth]
        let top     = target[row * 2 * stride until row * 2 * stride + width]
        let bottom  = target[(row * 2 + 1) * stride until (row * 2 + 1) * stride + width]
        for column in pairsWide
        {
            let flag = cast(s64, symbols[column])
            let x    = column * 2
            top[x]        |= (flag >> 3) << bit
            top[x + 1]    |= ((flag >> 2) & 1) << bit
            bottom[x]     |= ((flag >> 1) & 1) << bit
            bottom[x + 1] |= (flag & 1) << bit
        }

        if width & 1
        {
            let flag = cast(s64, symbols[pairsWide])
            top[width - 1]    |= (flag >> 3) << bit
            bottom[width - 1] |= ((flag >> 1) & 1) << bit
        }
    }

    if height & 1
    {
        let symbols   = map[pairsHigh * mapWidth until (pairsHigh + 1) * mapWidth]
        let targetRow = target[(height - 1) * stride until (height - 1) * stride + width]
        for column in pairsWide
        {
            let flag = cast(s64, symbols[column])
            let x    = column * 2
            targetRow[x]     |= (flag >> 3) << bit
            targetRow[x + 1] |= ((flag >> 2) & 1) << bit
        }

        if width & 1
        {
            targetRow[width - 1] |= cast(s64, symbols[pairsWide] >> 3) << bit
        }
    }
}

private func expandHTree(bits: *TileBits, parent: [..] const u8, children: [..] u8, size: HSize, parentWidth: u64) fail
{
    // Codes within each level are stored in reverse raster order.
    for var row = size.height; row > 0; row -= 1
    {
        let y      = row - 1
        let source = parent[(y / 2) * parentWidth until (y / 2 + 1) * parentWidth]
        let output = children[y * size.width until (y + 1) * size.width]
        let topBit = 3_u32 - (cast(u32, y) & 1) * 2
        for var column = size.width; column > 0; column -= 1
        {
            let x        = column - 1
            let occupied = (source[x / 2] >> (topBit - (cast(u32, x) & 1))) & 1
            output[x] = occupied ? try readHCode(bits) : 0
        }
    }
}

private func readHPlanes(codec: *HCompressDecoder, bits: *TileBits, target: [..] s64, width, height, stride: u64, depth: u8) fail
    where ends codec.expanded
    where ends codec.tree
{
    if not depth
    {
        return
    }

    let mapWide = (width + 1) / 2
    let mapHigh = (height + 1) / 2
    let count   = mapWide * mapHigh
    var ladder: [32] HSize
    let levels  = hLevels(ladder, mapWide, mapHigh)
    codec.tree.resizeUninitialized(count)
    codec.expanded.resizeUninitialized(count)
    for var level = cast(u32, depth); level > 0; level -= 1
    {
        let plane  = level - 1
        let coding = try bits.read(4)
        let tree   = codec.tree.toSlice()
        if not coding
        {
            for index in count
            {
                tree[index] = cast(u8, try bits.read(4))
            }
        }
        else if coding == 15
        {
            let root = try readHCode(bits)
            if not count
            {
                if root
                {
                    fail InvalidFormatError{"FITS HCOMPRESS uses a nonempty code for an empty quadrant"}
                }

                continue
            }

            // Each level is read next to the one above it. The last one ends in the tree.
            let expanded = codec.expanded.toSlice()
            var inTree   = levels & 1 != 0
            if inTree
            {
                tree[0] = root
            }
            else
            {
                expanded[0] = root
            }

            for var stage = levels - 1; stage > 0; stage -= 1
            {
                let above = inTree ? tree : expanded
                let below = inTree ? expanded : tree
                try expandHTree(bits, above, below, ladder[stage - 1], ladder[stage].width)
                inTree = not inTree
            }
        }
        else
        {
            fail InvalidFormatError{"FITS HCOMPRESS bit plane coding is invalid"}
        }

        if count
        {
            writeHPlane(target, tree, width, height, stride, plane)
        }
    }
}

#[Swag.Inline]
internal func roundHCoefficient!{T}(value, unit: T)->T
    where never writes
{
    return (value + unit / 2 - cast(T, value < 0 and unit > 1)) & -unit
}

#[Swag.Inline]
private func hSample!{T}(value: s64)->T fail
{
    #static if T == s64
    {
        return value
    }
    else
    {
        #static if T == u8
        {
            const Lower = 0
            const Upper = U8.Max
        }
        else if T == u16
        {
            const Lower = S16.Min
            const Upper = S16.Max
        }
        else
        {
            const Lower = S32.Min
            const Upper = S32.Max
        }

        if value < Lower or value > Upper
        {
            fail InvalidFormatError{"FITS HCOMPRESS sample is outside its declared range"}
        }

        return Math.nativeToBigEndian(cast #wrap(T, value))
    }
}

// Writes the two samples that share an average and a difference. `even` and `odd` are the offsets of their bytes.
#[Swag.Inline]
private func invertHPair!{T}(target: [..] u8, even, odd: u64, average, difference, unit: s64, shift: u32) fail
{
    let detail = roundHCoefficient(difference, unit)
    let phase  = detail & unit
    let mean   = average + (average < 0 ? phase : -phase)
    Slice.storeAt(target, even, try hSample!{T}((mean - detail) >> shift))
    Slice.storeAt(target, odd, try hSample!{T}((mean + detail) >> shift))
}

// `target` holds the bytes of the samples, whose rows follow each other.
private func invertHLevel!{T}(input: [..] const s64, stride: u64, target: [..] u8, size, low: HSize, unit: s64, shift: u32) fail
{
    let highWide = size.width / 2
    let highRows = size.height / 2
    let diagonal = unit * 2
    let rowBytes = size.width * #sizeof(T)
    for row in highRows
    {
        let average = input[row * stride until row * stride + size.width]
        let detail  = input[(row + low.height) * stride until (row + low.height) * stride + size.width]
        let top     = target[row * 2 * rowBytes until (row * 2 + 1) * rowBytes]
        let bottom  = target[(row * 2 + 1) * rowBytes until (row * 2 + 2) * rowBytes]
        for column in highWide
        {
            let a      = average[column]
            let x      = roundHCoefficient(average[column + low.width], diagonal)
            let y      = roundHCoefficient(detail[column], diagonal)
            let c      = roundHCoefficient(detail[column + low.width], unit)
            let parity = c & unit
            let hx     = x + (x < 0 ? parity : -parity)
            let hy     = y + (y < 0 ? parity : -parity)
            let phase  = (hx ^ hy ^ c) & diagonal
            let mean   = a + (a < 0 and not parity ? phase : parity - phase)
            let left   = mean - hx
            let right  = mean + hx
            let across = hy - c
            let cross  = hy + c
            let pixel  = column * 2 * #sizeof(T)
            Slice.storeAt(top, pixel, try hSample!{T}((left - across) >> shift))
            Slice.storeAt(bottom, pixel, try hSample!{T}((left + across) >> shift))
            Slice.storeAt(top, pixel + #sizeof(T), try hSample!{T}((right - cross) >> shift))
            Slice.storeAt(bottom, pixel + #sizeof(T), try hSample!{T}((right + cross) >> shift))
        }

        if size.width & 1
        {
            let last = (row * 2 + 1) * rowBytes - #sizeof(T)
            try invertHPair!{T}(target, last, last + rowBytes, average[highWide], detail[highWide], diagonal, shift)
        }
    }

    if size.height & 1
    {
        let average = input[highRows * stride until highRows * stride + size.width]
        let final   = (size.height - 1) * rowBytes
        for column in highWide
        {
            let pixel = final + column * 2 * #sizeof(T)
            try invertHPair!{T}(target, pixel, pixel + #sizeof(T), average[column], average[column + low.width], diagonal, shift)
        }

        if size.width & 1
        {
            Slice.storeAt(target, final + rowBytes - #sizeof(T), try hSample!{T}(average[highWide] >> shift))
        }
    }
}

#[Swag.Inline]
private func interpolateHSlope(previous, center, next, detail, limit: s64)->s64
{
    let rising  = next - center
    let falling = center - previous
    let lower   = Math.min(Math.max(rising, falling), 0) * 4
    let upper   = Math.clamp(rising, 0, falling) * 4
    if lower >= upper
    {
        return detail
    }

    let ideal  = Math.clamp(next - previous, lower, upper)
    let change = (ideal - detail * 8) / 8
    return detail + Math.clamp(change, -limit, limit)
}

private func interpolateHDetails(input: [..] s64, stride: u64, low: HSize, limit: s64)
{
    // Neighboring means constrain the detail coefficients inside the quantizer's uncertainty.
    if low.height > 2
    {
        for row in 1 until low.height - 1
        {
            let top    = input[(row - 1) * stride until (row - 1) * stride + low.width]
            let center = input[row * stride until row * stride + low.width]
            let bottom = input[(row + 1) * stride until (row + 1) * stride + low.width]
            let detail = input[(row + low.height) * stride until (row + low.height) * stride + low.width]
            for column in low.width
            {
                detail[column] = interpolateHSlope(top[column], center[column], bottom[column], detail[column], limit)
            }
        }
    }

    if low.width > 2
    {
        for row in low.height
        {
            let center = input[row * stride until row * stride + low.width]
            let detail = input[row * stride + low.width until row * stride + 2 * low.width - 1]
            for column in 1 until low.width - 1
            {
                detail[column] = interpolateHSlope(center[column - 1], center[column], center[column + 1], detail[column], limit)
            }
        }
    }

    if low.width <= 2 or low.height <= 2
    {
        return
    }

    for row in 1 until low.height - 1
    {
        let top     = input[(row - 1) * stride until (row - 1) * stride + low.width]
        let center  = input[row * stride until row * stride + low.width]
        let bottom  = input[(row + 1) * stride until (row + 1) * stride + low.width]
        let yDetail = input[(row + low.height) * stride until (row + low.height) * stride + low.width]
        let xDetail = input[row * stride + low.width to]
        let mixed   = input[(row + low.height) * stride + low.width to]
        for column in 1 until low.width - 1
        {
            let current            = center[column]
            let se                 = bottom[column + 1] - current
            let sw                 = current - bottom[column - 1]
            let ne                 = current - top[column + 1]
            let nw                 = top[column - 1] - current
            let dx                 = xDetail[column] * 2
            let dy                 = yDetail[column] * 2
            let biases:    [4] s64 = [-dy - dx, dy - dx, -dy + dx, dy + dx]
            let contrasts: [4] s64 = [se, sw, ne, nw]
            var minSlope           = S64.Min
            var maxSlope           = S64.Max
            for index in 4
            {
                minSlope = Math.max(minSlope, Math.min(contrasts[index], 0) + biases[index])
                maxSlope = Math.min(maxSlope, Math.max(contrasts[index], 0) + biases[index])
            }

            if minSlope < maxSlope
            {
                let curvature = Math.clamp(se + sw + ne + nw, minSlope * 16, maxSlope * 16)
                let change    = (curvature - mixed[column] * 64) / 64
                mixed[column] += Math.clamp(change, -limit, limit)
            }
        }
    }
}

private func invertHTile!{T}(codec: *HCompressDecoder, coefficients: [..] s64, target: [..] u8, width, height: u64, smoothing: s64) fail
    where ends codec.intermediate
{
    var ladder: [32] HSize
    let levels = hLevels(ladder, width, height)
    if levels == 1
    {
        Slice.storeAt(target, 0, try hSample!{T}(coefficients[0]))
        return
    }

    coefficients[0] = roundHCoefficient(coefficients[0], 1_s64 << levels)
    if levels > 2
    {
        codec.intermediate.resizeUninitialized(ladder[1].width * ladder[1].height)
        let scratch = codec.intermediate.toSlice()
        for var level = levels - 2; level > 0; level -= 1
        {
            let size = ladder[level]
            let low  = ladder[level + 1]
            if smoothing
            {
                interpolateHDetails(coefficients, width, low, smoothing)
            }

            try invertHLevel!{s64}(coefficients, width, Slice.asMutableBytes(scratch), size, low, 1_s64 << level, 1)
            for row in size.height
            {
                Slice.copy(coefficients[row * width until row * width + size.width], scratch[row * size.width until (row + 1) * size.width])
            }
        }
    }

    if smoothing
    {
        interpolateHDetails(coefficients, width, ladder[1], smoothing)
    }

    try invertHLevel!{T}(coefficients, width, target, ladder[0], ladder[1], 1, 2)
}

internal func decodeHCompress(codec: *HCompressDecoder, target: [..] u8, width, height: u64, packet: [..] const u8, wordBytes: u64, smooth: bool) fail
    where ends codec.coefficients
    where ends codec.expanded
    where ends codec.intermediate
    where ends codec.tree
{
    const HeaderSize = 25
    if packet.count <= HeaderSize or packet[0] != 0xDD or packet[1] != 0x99
    {
        fail InvalidFormatError{"FITS HCOMPRESS tile marker is missing"}
    }

    if Math.readBigEndian!{u32}(packet, 2) != height or Math.readBigEndian!{u32}(packet, 6) != width
    {
        fail InvalidFormatError{"FITS HCOMPRESS packet dimensions do not match its tile"}
    }

    let dc        = cast #bit(s64, Math.readBigEndian!{u64}(packet, 14))
    let scale     = Math.max(1_s64, cast(s64, cast #bit(s32, Math.readBigEndian!{u32}(packet, 10))))
    let smoothing = smooth ? scale / 2 : 0

    if packet[22] > 59 or packet[23] > 59 or packet[24] > 59
    {
        fail InvalidFormatError{"FITS HCOMPRESS coefficient precision exceeds its range"}
    }

    let count = width * height
    codec.coefficients.resizeUninitialized(count)
    let coefficients = codec.coefficients.toSlice()
    Slice.clear(coefficients)
    var bits      = TileBits{packet[HeaderSize to]}
    let lowWidth  = (width + 1) / 2
    let lowHeight = (height + 1) / 2
    let lowRows   = lowHeight * width
    try readHPlanes(codec, ref bits, coefficients, lowWidth, lowHeight, width, packet[22])
    try readHPlanes(codec, ref bits, coefficients[Math.min(lowWidth, count) to], width - lowWidth, lowHeight, width, packet[23])
    try readHPlanes(codec, ref bits, coefficients[Math.min(lowRows, count) to], lowWidth, height - lowHeight, width, packet[23])
    try readHPlanes(codec, ref bits, coefficients[Math.min(lowRows + lowWidth, count) to], width - lowWidth, height - lowHeight, width, packet[24])
    if try bits.read(4) != 0
    {
        fail InvalidFormatError{"FITS HCOMPRESS end-of-plane marker is invalid"}
    }

    bits.drop(bits.available & 7)

    // Interpolation also scales local coefficient differences by up to 64.
    let bound = (1_s64 << (smoothing ? 54 : 58)) / scale
    for index in count
    {
        let magnitude = coefficients[index]
        if magnitude
        {
            if magnitude > bound
            {
                fail InvalidFormatError{"FITS HCOMPRESS coefficient is out of range"}
            }

            let negative = try bits.read(1)
            coefficients[index] = (negative ? -magnitude : magnitude) * scale
        }
    }

    if dc < -bound or dc > bound
    {
        fail InvalidFormatError{"FITS HCOMPRESS DC coefficient is out of range"}
    }

    coefficients[0] = dc * scale
    switch wordBytes
    {
    case 1:  try invertHTile!{u8}(codec, coefficients, target, width, height, smoothing)
    case 2:  try invertHTile!{u16}(codec, coefficients, target, width, height, smoothing)
    default: try invertHTile!{u32}(codec, coefficients, target, width, height, smoothing)
    }
}
