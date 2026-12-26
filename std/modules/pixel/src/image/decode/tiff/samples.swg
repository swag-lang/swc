//! Format: Tagged Image File Format (TIFF) decoder component.
//! Supported: Unsigned samples from 1 to 16 bits, larger and signed integers, 16- to 64-bit floating-point samples, and every TIFF predictor.
//! Supported colors: Grayscale, palette, RGB, CMYK, CIE L*a*b* and ICC L*a*b*, with an optional alpha channel.
//! Role: This file converts one row of stored samples to the pixels of the decoded image.
//
#global namespace Tiff

using Core, Core.Errors

// Photometric interpretations
const PHOTO_WHITE_IS_ZERO = 0
const PHOTO_BLACK_IS_ZERO = 1
const PHOTO_RGB           = 2
const PHOTO_PALETTE       = 3
const PHOTO_CMYK          = 5
const PHOTO_YCBCR         = 6
const PHOTO_CIELAB        = 8
const PHOTO_ICCLAB        = 9

// Representation of a sample once its prediction, byte order and packing are resolved.
enum SampleStorage: u8
{
    U8
    U16
    F16
    F32
}

impl SampleStorage
{
    func byteCount(me)->u64
    {
        switch #complete me
        {
        case .U8:        return 1
        case .U16, .F16: return 2
        case .F32:       return 4
        }
    }
}

// Expands grayscale while the samples are still in registers. The predictor carries
// the last reconstructed sample at each block boundary and restarts at every row.
func expandGrayRow(source: [*] const u8, destination: [*] u8, count: u64, grayMask: u8, predicted: bool)
{
    const Shift1 = cast(Math.Simd.U8x16, [128_u8, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14])
    const Shift2 = cast(Math.Simd.U8x16, [128_u8, 128, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13])
    const Shift4 = cast(Math.Simd.U8x16, [128_u8, 128, 128, 128, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11])
    const Shift8 = cast(Math.Simd.U8x16, [128_u8, 128, 128, 128, 128, 128, 128, 128, 0, 1, 2, 3, 4, 5, 6, 7])

    const Triplets0 = cast(Math.Simd.U8x16, [0_u8, 0, 0, 1, 1, 1, 2, 2, 2, 3, 3, 3, 4, 4, 4, 5])
    const Triplets1 = cast(Math.Simd.U8x16, [5_u8, 5, 6, 6, 6, 7, 7, 7, 8, 8, 8, 9, 9, 9, 10, 10])
    const Triplets2 = cast(Math.Simd.U8x16, [10_u8, 11, 11, 11, 12, 12, 12, 13, 13, 13, 14, 14, 14, 15, 15, 15])

    let invert = Math.Simd.splat(grayMask)
    var carry  = Math.Simd.splat(0_u8)
    var offset = 0_u64
    while count - offset >= 16
    {
        var samples = Math.Simd.load(source + offset)
        if predicted
        {
            samples += Math.Simd.shuffle(samples, Shift1)
            samples += Math.Simd.shuffle(samples, Shift2)
            samples += Math.Simd.shuffle(samples, Shift4)
            samples += Math.Simd.shuffle(samples, Shift8)
            samples += carry
            carry   = Math.Simd.shuffle(samples, Math.Simd.splat(15_u8))
        }

        let pixels = samples ^ invert
        let target = destination + offset * 3
        Math.Simd.store(target, Math.Simd.shuffle(pixels, Triplets0))
        Math.Simd.store(target + 16, Math.Simd.shuffle(pixels, Triplets1))
        Math.Simd.store(target + 32, Math.Simd.shuffle(pixels, Triplets2))
        offset += 16
    }

    var previous = carry[0]
    while offset < count
    {
        var sample = source[offset]
        if predicted
        {
            sample   += #wrap previous
            previous = sample
        }

        let gray   = sample ^ grayMask
        let target = destination + offset * 3
        target[0], target[1], target[2] = gray
        offset += 1
    }
}

func expandGrayAlphaRow(source: [*] const u8, destination: [*] u8, count: u64, grayMask: u8)
{
    var offset = 0_u64
    while offset < count
    {
        let gray   = source[offset * 2] ^ grayMask
        let alpha  = source[offset * 2 + 1]
        let target = destination + offset * 4
        target[0], target[1], target[2] = gray
        target[3] = alpha
        offset    += 1
    }
}

func expandPaletteRow(source: [*] const u8, destination: [*] u8, count: u64, palette: [..] const u32) fail
{
    if palette.count < 256
    {
        for i in count where source[i] >= palette.count
        {
            fail InvalidFormatError{"invalid palette index"}
        }
    }

    let colors = palette.buffer
    var src    = source
    var dst    = destination
    var left   = count
    while left >= 5
    {
        let first = cast(u64, colors[src[0]]) | (cast(u64, colors[src[1]]) << 24)
        let last  = cast(u64, colors[src[2]]) | (cast(u64, colors[src[3]]) << 24)

        // Each overlapping store stays inside the output row.
        deref cast(*u64, dst)       = first
        deref cast(*u64, (dst + 6)) = last
        src                         += 4
        dst                         += 12
        left                        -= 4
    }

    for i in left - 1
    {
        deref cast(*u32, (dst + 3 * i)) = colors[src[i]]
    }

    let last = colors[src[left - 1]]
    let tail = dst + 3 * (left - 1)
    deref cast(*u16, tail) = cast(u16, (last & 0xFFFF))
    tail[2] = cast(u8, (last >> 16))
}

// Reads big-endian or little-endian words and accumulates horizontal differences.
private func normalizeWords!{T}(source: [*] const u8, target: [*] T, count, stride: u64, swapped, predicted: bool)
{
    let words = cast([*] const T, source)
    for i in count
    {
        let value = swapped ? Math.byteSwap(words[i]) : words[i]
        target[i] = predicted and i >= stride ? value + #wrap target[i - stride] : value
    }
}

// Expands one bit per sample into bytes holding zero or `one`.
private func expandBits(source: [*] const u8, target: [*] u8, count: u64, one: u8)
{
    const Halves = cast(Math.Simd.U8x16, [0_u8, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 1, 1, 1, 1])
    const Masks  = cast(Math.Simd.U8x16, [128_u8, 64, 32, 16, 8, 4, 2, 1, 128, 64, 32, 16, 8, 4, 2, 1])
    let set    = Math.Simd.splat(one)
    var offset = 0_u64
    while count - offset >= 16
    {
        let pair = cast([*] const u16, (source + offset / 8))[0]
        let bits = Math.Simd.shuffle(cast #bit(Math.Simd.U8x16, Math.Simd.splat(pair)), Halves)
        Math.Simd.store(target + offset, ((bits & Masks) == Masks) & set)
        offset += 16
    }

    while offset < count
    {
        target[offset] = source[offset / 8] & (128_u8 >> cast(u32, offset & 7)) ? one : 0
        offset         += 1
    }
}

// Unpacks samples stored without padding, most significant bit first.
private func unpackSamples!{T}(source: [*] const u8, target: [*] T, count: u64, bits, fullScale: u32)
{
    let mask    = (1_u32 << bits) - 1
    var input   = source
    var pending = 0_u32
    var held    = 0_u32
    for i in count
    {
        while held < bits
        {
            pending = (pending << 8) | input[0]
            input   += 1
            held    += 8
        }

        held -= bits
        let value = (pending >> held) & mask
        target[i] = cast(T, fullScale ? (value * fullScale + mask / 2) / mask : value)
        pending   &= (1_u32 << held) - 1
    }
}

// Keeps the color and alpha samples at the start of each pixel and drops the others.
private func copyChannels!{T}(source: [*] const T, target: [*] T, pixels: u64, samples, channels: u32)
{
    for x in pixels
    {
        for channel in channels
        {
            target[x * channels + channel] = source[x * samples + channel]
        }
    }
}

// Multiplies the light left by a color ink and the black ink. The target can be the source.
internal func convertCmykRow!{T}(source: [*] const T, target: [*] T, pixels: u64, samples, fullScale: u32)
{
    for x in pixels
    {
        let inks  = source + x * samples
        let light = fullScale - cast(u32, inks[3])
        for channel in 3
        {
            let left = (fullScale - cast(u32, inks[channel])) * light
            target[x * 3 + channel] = cast(T, (left + fullScale / 2) / fullScale)
        }
    }
}

// CIE L*a*b* stores signed chroma. ICC L*a*b* adds an offset of 128 instead.
private func convertLabRow(source: [*] const u8, target: [*] u8, pixels: u64, samples: u32, signedChroma: bool)
{
    for x in pixels
    {
        let lab   = source + x * samples
        let a     = signedChroma ? cast(s32, cast #bit(s8, lab[1])) : cast(s32, lab[1]) - 128
        let b     = signedChroma ? cast(s32, cast #bit(s8, lab[2])) : cast(s32, lab[2]) - 128
        let light = Icc.labToLinearSrgb(cast(f32, lab[0]) * (100.0 / 255.0), cast(f32, a), cast(f32, b))
        target[x * 3]     = linearToSrgbByte(light.x)
        target[x * 3 + 1] = linearToSrgbByte(light.y)
        target[x * 3 + 2] = linearToSrgbByte(light.z)
    }
}

// Describes the samples of one page and the pixels they become.
struct SampleLayout
{
    storage:      SampleStorage
    bits:         u32     // stored bits of one sample
    samples:      u32     // stored samples of one pixel, over all planes
    channels:     u32     // decoded channels taken from the first samples
    predictor:    u32
    photometric:  u32
    littleEndian: bool
    integers:     bool     // `F32` storage holds converted integers.
    signed:       bool
    inks:         maybe *const Icc.Transform     // Colors of the inks of a page that names them.
}

impl SampleLayout
{
    // Baseline byte samples have direct conversions that skip the intermediate row.
    mtd const isBaseline()->bool
    {
        return .bits == 8 and
               .storage == .U8 and
               .predictor != 3 and
               .samples == .channels and
               .photometric <= PHOTO_PALETTE
    }

    // Resolves packing, byte order and prediction for `count` consecutive samples.
    //
    // `stride` is the distance between two samples of one channel. `scratch` holds
    // intermediate bytes and never aliases `source` or `target`.
    mtd const normalizeRow(source: [*] const u8, target: [*] u8, count, stride: u64, scratch: *Array!{u8})
    {
        let predicted = .predictor == 2
        if .predictor == 3
        {
            .restoreFloatRow(source, target, count, stride, scratch)
            return
        }

        if .integers
        {
            .convertIntegers(source, cast([*] f32, target), count, stride, scratch)
            return
        }

        let swapped = .littleEndian == BIG_ENDIAN
        switch .bits
        {
        case 8:
            if predicted
            {
                PackedPixel.restoreHorizontalDeltas(Swag.makeSlice(source, count), Swag.makeSlice(target, count), stride)
            }
            else
            {
                Memory.copy(target, source, count)
            }

        case 16:
            normalizeWords!{u16}(source, cast([*] u16, target), count, stride, swapped, predicted)

        case 32:
            normalizeWords!{u32}(source, cast([*] u32, target), count, stride, swapped, predicted)

        case 24:
            for i in count
            {
                cast([*] u32, target)[i] = expandFloat24(.readTriplet(source + i * 3))
            }

        case 64:
            scratch.reserve(count * 8)
            let words = cast([*] u64, scratch.storage())
            normalizeWords!{u64}(source, words, count, stride, swapped, predicted)
            for i in count
            {
                cast([*] f32, target)[i] = cast(f32, cast #bit(f64, words[i]))
            }

        case 1:
            expandBits(source, target, count, .photometric == PHOTO_PALETTE ? 1 : 255)

        default:
            if .storage == .U8
            {
                unpackSamples!{u8}(source, target, count, .bits, .photometric == PHOTO_PALETTE ? 0 : 255)
            }
            else
            {
                unpackSamples!{u16}(source, cast([*] u16, target), count, .bits, 65535)
            }
        }
    }

    // Converts normalized interleaved samples to one row of decoded pixels.
    mtd const convertRow(source: [*] const u8, target: [*] u8, pixels: u64, palette: [..] const u32, scratch: *Array!{u8}) fail
    {
        switch .photometric
        {
        case PHOTO_CMYK:
            if let inks = .inks
            {
                if .storage == .U8
                {
                    Icc.convertInkRow!{u8, true}(source, target, pixels, .samples, inks, isLight: false)
                }
                else
                {
                    Icc.convertInkRow!{u16, true}(cast([*] const u16, source), cast([*] u16, target), pixels, .samples, inks, isLight: false)
                }
            }
            else if .storage == .U8
            {
                convertCmykRow!{u8}(source, target, pixels, .samples, 255)
            }
            else
            {
                convertCmykRow!{u16}(cast([*] const u16, source), cast([*] u16, target), pixels, .samples, 65535)
            }

            return

        case PHOTO_CIELAB, PHOTO_ICCLAB:
            convertLabRow(source, target, pixels, .samples, .photometric == PHOTO_CIELAB)
            return
        }

        let whiteIsZero = .photometric == PHOTO_WHITE_IS_ZERO
        switch #complete .storage
        {
        case .U8:
            var samplesAt = source
            if .samples != .channels
            {
                scratch.reserve(pixels * .channels)
                copyChannels!{u8}(source, scratch.storage(), pixels, .samples, .channels)
                samplesAt = scratch.storage()
            }

            if .photometric == PHOTO_PALETTE
            {
                try expandPaletteRow(samplesAt, target, pixels, palette)
            }
            else if .channels == 1
            {
                expandGrayRow(samplesAt, target, pixels, whiteIsZero ? 255 : 0, false)
            }
            else if .channels == 2
            {
                expandGrayAlphaRow(samplesAt, target, pixels, whiteIsZero ? 255 : 0)
            }
            else
            {
                Memory.copy(target, samplesAt, pixels * .channels)
            }

        case .U16, .F16:
            let words = cast([*] u16, target)
            copyChannels!{u16}(cast([*] const u16, source), words, pixels, .samples, .channels)
            if whiteIsZero
            {
                for x in pixels
                {
                    words[x * .channels] = 65535 - words[x * .channels]
                }
            }

        case .F32:
            let values = cast([*] f32, target)
            copyChannels!{f32}(cast([*] const f32, source), values, pixels, .samples, .channels)
            .scaleIntegers(values, pixels)
            if whiteIsZero
            {
                for x in pixels
                {
                    values[x * .channels] = 1 - values[x * .channels]
                }
            }
        }
    }
}

// Rebuilds a binary32 value from one sign bit, 7 exponent bits and 16 fraction bits.
private func expandFloat24(value: u32)->u32
{
    let sign     = (value >> 23) << 31
    let exponent = (value >> 16) & 0x7F
    let fraction = value & 0xFFFF
    if exponent == 0x7F
    {
        return sign | 0x7F80_0000 | (fraction << 7)
    }

    if exponent
    {
        return sign | ((exponent + 64) << 23) | (fraction << 7)
    }

    // The smallest exponent holds fractions of 2^-62.
    return sign | cast #bit(u32, cast(f32, fraction) * cast #bit(f32, 49_u32 << 23))
}

private func integersToFloats!{T}(words: [*] const T, target: [*] f32, count: u64)
{
    for i in count
    {
        target[i] = cast(f32, words[i])
    }
}

private impl SampleLayout
{
    mtd const readTriplet(bytes: [*] const u8)->u32
    {
        let low  = cast(u32, bytes[.littleEndian ? 0 : 2])
        let high = cast(u32, bytes[.littleEndian ? 2 : 0])
        return low | (cast(u32, bytes[1]) << 8) | (high << 16)
    }

    // Undoes prediction on the stored width, then converts each integer to the nearest float.
    mtd const convertIntegers(source: [*] const u8, target: [*] f32, count, stride: u64, scratch: *Array!{u8})
    {
        let swapped   = .littleEndian == BIG_ENDIAN
        let predicted = .predictor == 2
        scratch.reserve(count * 8)
        let words = scratch.storage()
        switch .bits
        {
        case 8:
            if predicted
            {
                PackedPixel.restoreHorizontalDeltas(Swag.makeSlice(source, count), Swag.makeSlice(words, count), stride)
            }
            else
            {
                Memory.copy(words, source, count)
            }

            integersToFloats!{s8}(cast([*] const s8, words), target, count)

        case 16:
            normalizeWords!{u16}(source, cast([*] u16, words), count, stride, swapped, predicted)
            integersToFloats!{s16}(cast([*] const s16, words), target, count)

        case 24:
            for i in count
            {
                let value = .readTriplet(source + i * 3)
                target[i] = .signed ? cast(f32, cast #bit(s32, value << 8) >> 8) : cast(f32, value)
            }

        case 32:
            normalizeWords!{u32}(source, cast([*] u32, words), count, stride, swapped, predicted)
            if .signed
            {
                integersToFloats!{s32}(cast([*] const s32, words), target, count)
            }
            else
            {
                integersToFloats!{u32}(cast([*] const u32, words), target, count)
            }

        default:
            normalizeWords!{u64}(source, cast([*] u64, words), count, stride, swapped, predicted)
            if .signed
            {
                integersToFloats!{s64}(cast([*] const s64, words), target, count)
            }
            else
            {
                integersToFloats!{u64}(cast([*] const u64, words), target, count)
            }
        }
    }

    // Grayscale integers are measurements that keep their value. RGB and alpha integers are
    // fractions of the largest value.
    mtd const scaleIntegers(values: [*] f32, pixels: u64)
    {
        let first = .channels >= 3 ? 0_u32 : 1_u32
        if not .integers or first == .channels
        {
            return
        }

        let largest = Swag.U64.Max >> cast(u32, 64 - .bits + (.signed ? 1 : 0))
        let scale   = 1 / cast(f32, largest)
        for x in pixels
        {
            for channel in first until .channels
            {
                values[x * .channels + channel] *= scale
            }
        }
    }

    // The floating-point predictor stores byte differences grouped by significance.
    // The most significant bytes come first, whatever the byte order of the file.
    mtd const restoreFloatRow(source: [*] const u8, target: [*] u8, count, stride: u64, scratch: *Array!{u8})
    {
        let sampleBytes = cast(u64, .bits) / 8
        scratch.reserve(count * sampleBytes)
        let planes = scratch.storage()
        PackedPixel.restoreHorizontalDeltas(Swag.makeSlice(source, count * sampleBytes), Swag.makeSlice(planes, count * sampleBytes), stride)
        for i in count
        {
            var word = 0_u64
            for plane in sampleBytes
            {
                word = (word << 8) | planes[plane * count + i]
            }

            switch .bits
            {
            case 16: cast([*] u16, target)[i] = cast(u16, word)
            case 24: cast([*] u32, target)[i] = expandFloat24(cast(u32, word))
            case 32: cast([*] u32, target)[i] = cast(u32, word)
            default: cast([*] f32, target)[i] = cast(f32, cast #bit(f64, word))
            }
        }
    }
}
