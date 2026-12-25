//! Format: FITS HCOMPRESS_1 tile packets.
//! Role: Unpacks signed quadtree coefficients and reverses the integer H-transform.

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

internal func hLevels(levels: [*] HSize, width, height: u64)->u64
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

private func writeHPlane(target: [*] s64, map: [*] const u8, width, height, stride: u64, bit: u32)
{
    let pairsWide = width / 2
    let pairsHigh = height / 2
    let mapWidth  = (width + 1) / 2
    for row in pairsHigh
    {
        let symbols = map + row * mapWidth
        let top     = target + row * 2 * stride
        let bottom  = top + stride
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
        let symbols   = map + pairsHigh * mapWidth
        let targetRow = target + (height - 1) * stride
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

private func expandHTree(bits: *TileBits, parent: [*] const u8, children: [*] u8, size: HSize, parentWidth: u64) fail
{
    // Codes within each level are stored in reverse raster order.
    for var row = size.height; row > 0; row -= 1
    {
        let y      = row - 1
        let source = parent + (y / 2) * parentWidth
        let output = children + y * size.width
        let topBit = 3_u32 - (cast(u32, y) & 1) * 2
        for var column = size.width; column > 0; column -= 1
        {
            let x        = column - 1
            let occupied = (source[x / 2] >> (topBit - (cast(u32, x) & 1))) & 1
            output[x] = occupied ? try readHCode(bits) : 0
        }
    }
}

private func readHPlanes(codec: *HCompressDecoder, bits: *TileBits, target: [*] s64, width, height, stride: u64, depth: u8) fail
{
    if not depth
    {
        return
    }

    let mapWide = (width + 1) / 2
    let mapHigh = (height + 1) / 2
    let count   = mapWide * mapHigh
    var ladder: [32] HSize
    let levels  = hLevels(ladder.buffer, mapWide, mapHigh)
    codec.tree.reserve(Math.max(1_u64, count))
    codec.expanded.reserve(count)
    for var level = cast(u32, depth); level > 0; level -= 1
    {
        let plane  = level - 1
        let coding = try bits.read(4)
        var tree   = codec.tree.storage()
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

            tree[0] = root
            var expanded = codec.expanded.storage()
            for var stage = levels - 1; stage > 0; stage -= 1
            {
                try expandHTree(bits, tree, expanded, ladder[stage - 1], ladder[stage].width)
                let swap = tree
                tree     = expanded
                expanded = swap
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

#[Swag.Inline]
private func invertHPair!{T}(even, odd: [*] T, average, difference, unit: s64, shift: u32) fail
{
    let detail = roundHCoefficient(difference, unit)
    let phase  = detail & unit
    let mean   = average + (average < 0 ? phase : -phase)
    even[0] = try hSample!{T}((mean - detail) >> shift)
    odd[0]  = try hSample!{T}((mean + detail) >> shift)
}

private func invertHLevel!{T}(input: [*] const s64, stride: u64, target: [*] T, size, low: HSize, unit: s64, shift: u32) fail
{
    let highWide = size.width / 2
    let highRows = size.height / 2
    let diagonal = unit * 2
    for row in highRows
    {
        let average = input + row * stride
        let detail  = average + low.height * stride
        let top     = target + row * 2 * size.width
        let bottom  = top + size.width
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
            let pixel  = column * 2
            top[pixel]        = try hSample!{T}((left - across) >> shift)
            bottom[pixel]     = try hSample!{T}((left + across) >> shift)
            top[pixel + 1]    = try hSample!{T}((right - cross) >> shift)
            bottom[pixel + 1] = try hSample!{T}((right + cross) >> shift)
        }

        if size.width & 1
        {
            let last = size.width - 1
            try invertHPair(top + last, bottom + last, average[highWide], detail[highWide], diagonal, shift)
        }
    }

    if size.height & 1
    {
        let average = input + highRows * stride
        let final   = target + (size.height - 1) * size.width
        for column in highWide
        {
            let pixel = final + column * 2
            try invertHPair(pixel, pixel + 1, average[column], average[column + low.width], diagonal, shift)
        }

        if size.width & 1
        {
            final[size.width - 1] = try hSample!{T}(average[highWide] >> shift)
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

private func interpolateHDetails(input: [*] s64, stride: u64, low: HSize, limit: s64)
{
    // Neighboring means constrain the detail coefficients inside the quantizer's uncertainty.
    if low.height > 2
    {
        for row in 1 until low.height - 1
        {
            let top    = input + (row - 1) * stride
            let center = top + stride
            let bottom = center + stride
            let detail = center + low.height * stride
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
            let center = input + row * stride
            let detail = center + low.width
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
        let top     = input + (row - 1) * stride
        let center  = top + stride
        let bottom  = center + stride
        let yDetail = center + low.height * stride
        let xDetail = center + low.width
        let mixed   = yDetail + low.width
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

private func invertHTile!{T}(codec: *HCompressDecoder, coefficients: [*] s64, target: [*] T, width, height: u64, smoothing: s64) fail
{
    var ladder: [32] HSize
    let levels = hLevels(ladder.buffer, width, height)
    if levels == 1
    {
        target[0] = try hSample!{T}(coefficients[0])
        return
    }

    coefficients[0] = roundHCoefficient(coefficients[0], 1_s64 << levels)
    if levels > 2
    {
        codec.intermediate.reserve(ladder[1].width * ladder[1].height)
        let scratch = codec.intermediate.storage()
        for var level = levels - 2; level > 0; level -= 1
        {
            let size = ladder[level]
            let low  = ladder[level + 1]
            if smoothing
            {
                interpolateHDetails(coefficients, width, low, smoothing)
            }

            try invertHLevel(coefficients, width, scratch, size, low, 1_s64 << level, 1)
            for row in size.height
            {
                Memory.copy(coefficients + row * width, scratch + row * size.width, size.width * 8)
            }
        }
    }

    if smoothing
    {
        interpolateHDetails(coefficients, width, ladder[1], smoothing)
    }

    try invertHLevel(coefficients, width, target, ladder[0], ladder[1], 1, 2)
}

internal func decodeHCompress(codec: *HCompressDecoder, target: [*] u8, width, height: u64, packet: [..] const u8, wordBytes: u64, smooth: bool) fail
    where ends codec.coefficients
    where ends codec.intermediate
{
    const HeaderSize = 25
    if packet.count <= HeaderSize or packet[0] != 0xDD or packet[1] != 0x99
    {
        fail InvalidFormatError{"FITS HCOMPRESS tile marker is missing"}
    }

    let fields = cast([*] const u32, packet.buffer + 2)
    if Math.bigEndianToNative(fields[0]) != height or Math.bigEndianToNative(fields[1]) != width
    {
        fail InvalidFormatError{"FITS HCOMPRESS packet dimensions do not match its tile"}
    }

    let dc        = cast #bit(s64, Math.bigEndianToNative(cast([*] const u64, packet.buffer + 14)[0]))
    let scale     = Math.max(1_s64, cast(s64, cast #bit(s32, Math.bigEndianToNative(fields[2]))))
    let smoothing = smooth ? scale / 2 : 0

    if packet[22] > 59 or packet[23] > 59 or packet[24] > 59
    {
        fail InvalidFormatError{"FITS HCOMPRESS coefficient precision exceeds its range"}
    }

    let count = width * height
    codec.coefficients.reserve(count)
    let coefficients = codec.coefficients.storage()
    Memory.clear(coefficients, count * 8)
    var bits      = TileBits{packet.buffer + HeaderSize, packet.buffer + packet.count}
    let lowWidth  = (width + 1) / 2
    let lowHeight = (height + 1) / 2
    let lowRows   = lowHeight * width
    try readHPlanes(codec, ref bits, coefficients, lowWidth, lowHeight, width, packet[22])
    try readHPlanes(codec, ref bits, coefficients + lowWidth, width - lowWidth, lowHeight, width, packet[23])
    try readHPlanes(codec, ref bits, coefficients + lowRows, lowWidth, height - lowHeight, width, packet[23])
    try readHPlanes(codec, ref bits, coefficients + lowRows + lowWidth, width - lowWidth, height - lowHeight, width, packet[24])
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
    case 1:  try invertHTile(codec, coefficients, target, width, height, smoothing)
    case 2:  try invertHTile(codec, coefficients, cast([*] u16, target), width, height, smoothing)
    default: try invertHTile(codec, coefficients, cast([*] u32, target), width, height, smoothing)
    }
}
