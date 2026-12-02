//! Format: FITS HCOMPRESS_1 tile packets.
//! Role: Transforms integer samples and writes their signed coefficient planes losslessly.

#global namespace Fits
#global private

using Swag, Core, Core.Errors

internal struct HCompressTileWriter
{
    coefficients, intermediate: Array!{s64}
    maps, signs, packet:        Array!{u8}
}

#[Swag.Inline]
func roundHDetail(value, unit: s64)->s64
{
    return (value + (value >= 0 ? unit / 2 : 0)) & -unit
}

func(Sample, Step: u64, Bias: s64) forwardHLevel(input: const [*] Sample, sourcePitch: u64, output: [*] s64, pitch: u64, size: HSize, unit: s64, shift: u32)
{
    let lowWidth  = (size.width + 1) / 2
    let lowHeight = (size.height + 1) / 2
    for row in lowHeight
    {
        let y      = row * 2
        let hasY   = y + 1 < size.height
        let top    = input + y * sourcePitch
        let bottom = hasY ? top + sourcePitch : top
        let mean   = output + row * pitch
        let detail = mean + lowHeight * pitch
        for column in lowWidth
        {
            let x      = column * 2
            let hasX   = x + 1 < size.width
            let left   = x * Step
            let right  = hasX ? left + Step : left
            let a      = cast(s64, top[left]) + Bias
            let b      = cast(s64, top[right]) + Bias
            let c      = cast(s64, bottom[left]) + Bias
            let d      = cast(s64, bottom[right]) + Bias
            let upper  = a + b
            let lower  = c + d
            let across = b - a
            let cross  = d - c
            mean[column] = roundHCoefficient((upper + lower) >> shift, 2 * unit)
            if hasX
            {
                mean[column + lowWidth] = roundHDetail((across + cross) >> shift, unit)
            }

            if hasY
            {
                detail[column] = roundHDetail((lower - upper) >> shift, unit)
                if hasX
                {
                    detail[column + lowWidth] = (cross - across) >> shift
                }
            }
        }
    }
}

func(Sample, Step: u64, Bias: s64) forwardHTile(codec: *HCompressTileWriter, input: const [*] Sample, coefficients: [*] s64, width, height: u64)
{
    forwardHLevel!{Sample, Step, Bias}(input, width * Step, coefficients, width, {width, height}, 2, 0)
    var size = HSize{(width + 1) / 2, (height + 1) / 2}
    codec.intermediate.reserve(size.width * size.height)
    let stage = codec.intermediate.storage()
    var unit  = 4_s64
    while size.width > 1 or size.height > 1
    {
        forwardHLevel!{s64, 1, 0}(coefficients, width, stage, size.width, size, unit, 1)
        for row in size.height
        {
            Memory.copy(coefficients + row * width, stage + row * size.width, size.width * 8)
        }

        size.width  = (size.width + 1) / 2
        size.height = (size.height + 1) / 2
        unit        *= 2
    }
}

func buildHMapPairs()->[256] u32
{
    var result: #returntype
    for top in 16_u32
    {
        for bottom in 16_u32
        {
            let first  = ((top & 1) << 3) | ((top & 2) << 1) | ((bottom & 1) << 1) | ((bottom & 2) >> 1)
            let second = ((top & 4) << 1) | ((top & 8) >> 1) | ((bottom & 4) >> 1) | ((bottom & 8) >> 3)
            let cost   = cast(u32, first ? HLengths[first] : 0_u8) + cast(u32, second ? HLengths[second] : 0_u8)
            result[top + bottom * 16] = first | (second << 8) | (cost << 16)
        }
    }

    return result
}

const HMapPairs = #run buildHMapPairs()

// A nibble places its high bit at the upper left and its low bit at the lower right.
func(Sample) makeHTreeMap(output: [*] u8, input: const [*] Sample, size: HSize, stride: u64, bit: u32)->u64
{
    using Math.Simd
    let mapWidth  = (size.width + 1) / 2
    let mapHeight = (size.height + 1) / 2
    var huffmanBits: u64
    for y in mapHeight
    {
        let top    = input + y * 2 * stride
        let hasY   = y * 2 + 1 < size.height
        let bottom = top + stride
        let row    = output + y * mapWidth
        var x: u64
        #static if Sample == u32
        {
            if hasY
            {
                let shift = 31 - bit
                while size.width - x * 2 >= 4
                {
                    let upper = bitmask(load(top + x * 2) << shift)
                    let lower = bitmask(load(bottom + x * 2) << shift)
                    let pair  = HMapPairs[upper | (lower << 4)]
                    cast([*] u16, row + x)[0] = Math.nativeToLittleEndian(cast #wrap(u16, pair))
                    huffmanBits += pair >> 16
                    x += 2
                }
            }
        }

        for columnIndex in x until mapWidth
        {
            let column = columnIndex * 2
            let hasX   = column + 1 < size.width
            #static if Sample == u8
            {
                var flags = cast(u8, top[column] != 0) << 3
                if hasX
                {
                    flags |= cast(u8, top[column + 1] != 0) << 2
                }

                if hasY
                {
                    flags |= cast(u8, bottom[column] != 0) << 1
                    if hasX
                    {
                        flags |= cast(u8, bottom[column + 1] != 0)
                    }
                }
            }
            else
            {
                var flags = cast(u8, (top[column] >> bit) & 1) << 3
                if hasX
                {
                    flags |= cast(u8, (top[column + 1] >> bit) & 1) << 2
                }

                if hasY
                {
                    flags |= cast(u8, (bottom[column] >> bit) & 1) << 1
                    if hasX
                    {
                        flags |= cast(u8, (bottom[column + 1] >> bit) & 1)
                    }
                }
            }

            row[columnIndex] = flags
            if flags
            {
                huffmanBits += HLengths[flags]
            }
        }
    }

    return huffmanBits
}

func writeHDirect(writer: *TileBitWriter, symbols: const [*] u8, count: u64)
{
    using Math.Simd
    var index: u64
    if not BIG_ENDIAN
    {
        const PickEven: U8x16 = [0, 2, 4, 6, 8, 10, 12, 14, 128, 128, 128, 128, 128, 128, 128, 128]
        while count - index >= 16
        {
            let pairs  = cast #bit(U16x8, load(symbols + index))
            let bytes  = ((pairs & 15_u16) << 4) | (pairs >> 8)
            let packed = cast #bit(U32x4, shuffle(cast #bit(U8x16, bytes), PickEven))
            writer.write(32, Math.bigEndianToNative(packed[0]))
            writer.write(32, Math.bigEndianToNative(packed[1]))
            index += 16
        }
    }

    for tail in index until count
    {
        writer.write(4, symbols[tail])
    }
}

func writeHPlanes(codec: *HCompressTileWriter, writer: *TileBitWriter, input: const [*] u32, size: HSize, stride: u64, depth: u32)
{
    if not depth
    {
        return
    }

    var ladder:  [32] HSize
    var offsets: [32] u64
    let levels = hLevels(ladder.buffer, (size.width + 1) / 2, (size.height + 1) / 2)
    var cells:   u64
    for level in levels
    {
        offsets[level] = cells
        cells += ladder[level].width * ladder[level].height
    }

    codec.maps.reserve(cells)
    let maps       = codec.maps.storage()
    let leaves     = ladder[0].width * ladder[0].height
    let directBits = leaves * 4
    for var remaining = depth; remaining > 0; remaining -= 1
    {
        var treeBits = makeHTreeMap(maps, input, size, stride, remaining - 1)
        for level in 1 until levels
        {
            if treeBits >= directBits
            {
                break
            }

            let sizeAt = ladder[level - 1]
            treeBits += makeHTreeMap(maps + offsets[level], maps + offsets[level - 1], sizeAt, sizeAt.width, 0)
        }

        if treeBits == 0
        {
            treeBits = HLengths[0]
        }

        if treeBits >= directBits
        {
            writer.write(4, 0)
            writeHDirect(writer, maps, leaves)

            continue
        }

        writer.write(4, 15)
        for var stage = levels; stage > 0; stage -= 1
        {
            let level = stage - 1
            let data  = maps + offsets[level]
            let count = ladder[level].width * ladder[level].height
            for var index = count; index > 0; index -= 1
            {
                let code = data[index - 1]
                if code or stage == levels
                {
                    writer.write(HLengths[code], HCodes[code])
                }
            }
        }
    }
}

func hPlaneBitBudget(size: HSize, depth: u32)->u64
{
    return cast(u64, depth) * (4 + ((size.width + 1) / 2) * ((size.height + 1) / 2) * 4)
}

internal func encodeHCompress(codec: *HCompressTileWriter, input: const [*] u8, width, height, planes, bytes: u64)->const [..] u8 fail
{
    const HeaderSize = 25
    let count = width * height
    codec.coefficients.reserve(count)
    let coefficients = codec.coefficients.storage()
    if bytes == 1
    {
        if planes == 1
        {
            forwardHTile!{u8, 1, 0}(codec, input, coefficients, width, height)
        }
        else
        {
            forwardHTile!{u8, 3, 0}(codec, input, coefficients, width, height)
        }
    }
    else
    {
        let words = cast(const [*] u16, input)
        if planes == 1
        {
            forwardHTile!{u16, 1, -32768}(codec, words, coefficients, width, height)
        }
        else
        {
            forwardHTile!{u16, 3, -32768}(codec, words, coefficients, width, height)
        }
    }

    let dc = coefficients[0]
    if dc < S32.Min or dc > S32.Max
    {
        fail UnsupportedFormatError{"FITS HCOMPRESS DC exceeds the integer wire range"}
    }

    coefficients[0] = 0
    codec.signs.reserve((count + 7) / 8)
    let signStart = codec.signs.storage()
    var signs     = TileBitWriter{signStart}
    let lowWidth  = (width + 1) / 2
    let lowHeight = (height + 1) / 2

    // After collecting signs the coefficient plane needs only unsigned 32-bit words.
    let magnitudes = cast([*] u32, coefficients)
    var maxima: [3] s64
    for y in height
    {
        let row  = coefficients + y * width
        let half = cast(u32, y >= lowHeight)
        for x in width
        {
            let sample    = row[x]
            let magnitude = Math.abs(sample)
            magnitudes[y * width + x] = cast #wrap(u32, magnitude)
            if sample
            {
                signs.write(1, cast(u32, sample < 0))
                let group = half + cast(u32, x >= lowWidth)
                maxima[group] = Math.max(maxima[group], magnitude)
            }
        }
    }

    signs.finish()
    let signBytes = cast(u64, signs.next - signStart)
    var depths: [3] u32
    for group in 3
    {
        if maxima[group] > S32.Max
        {
            fail UnsupportedFormatError{"FITS HCOMPRESS coefficient exceeds the integer wire range"}
        }

        depths[group] = 32 - Math.leadingZeros(cast(u32, maxima[group]))
    }

    let ll      = HSize{lowWidth, lowHeight}
    let hl      = HSize{width - lowWidth, lowHeight}
    let lh      = HSize{lowWidth, height - lowHeight}
    let hh      = HSize{hl.width, lh.height}
    let maxBits = hPlaneBitBudget(ll, depths[0]) + hPlaneBitBudget(hl, depths[1]) +
                  hPlaneBitBudget(lh, depths[1]) + hPlaneBitBudget(hh, depths[2]) + 4
    codec.packet.reserve(HeaderSize + (maxBits + 7) / 8 + signBytes)
    let raw = codec.packet.storage()
    raw[0] = 0xDD
    raw[1] = 0x99
    let header = cast([*] u32, raw + 2)
    header[0] = Math.nativeToBigEndian(cast(u32, height))
    header[1] = Math.nativeToBigEndian(cast(u32, width))
    header[2] = 0
    cast([*] u64, raw + 14)[0] = Math.nativeToBigEndian(cast #bit(u64, dc))
    for group in 3
    {
        raw[22 + group] = cast(u8, depths[group])
    }

    var writer = TileBitWriter{raw + HeaderSize}
    let lower  = magnitudes + lowHeight * width
    writeHPlanes(codec, &writer, magnitudes, ll, width, depths[0])
    writeHPlanes(codec, &writer, magnitudes + lowWidth, hl, width, depths[1])
    writeHPlanes(codec, &writer, lower, lh, width, depths[1])
    writeHPlanes(codec, &writer, lower + lowWidth, hh, width, depths[2])
    writer.write(4, 0)
    writer.finish()
    Memory.copy(writer.next, signStart, signBytes)
    codec.packet.count = cast(u64, writer.next - raw) + signBytes
    return codec.packet.toSlice()
}
