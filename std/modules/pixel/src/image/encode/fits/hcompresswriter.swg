//! Format: FITS HCOMPRESS_1 tile packets.
//! Role: Transforms integer samples and writes their signed coefficient planes losslessly.

#global #[Swag.StrictSafety]
#global namespace Fits
#global private

using Swag, Core, Core.Errors

internal struct HCompressTileWriter
{
    wide, wideStage:     Array!{s64}     // Coefficients of 64 bits.
    narrow, narrowStage: Array!{s32}     // Coefficients of 32 bits, then the magnitudes of all.
    maps, signs, packet: Array!{u8}
}

#[Swag.Inline]
func roundHDetail!{T}(value, unit: T)->T
{
    return (value + (value >= 0 ? unit / 2 : 0)) & -unit
}

#[Swag.Inline]
func roundHInitialDetail(values: Math.Simd.S32x4)->Math.Simd.S32x4
{
    using Math.Simd
    let positive = cast #bit(S32x4, values >= splat(0_s32))
    return (values + (positive & 1_s32)) & -2_s32
}

// Transforms the blocks of two rows of 16-bit samples, given by their bytes. Returns the number of blocks done.
//
// `mean` and `detail` are two rows of coefficients, whose second half starts at `lowWidth`.
func forwardHWordBlocks(top, bottom: [..] const u8, mean, detail: [..] s32, blocks, lowWidth: u64)->u64
{
    using Math.Simd
    const Even: U8x16 = [0, 1, 128, 128, 4, 5, 128, 128, 8, 9, 128, 128, 12, 13, 128, 128]
    const Odd:  U8x16 = [2, 3, 128, 128, 6, 7, 128, 128, 10, 11, 128, 128, 14, 15, 128, 128]
    var column: u64
    while blocks - column >= 4
    {
        let upper     = Slice.loadAt!{U8x16}(top, column * 4)
        let lower     = Slice.loadAt!{U8x16}(bottom, column * 4)
        let a         = cast #bit(S32x4, shuffle(upper, Even))
        let b         = cast #bit(S32x4, shuffle(upper, Odd))
        let c         = cast #bit(S32x4, shuffle(lower, Even))
        let d         = cast #bit(S32x4, shuffle(lower, Odd))
        let topSum    = a + b
        let bottomSum = c + d
        let across    = b - a
        let cross     = d - c

        // BZERO changes the sum of four samples and cancels in each difference.
        let total    = topSum + bottomSum - 131072_s32
        let negative = cast #bit(S32x4, total < splat(0_s32))
        Slice.storeAt(mean, column, (total + 2_s32 - (negative & 1_s32)) & -4_s32)
        Slice.storeAt(mean, column + lowWidth, roundHInitialDetail(across + cross))
        Slice.storeAt(detail, column, roundHInitialDetail(bottomSum - topSum))
        Slice.storeAt(detail, column + lowWidth, cross - across)
        column += 4
    }

    return column
}

// Transforms a level. `input` holds the bytes of the samples, whose rows are `sourcePitch` bytes apart.
func forwardHLevel!{Coefficient, Sample, Step: u64, Bias: s64}(input: [..] const u8, sourcePitch: u64, output: [..] Coefficient, pitch: u64, size: HSize, unit: s64, shift: u32)
{
    const SampleBytes = #sizeof(Sample)
    const StepBytes   = Step * SampleBytes
    let rounding   = cast(Coefficient, unit)
    let bias       = cast(Coefficient, Bias)
    let fullWidth  = size.width / 2
    let fullHeight = size.height / 2
    let lowWidth   = size.width - fullWidth
    let lowHeight  = size.height - fullHeight
    let rowBytes   = (size.width - 1) * StepBytes + SampleBytes
    for row in fullHeight
    {
        let top    = input[row * 2 * sourcePitch until row * 2 * sourcePitch + rowBytes]
        let bottom = input[(row * 2 + 1) * sourcePitch until (row * 2 + 1) * sourcePitch + rowBytes]
        let mean   = output[row * pitch until row * pitch + size.width]
        let detail = output[(row + lowHeight) * pitch until (row + lowHeight) * pitch + size.width]
        var first: u64
        #static if Coefficient == s32 and Sample == u16 and Step == 1 and Bias == -32768 and not BIG_ENDIAN
        {
            first = forwardHWordBlocks(top, bottom, mean, detail, fullWidth, lowWidth)
        }

        for column in first until fullWidth
        {
            let x      = column * 2 * StepBytes
            let above  = top[x until x + StepBytes + SampleBytes]
            let below  = bottom[x until x + StepBytes + SampleBytes]
            let a      = cast(Coefficient, Slice.loadAt!{Sample}(above, 0)) + bias
            let b      = cast(Coefficient, Slice.loadAt!{Sample}(above, StepBytes)) + bias
            let c      = cast(Coefficient, Slice.loadAt!{Sample}(below, 0)) + bias
            let d      = cast(Coefficient, Slice.loadAt!{Sample}(below, StepBytes)) + bias
            let upper  = a + b
            let lower  = c + d
            let across = b - a
            let cross  = d - c
            mean[column]              = roundHCoefficient((upper + lower) >> shift, 2 * rounding)
            mean[column + lowWidth]   = roundHDetail((across + cross) >> shift, rounding)
            detail[column]            = roundHDetail((lower - upper) >> shift, rounding)
            detail[column + lowWidth] = (cross - across) >> shift
        }

        if size.width & 1
        {
            let x     = fullWidth * 2 * StepBytes
            let above = cast(Coefficient, Slice.loadAt!{Sample}(top, x)) + bias
            let below = cast(Coefficient, Slice.loadAt!{Sample}(bottom, x)) + bias
            mean[fullWidth]   = roundHCoefficient(((above + below) * 2) >> shift, 2 * rounding)
            detail[fullWidth] = roundHDetail(((below - above) * 2) >> shift, rounding)
        }
    }

    if size.height & 1
    {
        let start  = (size.height - 1) * sourcePitch
        let bottom = input[start until start + rowBytes]
        let final  = output[fullHeight * pitch until fullHeight * pitch + size.width]
        for column in fullWidth
        {
            let x     = column * 2 * StepBytes
            let left  = cast(Coefficient, Slice.loadAt!{Sample}(bottom, x)) + bias
            let right = cast(Coefficient, Slice.loadAt!{Sample}(bottom, x + StepBytes)) + bias
            final[column] = roundHCoefficient(((left + right) * 2) >> shift, 2 * rounding)
            final[column + lowWidth] = roundHDetail(((right - left) * 2) >> shift, rounding)
        }

        if size.width & 1
        {
            let edge = cast(Coefficient, Slice.loadAt!{Sample}(bottom, fullWidth * 2 * StepBytes)) + bias
            final[fullWidth] = roundHCoefficient((edge * 4) >> shift, 2 * rounding)
        }
    }
}

// Transforms a whole tile. `stage` has room for the coefficients of its second level.
func forwardHTile!{Coefficient, Sample, Step: u64, Bias: s64}(input: [..] const u8, coefficients, stage: [..] Coefficient, width, height: u64)
{
    forwardHLevel!{Coefficient, Sample, Step, Bias}(input, width * Step * #sizeof(Sample), coefficients, width, {width, height}, 2, 0)
    var size = HSize{(width + 1) / 2, (height + 1) / 2}
    var unit = 4_s64
    while size.width > 1 or size.height > 1
    {
        forwardHLevel!{Coefficient, Coefficient, 1, 0}(Slice.asBytes(coefficients), width * #sizeof(Coefficient), stage, size.width, size, unit, 1)
        for row in size.height
        {
            Slice.copy(coefficients[row * width until row * width + size.width], stage[row * size.width until (row + 1) * size.width])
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

#[Swag.Inline]
func putHMapPair(target: [..] u8, at: u64, top, bottom: u32)->u32
{
    let pair = HMapPairs[top | (bottom << 4)]
    Slice.storeAt(target, at, Math.nativeToLittleEndian(cast #wrap(u16, pair)))
    return pair >> 16
}

// A nibble places its high bit at the upper left and its low bit at the lower right.
func makeHTreeMap!{Sample, VectorParents: bool = false}(output: [..] u8, input: [..] const Sample, size: HSize, stride: u64, bit: u32)->u64
{
    using Math.Simd
    let mapWidth  = (size.width + 1) / 2
    let mapHeight = (size.height + 1) / 2
    var huffmanBits: u64
    for y in mapHeight
    {
        let start  = y * 2 * stride
        let hasY   = y * 2 + 1 < size.height
        let top    = input[start until start + size.width]
        let bottom = hasY ? input[start + stride until start + stride + size.width] : top
        let row    = output[y * mapWidth until (y + 1) * mapWidth]
        var x: u64
        if hasY
        {
            #static if Sample == s32
            {
                let shift = 31 - bit
                while size.width - x * 2 >= 4
                {
                    let upper = bitmask(Slice.loadAt!{U32x4}(top, x * 2) << shift)
                    let lower = bitmask(Slice.loadAt!{U32x4}(bottom, x * 2) << shift)
                    huffmanBits += putHMapPair(row, x, upper, lower)
                    x += 2
                }
            }
            else if VectorParents
            {
                let zero = splat(0_u8)
                while size.width - x * 2 >= 16
                {
                    let upper = bitmask(Slice.loadAt!{U8x16}(top, x * 2) != zero)
                    let lower = bitmask(Slice.loadAt!{U8x16}(bottom, x * 2) != zero)
                    huffmanBits += putHMapPair(row, x, upper & 15, lower & 15)
                    huffmanBits += putHMapPair(row, x + 2, (upper >> 4) & 15, (lower >> 4) & 15)
                    huffmanBits += putHMapPair(row, x + 4, (upper >> 8) & 15, (lower >> 8) & 15)
                    huffmanBits += putHMapPair(row, x + 6, upper >> 12, lower >> 12)
                    x += 8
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

func writeHDirect(writer: *TileBitWriter, symbols: [..] const u8)
{
    using Math.Simd
    let count = symbols.count
    var index: u64
    if not BIG_ENDIAN
    {
        const PickEven: U8x16 = [0, 2, 4, 6, 8, 10, 12, 14, 128, 128, 128, 128, 128, 128, 128, 128]
        while count - index >= 16
        {
            let pairs  = cast #bit(U16x8, Slice.loadAt!{U8x16}(symbols, index))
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

func buildHCodePairs()->[256] u32
{
    var result: #returntype
    for left in 16_u32
    {
        let leftLength = left ? HLengths[left] : 0_u8
        let leftCode   = left ? HCodes[left] : 0_u8
        for right in 16_u32
        {
            let rightLength = right ? HLengths[right] : 0_u8
            let rightCode   = right ? HCodes[right] : 0_u8
            let length      = cast(u32, leftLength + rightLength)
            result[left | (right << 4)] = (cast(u32, rightCode) << leftLength) | leftCode | (length << 16)
        }
    }

    return result
}

const HCodePairs = #run buildHCodePairs()

func emitHMap(writer: *TileBitWriter, data: [..] const u8)
{
    var index = data.count
    while index >= 2
    {
        let pair = HCodePairs[cast(u32, data[index - 2]) | (cast(u32, data[index - 1]) << 4)]
        if pair
        {
            writer.write(pair >> 16, pair & 0xFFFF)
        }

        index -= 2
    }

    if index and data[0]
    {
        let code = data[0]
        writer.write(HLengths[code], HCodes[code])
    }
}

func writeHPlanes(codec: *HCompressTileWriter, writer: *TileBitWriter, input: [..] const s32, size: HSize, stride: u64, depth: u32)
    where ends codec.maps
{
    if not depth
    {
        return
    }

    var ladder:  [32] HSize
    var offsets: [32] u64
    let levels = hLevels(ladder, (size.width + 1) / 2, (size.height + 1) / 2)
    var cells:   u64
    for level in levels
    {
        offsets[level] = cells
        cells += ladder[level].width * ladder[level].height
    }

    codec.maps.resizeUninitialized(cells)
    let maps       = codec.maps.toSlice()
    let leaves     = ladder[0].width * ladder[0].height
    let directBits = leaves * 4
    for var remaining = depth; remaining > 0; remaining -= 1
    {
        var treeBits = makeHTreeMap(maps, input, size, stride, remaining - 1)
        if not treeBits and directBits > HLengths[0]
        {
            writer.write(4, 15)
            writer.write(HLengths[0], HCodes[0])
            continue
        }

        for level in 1 until levels
        {
            if treeBits >= directBits
            {
                break
            }

            let sizeAt   = ladder[level - 1]
            let parent   = maps[offsets[level] until offsets[level] + ladder[level].width * ladder[level].height]
            let children = maps[offsets[level - 1] until offsets[level]]
            if stride >= 512
            {
                treeBits += makeHTreeMap!{u8, true}(parent, children, sizeAt, sizeAt.width, 0)
            }
            else
            {
                treeBits += makeHTreeMap(parent, children, sizeAt, sizeAt.width, 0)
            }
        }

        if treeBits == 0
        {
            treeBits = HLengths[0]
        }

        if treeBits >= directBits
        {
            writer.write(4, 0)
            writeHDirect(writer, maps[until leaves])

            continue
        }

        writer.write(4, 15)
        let root = maps[offsets[levels - 1]]
        writer.write(HLengths[root], HCodes[root])
        for var stage = levels - 1; stage > 0; stage -= 1
        {
            let level = stage - 1
            let count = ladder[level].width * ladder[level].height
            let data  = maps[offsets[level] until offsets[level] + count]
            if count >= 64
            {
                emitHMap(writer, data)
                continue
            }

            for var index = count; index > 0; index -= 1
            {
                let code = data[index - 1]
                if code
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

func buildHSignPacks()->[256] u8
{
    var result: #returntype
    for active in 16_u32
    {
        let count = cast(u8, Swag.countOnes(active))
        for neg in 16_u32
        {
            var bits: u8
            for lane in 4
            {
                if (active >> lane) & 1
                {
                    bits = (bits << 1) | cast(u8, (neg >> lane) & 1)
                }
            }

            result[active | (neg << 4)] = bits | (count << 4)
        }
    }

    return result
}

// The mask selects nonzero lanes, whose sign bits enter the stream in sample order.
const HSignPacks = #run buildHSignPacks()

func collectHWordSigns(signs: *TileBitWriter, words: [..] s32)->s32
{
    using Math.Simd
    let count   = words.count
    let zero    = splat(0_s32)
    var largest = zero
    var index: u64
    while count - index >= 4
    {
        let values = Slice.loadAt!{S32x4}(words, index)
        let active = bitmask(values != zero)
        let neg    = bitmask(cast #bit(U32x4, values))
        let packed = HSignPacks[active | (neg << 4)]
        let amps   = Math.abs(values)
        Slice.storeAt(words, index, amps)
        largest = Swag.max(largest, amps)
        signs.write(packed >> 4, packed & 15)
        index += 4
    }

    var result = maximum(largest)
    for tail in index until count
    {
        let value = words[tail]
        let amp   = Math.abs(value)
        words[tail] = amp
        if value
        {
            signs.write(1, cast(u32, value < 0))
            result = Math.max(result, amp)
        }
    }

    return result
}

const HPacketHeader = 25_u64

func writeHHeader(raw: [..] u8, width, height: u64, dc: s64, depths: [3] u32)
{
    raw[0] = 0xDD
    raw[1] = 0x99
    Math.writeBigEndian(raw, 2, cast(u32, height))
    Math.writeBigEndian(raw, 6, cast(u32, width))
    Math.writeBigEndian(raw, 10, 0_u32)
    Math.writeBigEndian(raw, 14, dc)
    for group in 3
    {
        raw[22 + group] = cast(u8, depths[group])
    }
}

// Tells whether all the samples whose bytes are `input` are the same.
func hGrayIsConstant!{Sample}(input: [..] const u8)->bool
{
    using Math.Simd
    let count = input.count / #sizeof(Sample)
    let value = Slice.loadAt!{Sample}(input, 0)
    if Slice.loadAt!{Sample}(input, (count - 1) * #sizeof(Sample)) != value
    {
        return false
    }

    let same = cast #bit(U8x16, splat(value))
    var at: u64
    while input.count - at >= 16
    {
        if not allTrue(Slice.loadAt!{U8x16}(input, at) == same)
        {
            return false
        }

        at += 16
    }

    while at < input.count
    {
        if Slice.loadAt!{Sample}(input, at) != value
        {
            return false
        }

        at += #sizeof(Sample)
    }

    return true
}

// Returns the only coefficient of a tile whose samples are all `sample`.
func constantHCoefficient(width, height: u64, sample: s64)->s64 fail
{
    // The H transform mirrors its odd edges, so a constant tile has only a DC coefficient.
    var axis = Math.max(width, height)
    var dc   = 4 * sample
    while axis > 2
    {
        axis = (axis + 1) / 2
        dc   *= 2
    }

    if dc < S32.Min or dc > S32.Max
    {
        fail UnsupportedFormatError{"FITS HCOMPRESS DC exceeds the integer wire range"}
    }

    return dc
}

func encodeHConstant(codec: *HCompressTileWriter, width, height: u64, dc: s64)
    where ends codec.packet
{
    const EmptyDepths: [3] u32 = [0, 0, 0]
    codec.packet.resizeUninitialized(HPacketHeader + 1)
    writeHHeader(codec.packet.toSlice(), width, height, dc, EmptyDepths)
    codec.packet[HPacketHeader] = 0
}

// Transforms the tile whose bytes are `input` with the kernel of its samples.
func forwardHSamples!{Coefficient}(input: [..] const u8, coefficients, stage: [..] Coefficient, width, height, planes, bytes: u64)
{
    if bytes == 1
    {
        if planes == 1
        {
            forwardHTile!{Coefficient, u8, 1, 0}(input, coefficients, stage, width, height)
        }
        else
        {
            forwardHTile!{Coefficient, u8, 3, 0}(input, coefficients, stage, width, height)
        }
    }
    else
    {
        if planes == 1
        {
            forwardHTile!{Coefficient, u16, 1, -32768}(input, coefficients, stage, width, height)
        }
        else
        {
            forwardHTile!{Coefficient, u16, 3, -32768}(input, coefficients, stage, width, height)
        }
    }
}

// Transforms a tile, then leaves the magnitudes of its coefficients in 'codec.narrow' and collects their signs.
//
// `useWide` selects 64-bit coefficients. Returns the first coefficient, which has no magnitude.
func transformHTile(codec: *HCompressTileWriter, signs: *TileBitWriter, input: [..] const u8, width, height, planes, bytes: u64, useWide: bool, maxima: [..] s64)->s64 fail
    where ends codec.narrow
    where ends codec.narrowStage
    where ends codec.wide
    where ends codec.wideStage
{
    let count      = width * height
    let stageCount = ((width + 1) / 2) * ((height + 1) / 2)
    let lowWidth   = (width + 1) / 2
    let lowHeight  = (height + 1) / 2
    codec.narrow.resizeUninitialized(count)
    if not useWide
    {
        codec.narrowStage.resizeUninitialized(stageCount)
        let coefficients = codec.narrow.toSlice()
        forwardHSamples!{s32}(input, coefficients, codec.narrowStage.toSlice(), width, height, planes, bytes)
        let dc = cast(s64, coefficients[0])
        coefficients[0] = 0
        for y in height
        {
            let row  = coefficients[y * width until (y + 1) * width]
            let half = cast(u32, y >= lowHeight)
            maxima[half]     = Math.max(maxima[half], cast(s64, collectHWordSigns(signs, row[until lowWidth])))
            maxima[half + 1] = Math.max(maxima[half + 1], cast(s64, collectHWordSigns(signs, row[lowWidth to])))
        }

        return dc
    }

    codec.wide.resizeUninitialized(count)
    codec.wideStage.resizeUninitialized(stageCount)
    let coefficients = codec.wide.toSlice()
    forwardHSamples!{s64}(input, coefficients, codec.wideStage.toSlice(), width, height, planes, bytes)
    let dc = coefficients[0]
    if dc < S32.Min or dc > S32.Max
    {
        fail UnsupportedFormatError{"FITS HCOMPRESS DC exceeds the integer wire range"}
    }

    coefficients[0] = 0

    // After collecting signs the coefficient plane needs only 32-bit words.
    let magnitudes = codec.narrow.toSlice()
    for y in height
    {
        let row    = coefficients[y * width until (y + 1) * width]
        let output = magnitudes[y * width until (y + 1) * width]
        let half   = cast(u32, y >= lowHeight)
        for x in width
        {
            let sample    = row[x]
            let magnitude = Math.abs(sample)
            output[x] = cast #wrap(s32, magnitude)
            if sample
            {
                signs.write(1, cast(u32, sample < 0))
                let group = half + cast(u32, x >= lowWidth)
                maxima[group] = Math.max(maxima[group], magnitude)
            }
        }
    }

    return dc
}

func encodeHCompressWords(codec: *HCompressTileWriter, input: [..] const u8, width, height, planes, bytes: u64, useWide: bool) fail
    where ends codec.maps
    where ends codec.narrow
    where ends codec.narrowStage
    where ends codec.packet
    where ends codec.signs
    where ends codec.wide
    where ends codec.wideStage
{
    let count     = width * height
    let lowWidth  = (width + 1) / 2
    let lowHeight = (height + 1) / 2
    codec.signs.resizeUninitialized((count + 7) / 8)
    var signs = TileBitWriter{codec.signs.toSlice()}
    var maxima: [3] s64
    let dc    = try transformHTile(codec, ref signs, input, width, height, planes, bytes, useWide, maxima)
    signs.finish()
    let signBytes = signs.offset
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
    let packetBytes = HPacketHeader + (maxBits + 7) / 8 + signBytes
    codec.packet.resizeUninitialized(packetBytes)
    let packet = codec.packet.toSlice()
    writeHHeader(packet, width, height, dc, depths)
    var writer     = TileBitWriter{packet[HPacketHeader to]}
    let magnitudes = codec.narrow.toSlice()
    let lower      = magnitudes[lowHeight * width to]
    writeHPlanes(codec, ref writer, magnitudes, ll, width, depths[0])
    writeHPlanes(codec, ref writer, magnitudes[lowWidth to], hl, width, depths[1])
    writeHPlanes(codec, ref writer, lower, lh, width, depths[1])
    writeHPlanes(codec, ref writer, lower[lowWidth to], hh, width, depths[2])
    writer.write(4, 0)
    writer.finish()
    let used = HPacketHeader + writer.offset
    Slice.copy(packet[used until used + signBytes], codec.signs.toSlice()[until signBytes])
    codec.packet.truncate(used + signBytes)
}

// Encodes a tile in 'codec.packet'. `input` holds the bytes of its rows, from the first sample of the plane that it writes.
internal func encodeHCompress(codec: *HCompressTileWriter, input: [..] const u8, width, height, planes, bytes: u64) fail
    where ends codec.maps
    where ends codec.narrow
    where ends codec.narrowStage
    where ends codec.packet
    where ends codec.signs
    where ends codec.wide
    where ends codec.wideStage
{
    let count = width * height
    if planes == 1 and count >= 4096
    {
        let samples = input[until count * bytes]
        if bytes == 1
        {
            if hGrayIsConstant!{u8}(samples)
            {
                let dc = try constantHCoefficient(width, height, input[0])
                encodeHConstant(codec, width, height, dc)
                return
            }
        }
        else if hGrayIsConstant!{u16}(samples)
        {
            let dc = try constantHCoefficient(width, height, cast(s64, Slice.loadAt!{u16}(input, 0)) - 32768)
            encodeHConstant(codec, width, height, dc)
            return
        }
    }

    // The first level can quadruple a sample and subsequent levels at most double it.
    // These axis bounds keep even the intermediate sums in signed 32-bit range.
    let bound = bytes == 1 ? 1_u64 << 20 : 1_u64 << 13
    let fits  = width <= bound and height <= bound and count >= 512 * 1024
    try encodeHCompressWords(codec, input, width, height, planes, bytes, not fits)
}
