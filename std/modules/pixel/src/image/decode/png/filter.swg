//! Format: Portable Network Graphics (PNG) decoder component.
//! Supported: Standard grayscale, true-color, indexed, grayscale-alpha, and true-color-alpha images, including Adam7 and supported metadata.
//! Not supported: Unknown critical chunks and images requiring more than 2 GiB of decoded storage.
//! Role: This file owns PNG row unfiltering.
//
// @LICENCE: BSD-2-Clause
// @ORIGIN: libspng, https://github.com/randy408/libspng
// @MODIFIED: Ported and modified for Swag.
// @NOTICE: /THIRDPARTY.md#libspng

#global #[Swag.StrictSafety]
#global namespace Png

using Core, Core.Errors

const Expand4LowBytes  = cast(Math.Simd.U8x16, [0_u8, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7])
const Expand4HighBytes = cast(Math.Simd.U8x16, [8_u8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13, 14, 14, 15, 15])
const Expand4HighMask  = cast(Math.Simd.U8x16, [15_u8, 0, 15, 0, 15, 0, 15, 0, 15, 0, 15, 0, 15, 0, 15, 0])
const Expand4LowMask   = cast(Math.Simd.U8x16, [0_u8, 15, 0, 15, 0, 15, 0, 15, 0, 15, 0, 15, 0, 15, 0, 15])
const Expand1Bytes     = cast(Math.Simd.U8x16, [0_u8, 2, 4, 6, 8, 10, 12, 14, 1, 3, 5, 7, 9, 11, 13, 15])
const Expand1Bits      = cast(Math.Simd.U8x16, [128_u8, 64, 32, 16, 8, 4, 2, 1, 128, 64, 32, 16, 8, 4, 2, 1])
const Expand2Bytes     = cast(Math.Simd.U8x16, [0_u8, 4, 8, 12, 1, 5, 9, 13, 2, 6, 10, 14, 3, 7, 11, 15])

#[Swag.Inline]
func expand4Half(value, table: Math.Simd.U8x16, multiplier: u8)->Math.Simd.U8x16
{
    let duplicated = Math.Simd.shuffle(value, table)
    let shifted    = cast #bit(Math.Simd.U8x16, (cast #bit(Math.Simd.U16x8, duplicated) >> 4))
    let nibbles    = (shifted & Expand4HighMask) | (duplicated & Expand4LowMask)
    if multiplier == 1
    {
        return nibbles
    }

    return cast #bit(Math.Simd.U8x16, (cast #bit(Math.Simd.U16x8, nibbles) * cast(u16, multiplier)))
}

func defilterUpRow(source, previous: [..] const u8, destination: [..] u8)
{
    using Math.Simd
    let count  = source.count
    var offset = 0_u64
    while count - offset >= 64
    {
        let input  = source[offset until offset + 64]
        let above  = previous[offset until offset + 64]
        let output = destination[offset until offset + 64]
        Slice.storeAt(output, 0, Slice.loadAt!{U8x32}(input, 0) + Slice.loadAt!{U8x32}(above, 0))
        Slice.storeAt(output, 32, Slice.loadAt!{U8x32}(input, 32) + Slice.loadAt!{U8x32}(above, 32))
        offset += 64
    }

    while count - offset >= 16
    {
        Slice.storeAt(destination, offset, Slice.loadAt!{U8x16}(source, offset) + Slice.loadAt!{U8x16}(previous, offset))
        offset += 16
    }

    while offset < count
    {
        destination[offset] = cast #bit(u8, (source[offset] + #wrap previous[offset]))
        offset += 1
    }
}

// Writes one byte for each four-bit sample, until `destination` is full. The source can be the end of the destination.
func expand4Row(source: [..] const u8, destination: [..] u8, multiplier: u8)
{
    let count = destination.count
    var at    = 0_u64
    var x     = 0_u64
    while count - x >= 32
    {
        let value  = Slice.loadAt!{Math.Simd.U8x16}(source, at)
        let output = destination[x until x + 32]
        Slice.storeAt(output, 0, expand4Half(value, Expand4LowBytes, multiplier))
        Slice.storeAt(output, 16, expand4Half(value, Expand4HighBytes, multiplier))
        at += 16
        x  += 32
    }

    while count - x >= 2
    {
        let value  = source[at]
        let output = destination[x until x + 2]
        output[0] = cast(u8, (value >> 4)) * multiplier
        output[1] = cast(u8, (value & 15)) * multiplier
        at        += 1
        x         += 2
    }

    if x < count
    {
        destination[x] = cast(u8, (source[at] >> 4)) * multiplier
    }
}

// Writes one byte for each one-bit sample, until `destination` is full. The source can be the end of the destination.
func expand1Row(source: [..] const u8, destination: [..] u8, multiplier: u8)
{
    let count = destination.count
    var at    = 0_u64
    var x     = 0_u64
    while count - x >= 16
    {
        let packed     = Math.readLittleEndian!{u16}(source, at)
        let duplicated = Math.Simd.shuffle(cast #bit(Math.Simd.U8x16, Math.Simd.splat(packed)), Expand1Bytes)
        var expanded   = (duplicated & Expand1Bits) == Expand1Bits
        if multiplier == 1
        {
            expanded &= Math.Simd.splat(1_u8)
        }

        Slice.storeAt(destination, x, expanded)
        at += 2
        x  += 16
    }

    while x < count
    {
        // Read the byte first: the samples can be written over it.
        let value  = source[at]
        let output = destination[x until Math.min(count, x + 8)]
        for i in output.count
        {
            output[i] = cast(u8, ((value >> cast(u32, 7 - i)) & 1)) * multiplier
        }

        at += 1
        x  += 8
    }
}

// Writes one byte for each two-bit sample, until `destination` is full. The source can be the end of the destination.
func expand2Row(source: [..] const u8, destination: [..] u8, multiplier: u8)
{
    let count = destination.count
    var at    = 0_u64
    var x     = 0_u64
    while count - x >= 16
    {
        let packed   = Math.readLittleEndian!{u32}(source, at)
        let bytes    = cast #bit(Math.Simd.U8x16, Math.Simd.splat(packed))
        let words    = cast #bit(Math.Simd.U32x4, Math.Simd.shuffle(bytes, Expand2Bytes))
        var expanded = ((words >> 6) & 0x0000_0003_u32) |
                       ((words >> 4) & 0x0000_0300_u32) |
                       ((words >> 2) & 0x0003_0000_u32) |
                       (words & 0x0300_0000_u32)
        if multiplier != 1
        {
            expanded *= cast(u32, multiplier)
        }

        Slice.storeAt(destination, x, expanded)
        at += 4
        x  += 16
    }

    while x < count
    {
        // Read the byte first: the samples can be written over it.
        let value  = source[at]
        let output = destination[x until Math.min(count, x + 4)]
        for i in output.count
        {
            output[i] = cast(u8, ((value >> cast(u32, 6 - 2 * i)) & 3)) * multiplier
        }

        at += 1
        x  += 4
    }
}

func filterPaeth(left, up, upLeft: u8)->u8
{
    let aa = cast(s16, left)
    let bb = cast(s16, up)
    let cc = cast(s16, upLeft)
    let p  = aa + bb - cc
    let pa = Math.abs(cast(s16, (p - aa)))
    let pb = Math.abs(cast(s16, (p - bb)))
    let pc = Math.abs(cast(s16, (p - cc)))
    if pa <= pb and pa <= pc
    {
        return left
    }

    if pb <= pc
    {
        return up
    }

    return upLeft
}

// Widens the low half of one in-bounds vector, one lane per pixel byte.
#[Swag.Inline]
func loadPixelLanes(source: [..] const u8, offset: u64)->Math.Simd.S16x8
{
    return cast #bit(Math.Simd.S16x8, Math.Simd.widenLow(Slice.loadAt!{Math.Simd.U8x16}(source, offset)))
}

// Adds two lane-per-byte pixels the way PNG reconstruction does, modulo 256.
//
// Every lane holds a byte in its low half and zero above it, so adding as bytes wraps each
// channel on its own and leaves the lanes in that same shape.
#[Swag.Inline]
func addPixelLanes(x, y: Math.Simd.S16x8)->Math.Simd.S16x8 => cast #bit(Math.Simd.S16x8, (cast #bit(Math.Simd.U8x16, x) + cast #bit(Math.Simd.U8x16, y)))

// Picks the Paeth predictor per lane, with the same ties as the scalar rule.
//
// The three distances reduce to differences of the neighbours, which keeps every lane inside
// 's16': 'p - left' is 'up - upLeft', 'p - up' is 'left - upLeft', and 'p - upLeft' is their
// sum. Two strict comparisons reproduce the ordered scalar rule — a tie keeps the earlier
// candidate — and keep the dependency chain on 'left' two steps shorter than picking the
// minimum of the three distances first.
#[Swag.Inline]
func paethPredict(left, up, upLeft: Math.Simd.S16x8)->Math.Simd.S16x8
{
    let deltaUp        = up - upLeft
    let deltaLeft      = left - upLeft
    let distanceLeft   = Math.abs(deltaUp)
    let distanceUp     = Math.abs(deltaLeft)
    let distanceUpLeft = Math.abs(deltaUp + deltaLeft)
    let nearer         = Math.Simd.select(distanceUp < distanceLeft, up, left)
    let nearest        = Math.min(distanceUp, distanceLeft)
    return Math.Simd.select(distanceUpLeft < nearest, upLeft, nearer)
}

// Reverses the Average predictor, carrying the reconstructed left pixel in a register.
//
// PNG filters a row byte by byte and every byte depends on the byte one pixel to its left,
// which the scalar form reads back from memory the instant it writes it. Widening a whole
// pixel to one lane per byte carries that dependency in a register instead, so a row costs
// one step per pixel rather than one per channel.
//
// A step writes eight bytes whatever the pixel is wide: the bytes past the current pixel are
// rewritten by the following step, and the scalar tail rewrites the last of them.
func defilterAverageRow(source, previous: [..] const u8, destination: [..] u8, bytesPerPixel: u64)
{
    let count  = source.count
    var offset = 0_u64
    scope
    {
        var left = Math.Simd.splat(0_s16)
        while offset + 16 <= count
        {
            let up        = loadPixelLanes(previous, offset)
            let delta     = loadPixelLanes(source, offset)
            let recovered = addPixelLanes(delta, (left + up) >> 1)
            Slice.storeAt(destination, offset, cast #bit(Math.Simd.U64x2, Math.Simd.packUnsigned(recovered, recovered))[0])
            left   = recovered
            offset += bytesPerPixel
        }
    }

    while offset < count
    {
        let left    = offset >= bytesPerPixel ? destination[offset - bytesPerPixel] : 0_u8
        let average = cast(u8, ((cast(u16, previous[offset]) + left) >> 1))
        destination[offset] = cast #bit(u8, (source[offset] + #wrap average))
        offset += 1
    }
}

// Reverses the Paeth predictor, carrying the reconstructed left pixel in a register.
//
// Same shape as [[Png.defilterAverageRow]], and for the same reason: the predictor of a byte
// needs the byte one pixel to its left, which the scalar form has only just stored.
func defilterPaethRow(source, previous: [..] const u8, destination: [..] u8, bytesPerPixel: u64)
{
    let count  = source.count
    var offset = 0_u64
    scope
    {
        var left   = Math.Simd.splat(0_s16)
        var upLeft = Math.Simd.splat(0_s16)
        while offset + 16 <= count
        {
            let up        = loadPixelLanes(previous, offset)
            let delta     = loadPixelLanes(source, offset)
            let recovered = addPixelLanes(delta, paethPredict(left, up, upLeft))
            Slice.storeAt(destination, offset, cast #bit(Math.Simd.U64x2, Math.Simd.packUnsigned(recovered, recovered))[0])
            left   = recovered
            upLeft = up
            offset += bytesPerPixel
        }
    }

    while offset < count
    {
        let left      = offset >= bytesPerPixel ? destination[offset - bytesPerPixel] : 0_u8
        let upLeft    = offset >= bytesPerPixel ? previous[offset - bytesPerPixel] : 0_u8
        let predictor = filterPaeth(left, previous[offset], upLeft)
        destination[offset] = cast #bit(u8, (source[offset] + #wrap predictor))
        offset += 1
    }
}

func isZeroScanline(source: [..] const u8)->bool
{
    let count  = source.count
    let zero   = Math.Simd.splat(0_u8)
    var offset = 0_u64
    while count - offset >= 16
    {
        if Math.Simd.anyTrue(Slice.loadAt!{Math.Simd.U8x16}(source, offset) != zero)
        {
            return false
        }

        offset += 16
    }

    while offset < count
    {
        if source[offset] != 0
        {
            return false
        }

        offset += 1
    }

    return true
}

// With both neighbours on the same side of the corner, its distance
// cannot beat either. With opposite signs the distances subtract, so
// the comparison stays in byte lanes and ties still favour Left, then Up.
#[Swag.Inline]
func paethPredictBytes(left, up, upLeft: Math.Simd.U8x16)->Math.Simd.U8x16
{
    let lowerLeft    = Math.min(left, upLeft)
    let lowerUp      = Math.min(up, upLeft)
    let distanceLeft = Math.max(up, upLeft) - lowerUp
    let distanceUp   = Math.max(left, upLeft) - lowerLeft
    let nearest      = Math.min(distanceLeft, distanceUp)
    let diagonal     = Math.max(distanceLeft, distanceUp) - nearest
    let crosses      = (lowerLeft == upLeft) ^ (lowerUp == upLeft)
    let nearby       = Math.Simd.select(distanceLeft == nearest, left, up)
    let cornerLoses  = Math.min(diagonal, nearest) == nearest
    return Math.Simd.select(crosses & ~cornerLoses, upLeft, nearby)
}

// Paeth-filter two rows along a diagonal. The second row trails one pixel
// behind the first, making both rows' left, above, and upper-left pixels available.
func defilterPaethPair(firstSource, secondSource, previous: [..] const u8, first, second: [..] u8, bytesPerPixel: u64)
{
    using Core, Math.Simd
    let count = firstSource.count

    // The first pixel's predictor is Up. For pixels narrower than four
    // bytes, the next pixel or scalar tail replaces the provisional bytes.
    let initialSource = cast #bit(U8x16, interleaveLow(splat(Slice.loadAt!{u32}(firstSource, 0)), splat(0_u32)))
    let initialUp     = cast #bit(U8x16, interleaveLow(splat(Slice.loadAt!{u32}(previous, 0)), splat(0_u32)))
    var packed        = cast #bit(U32x4, (initialSource + initialUp))
    Slice.storeAt(first, 0, packed[0])

    var left   = cast #bit(U8x16, packed)
    var upLeft = initialUp
    var offset = bytesPerPixel
    while offset + 4 <= count
    {
        let behind = offset - bytesPerPixel
        let above  = splat(Slice.loadAt!{u32}(previous, offset))
        let up     = cast #bit(U8x16, interleaveLow(above, packed))
        let top    = splat(Slice.loadAt!{u32}(firstSource, offset))
        let bottom = splat(Slice.loadAt!{u32}(secondSource, behind))
        let delta  = cast #bit(U8x16, interleaveLow(top, bottom))
        left   = delta + paethPredictBytes(left, up, upLeft)
        upLeft = up
        packed = cast #bit(U32x4, left)
        Slice.storeAt(first, offset, packed[0])
        Slice.storeAt(second, behind, packed[1])
        offset += bytesPerPixel
    }

    defilterPaethSpan(firstSource, previous, first, offset, count, bytesPerPixel)
    defilterPaethSpan(secondSource, first, second, offset - bytesPerPixel, count, bytesPerPixel)
}

// Restores the bytes of a row from `begin` until `end`, one at a time. The bytes before them are restored already.
func defilterPaethSpan(source, previous: [..] const u8, destination: [..] u8, begin, end, bytesPerPixel: u64)
{
    for index in begin until end
    {
        let left   = index >= bytesPerPixel ? destination[index - bytesPerPixel] : 0_u8
        let upLeft = index >= bytesPerPixel ? previous[index - bytesPerPixel] : 0_u8
        destination[index] = cast #bit(u8, (source[index] + #wrap filterPaeth(left, previous[index], upLeft)))
    }
}

// Pack one pixel per dword so the four rows fit into a byte-lane predictor.
#[Swag.Inline]
func packPaethPixels(p0, p1, p2, p3: u32)->Math.Simd.U32x4
{
    using Core.Math.Simd
    let first  = cast(u64, p0) | (cast(u64, p1) << 32)
    let second = cast(u64, p2) | (cast(u64, p3) << 32)
    return cast #bit(U32x4, interleaveLow(splat(first), splat(second)))
}

#[Swag.Inline]
func startingPaethPixel(source: [..] const u8, pixel, pixelBytes: u64)->u32
{
    var sample = 0_u32
    for i in pixelBytes
    {
        sample |= cast(u32, source[pixel * pixelBytes + i]) << cast(u32, 8 * i)
    }

    return Math.littleEndianToNative(sample)
}

// Four rows share the predictor while trailing their preceding row by one pixel.
// Resolve the starting ramp and the right edge one row at a time.
//
// `input` holds the four encoded rows without the filter byte of the first one.
func defilterPaethFourRows(input, previous: [..] const u8, first, second, third, fourth: [..] u8, pixelBytes: u64)
{
    using Core, Math.Simd
    let count   = first.count
    let source0 = input[0 until count]
    let source1 = input[count + 1 until 2 * count + 1]
    let source2 = input[2 * count + 2 until 3 * count + 2]
    let source3 = input[3 * count + 3 until 4 * count + 3]
    defilterPaethSpan(source0, previous, first, 0, 3 * pixelBytes, pixelBytes)
    defilterPaethSpan(source1, first, second, 0, 2 * pixelBytes, pixelBytes)
    defilterPaethSpan(source2, second, third, 0, pixelBytes, pixelBytes)

    var left   = packPaethPixels(startingPaethPixel(first, 2, pixelBytes), startingPaethPixel(second, 1, pixelBytes), startingPaethPixel(third, 0, pixelBytes), 0)
    var upLeft = packPaethPixels(startingPaethPixel(previous, 2, pixelBytes), startingPaethPixel(first, 1, pixelBytes), startingPaethPixel(second, 0, pixelBytes), 0)
    var offset = 3 * pixelBytes
    while offset + 4 <= count
    {
        let at1   = offset - pixelBytes
        let at2   = at1 - pixelBytes
        let at3   = at2 - pixelBytes
        let above = align(splat(Slice.loadAt!{u32}(previous, offset)), left, 12)
        let delta = packPaethPixels(Slice.loadAt!{u32}(source0, offset),
                                    Slice.loadAt!{u32}(source1, at1),
                                    Slice.loadAt!{u32}(source2, at2),
                                    Slice.loadAt!{u32}(source3, at3))
        let predictor = paethPredictBytes(cast #bit(U8x16, left), cast #bit(U8x16, above), cast #bit(U8x16, upLeft))
        left   = cast #bit(U32x4, (cast #bit(U8x16, delta) + predictor))
        upLeft = above
        Slice.storeAt(first, offset, left[0])
        Slice.storeAt(second, at1, left[1])
        Slice.storeAt(third, at2, left[2])
        Slice.storeAt(fourth, at3, left[3])
        offset += pixelBytes
    }

    defilterPaethSpan(source0, previous, first, offset, count, pixelBytes)
    defilterPaethSpan(source1, first, second, offset - pixelBytes, count, pixelBytes)
    defilterPaethSpan(source2, second, third, offset - 2 * pixelBytes, count, pixelBytes)
    defilterPaethSpan(source3, third, fourth, offset - 3 * pixelBytes, count, pixelBytes)
}

func scatterAdam7Row!{PIXEL_BYTES: u64}(source: [..] const u8, target: [..] u8, width: u32, targetStep: u64)
{
    for pixel in cast(u64, width)
    {
        let input  = source[pixel * PIXEL_BYTES until pixel * PIXEL_BYTES + PIXEL_BYTES]
        let output = target[pixel * targetStep until pixel * targetStep + PIXEL_BYTES]
        #static if PIXEL_BYTES == 1
        {
            output[0] = input[0]
        }
        else if PIXEL_BYTES == 3
        {
            Slice.storeAt(output, 0, Slice.loadAt!{u16}(input, 0))
            output[2] = input[2]
        }
        else
        {
            Slice.copy(output, input)
        }
    }
}

// Restores packed scanlines whose leading byte selects the PNG row predictor.
//
// The caller provides disjoint input and output slices. The input contains one
// filter byte and `rowBytes` bytes per row. `pixelBytes` is the byte distance to
// the left sample, one for packed samples below eight bits. Returns false when
// the dimensions, slice lengths, or a filter byte are invalid. Rows preceding an
// invalid filter may already have been restored.
public func restorePredictorRows(input: [..] const u8, output: [..] u8, rowBytes, pixelBytes: u64)->bool
{
    if not rowBytes or rowBytes > Swag.S64.Max or not pixelBytes or pixelBytes > rowBytes
    {
        return false
    }

    let encodedRow = rowBytes + 1
    let count      = input.count / encodedRow
    if input.count % encodedRow or output.count != count * rowBytes
    {
        return false
    }

    if not count
    {
        return true
    }

    return defilterRowsInto(input, output, {0, cast(s64, rowBytes)}, count, rowBytes, pixelBytes)
}

// Where the rows of a picture go in a buffer. The step is negative when the first row is the last one of the buffer.
struct RowPlace
{
    first: u64
    step:  s64
}

impl RowPlace
{
    // Returns the offset of a row.
    #[Swag.Inline]
    mtd const at(row: u64)->u64 => cast(u64, cast(s64, .first) + cast(s64, row) * .step)
}

// Restores the rows of `input` at their places in `output`.
//
// `previous` is the row above the first one, which has only zeros when it is empty.
private func defilterRowsInto(input: [..] const u8, output: [..] u8, place: RowPlace, height, rowBytes, filterOffset: u64, previous: [..] const u8 = [])->bool
{
    // The first row of a picture has only zeros above it.
    if not previous.count
    {
        var zeros: Array!{u8}
        zeros.resize(rowBytes)
        return defilterRowsInto(input, output, place, height, rowBytes, filterOffset, zeros.toSlice())
    }

    var up        = previous[until rowBytes]
    let stride    = rowBytes + 1
    let pairPaeth = rowBytes >= 16 and filterOffset <= 4
    var row       = 0_u64
    while row < height
    {
        let at     = row * stride
        let filter = input[at]
        let source = input[at + 1 until at + stride]
        let first  = place.at(row)
        let target = output[first until first + rowBytes]

        // With zero residuals, the first pixel equals Up, and each
        // following pixel has Left equal to UpLeft, so Paeth selects Up.
        let copyPaeth = filter == 4 and isZeroScanline(source)
        if filter == 4 and not copyPaeth and pairPaeth and row + 1 < height and input[at + stride] == 4
        {
            let secondPlace = place.at(row + 1)
            let second      = output[secondPlace until secondPlace + rowBytes]
            let zero        = Math.Simd.splat(0_u8)

            // Keep zero rows on the cheaper copy path when a batch starts
            // with no residuals in any of its following rows.
            if rowBytes >= 24 and
               row + 3 < height and
               input[at + 2 * stride] == 4 and
               input[at + 3 * stride] == 4 and
               Math.Simd.anyTrue(Slice.loadAt!{Math.Simd.U8x16}(input, at + stride + 1) != zero) and
               Math.Simd.anyTrue(Slice.loadAt!{Math.Simd.U8x16}(input, at + 2 * stride + 1) != zero) and
               Math.Simd.anyTrue(Slice.loadAt!{Math.Simd.U8x16}(input, at + 3 * stride + 1) != zero)
            {
                let thirdPlace  = place.at(row + 2)
                let fourthPlace = place.at(row + 3)
                let third       = output[thirdPlace until thirdPlace + rowBytes]
                let fourth      = output[fourthPlace until fourthPlace + rowBytes]
                defilterPaethFourRows(input[at + 1 until at + 4 * stride], up, target, second, third, fourth, filterOffset)
                up  = fourth
                row += 4
                continue
            }

            defilterPaethPair(source, input[at + stride + 1 until at + 2 * stride], up, target, second, filterOffset)
            up  = second
            row += 2
            continue
        }

        switch filter
        {
        case 0:
            Slice.copy(target, source)

        case 1:
            PackedPixel.restoreHorizontalDeltas(source, target, filterOffset)

        case 2:
            defilterUpRow(source, up, target)

        case 3:
            defilterAverageRow(source, up, target, filterOffset)

        case 4:
            if copyPaeth
            {
                Slice.copy(target, up)
            }
            else
            {
                defilterPaethRow(source, up, target, filterOffset)
            }

        default:
            return false
        }

        up  = target
        row += 1
    }

    return true
}

internal func defilterPackedPng(input: [..] const u8, output: [..] u8, layout: PackedPngRows, height: u32) fail
{
    // The predictors refer to the prior pixel, rounded up to a whole byte.
    let pixelBytes = (cast(u64, layout.pixelBits) + 7) / 8
    if not layout.adam7Height
    {
        let stride = cast(u64, layout.stride)
        let first = stride * (height - 1)
        if not defilterRowsInto(input, output, {first, -cast(s64, stride)}, height, stride, pixelBytes)
        {
            fail InvalidFormatError{"invalid PNG row filter"}
        }
        return
    }

    // Each pass has its own preceding-row predictor. Keep its filtered
    // samples contiguous and let the shader gather the final output words.
    var inputAt: u64
    for pass in 7_u32
    {
        let dimensions = adam7PackedDimensions(layout.width, layout.adam7Height, pass)
        if not dimensions.width or not dimensions.height
        {
            continue
        }

        let stride = pngPackedRowBytes(dimensions.width, layout.pixelBits)
        let inputEnd = inputAt + (stride + 1) * dimensions.height
        let first = layout.passOffsets[pass]
        let target = output[first until cast(u64, first) + stride * dimensions.height]
        if not defilterRowsInto(input[inputAt until inputEnd], target, {0, cast(s64, stride)}, dimensions.height, stride, pixelBytes)
        {
            fail InvalidFormatError{"invalid PNG row filter"}
        }
        inputAt = inputEnd
    }
}

impl Decoder
{
    // Expands packed rows in place: each one is at the end of the place of its samples.
    mtd expand8(width, height: u32, output: [..] u8, place: RowPlace)
    {
        let rowStrideOut = cast(u64, .inChannels) * width
        let srcOffset    = rowStrideOut - .getStrideIn(width)
        let isPalette    = .paletteCount != 0
        for y in cast(u64, height)
        {
            let start = place.at(y)
            let row   = output[start until start + rowStrideOut]
            switch .header.bitDepth
            {
            case 1:  expand1Row(row[srcOffset to], row, isPalette ? 1 : 255)
            case 2:  expand2Row(row[srcOffset to], row, isPalette ? 1 : 85)
            case 4:  expand4Row(row[srcOffset to], row, isPalette ? 1 : 17)
            default: break
            }
        }
    }

    mtd getStrideIn(width: u32)->u64
    {
        if .header.bitDepth < 8
        {
            return cast(u64, ((.inChannels * width * .header.bitDepth) + 7)) / 8
        }

        return cast(u64, .inChannels) * width * (.header.bitDepth / 8)
    }

    mtd getStrideOut(width: u32)->u64 => cast(u64, .inChannels) * width * (.header.bitDepth == 16 ? 2 : 1)

    mtd defilterRows(input: [..] const u8, output: [..] u8, place: RowPlace, height: u32, rowBytes: u64, previous: [..] const u8 = [])->bool
    {
        // Packed samples still reference the previous byte of the row.
        let pixelBytes = .header.bitDepth < 8 ? 1_u64 : cast(u64, .inChannels) * (.header.bitDepth / 8)
        return defilterRowsInto(input, output, place, height, rowBytes, pixelBytes, previous)
    }

    mtd defilter(input: [..] const u8, output: [..] u8, place: RowPlace, width, height: u32)->bool
    {
        let packedBytes = .getStrideIn(width)
        let offset      = .getStrideOut(width) - packedBytes
        if not .defilterRows(input, output, {place.first + offset, place.step}, height, packedBytes)
        {
            return false
        }

        if .header.bitDepth < 8
        {
            .expand8(width, height, output, place)
        }

        return true
    }

    mtd adam7(pixels: [..] u8)->bool
    {
        // Keep only a small span of rows for strided passes. Save the last
        // packed row before expansion so the next batch has the right predictor.
        const BatchRows = 32_u32
        var batch: Array!{u8}
        var prior: Array!{u8}
        let input      = .dcmpBuf.toSlice()
        var at         = 0_u64
        let rowStride  = .getStrideOut(.header.width)
        let pixelBytes = cast(u64, .inChannels) * (.header.bitDepth == 16 ? 2 : 1)
        for p in 7
        {
            let x = (.header.width - Adam7OrigX[p] + Adam7SpacingX[p] - 1) / Adam7SpacingX[p]
            let y = (.header.height - Adam7OrigY[p] + Adam7SpacingY[p] - 1) / Adam7SpacingY[p]
            if x <= 0 or y <= 0
            {
                continue
            }

            let passWidth  = cast(u32, x)
            let passHeight = cast(u32, y)
            let rowBytes   = cast(u64, passWidth) * pixelBytes
            if Adam7SpacingX[p] == 1
            {
                // The last pass owns whole rows and can reconstruct them in place.
                let firstRow = cast(u64, (.header.height - Adam7OrigY[p] - 1)) * rowStride
                let rowStep  = -cast(s64, rowStride) * Adam7SpacingY[p]
                return .defilter(input[at to], pixels, {firstRow, rowStep}, passWidth, passHeight)
            }

            let packedBytes = .getStrideIn(passWidth)
            let frontBytes  = rowBytes - packedBytes
            let targetStep  = cast(u64, Adam7SpacingX[p]) * pixelBytes
            let targetStart = cast(u64, Adam7OrigX[p]) * pixelBytes
            batch.resize(rowBytes * Math.min(BatchRows, passHeight))
            prior.resize(packedBytes)
            var first = 0_u32
            while first < passHeight
            {
                let count  = Math.min(BatchRows, passHeight - first)
                let rows   = batch.toSlice()
                let source = input[at until at + (packedBytes + 1) * count]
                if not .defilterRows(source, rows, {frontBytes, cast(s64, rowBytes)}, count, packedBytes, first ? prior.toSlice() : [])
                {
                    return false
                }

                if first + count < passHeight
                {
                    let last = (count - 1) * rowBytes + frontBytes
                    Slice.copy(prior.toSlice(), rows[last until last + packedBytes])
                }

                if .header.bitDepth < 8
                {
                    .expand8(passWidth, count, rows, {0, cast(s64, rowBytes)})
                }

                for j in count
                {
                    let row    = rows[j * rowBytes until (j + 1) * rowBytes]
                    let outY   = .header.height - ((first + j) * Adam7SpacingY[p] + Adam7OrigY[p]) - 1
                    let target = pixels[cast(u64, outY) * rowStride + targetStart until (cast(u64, outY) + 1) * rowStride]
                    switch pixelBytes
                    {
                    case 1:  scatterAdam7Row!{1}(row, target, passWidth, targetStep)
                    case 2:  scatterAdam7Row!{2}(row, target, passWidth, targetStep)
                    case 3:  scatterAdam7Row!{3}(row, target, passWidth, targetStep)
                    case 4:  scatterAdam7Row!{4}(row, target, passWidth, targetStep)
                    case 6:  scatterAdam7Row!{6}(row, target, passWidth, targetStep)
                    case 8:  scatterAdam7Row!{8}(row, target, passWidth, targetStep)
                    default: return false
                    }
                }

                at    += (packedBytes + 1) * count
                first += count
            }
        }

        return true
    }

    // Defilters the decompressed rows into `pixels`, which holds the whole image.
    mtd defilterImage(pixels: [..] u8)->bool
    {
        if .header.interlaceMethod == .Adam7
        {
            return .adam7(pixels)
        }

        let rowBytes = .getStrideOut(.header.width)
        let firstRow = rowBytes * (.header.height - 1)
        return .defilter(.dcmpBuf.toSlice(), pixels, {firstRow, -cast(s64, rowBytes)}, .header.width, .header.height)
    }
}
