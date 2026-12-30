//! Format: Tagged Image File Format (TIFF) decoder component.
//! Supported: Unsigned samples from 1 to 16 bits, larger and signed integers, 16- to 64-bit floating-point samples, and every TIFF predictor.
//! Supported colors: Grayscale, palette, RGB, CMYK, CIE L*a*b* and ICC L*a*b*, with an optional alpha channel.
//! Role: This file converts one row of stored samples to the pixels of the decoded image.
//
#global namespace Tiff
#global #[Swag.StrictSafety]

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
    mtd byteCount()->u64
    {
        switch #complete me
        {
        case .U8:        return 1
        case .U16, .F16: return 2
        case .F32:       return 4
        }
    }
}

// Returns the first `count` bytes of a buffer that the blocks of one worker use again: its content is what the last use left.
func blockBytes(buffer: *Array!{u8}, count: u64)->[..] u8
    where result from buffer
    where ends buffer
{
    if buffer.count < count
    {
        buffer.resize(count)
    }

    return buffer.toSlice()[until count]
}

// Expands grayscale while the samples are still in registers. The predictor carries
// the last reconstructed sample at each block boundary and restarts at every row.
func expandGrayRow(source: [..] const u8, destination: [..] u8, grayMask: u8, predicted: bool)
{
    let count = source.count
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
        var samples = Slice.loadAt!{Math.Simd.U8x16}(source, offset)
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
        let target = offset * 3
        Slice.storeAt(destination, target, Math.Simd.shuffle(pixels, Triplets0))
        Slice.storeAt(destination, target + 16, Math.Simd.shuffle(pixels, Triplets1))
        Slice.storeAt(destination, target + 32, Math.Simd.shuffle(pixels, Triplets2))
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
        let target = destination[offset * 3 until offset * 3 + 3]
        target[0], target[1], target[2] = gray
        offset += 1
    }
}

func expandGrayAlphaRow(source: [..] const u8, destination: [..] u8, grayMask: u8)
{
    for x in source.count / 2
    {
        let gray  = cast(u32, source[x * 2] ^ grayMask)
        let alpha = cast(u32, source[x * 2 + 1])
        Slice.storeAt(destination, x * 4, Math.littleEndianToNative((alpha << 24) | (gray << 16) | (gray << 8) | gray))
    }
}

func expandPaletteRow(source: [..] const u8, destination: [..] u8, palette: [..] const u32) fail
{
    // A sample past the last color has no pixel.
    if palette.count < 256
    {
        for index in source where index >= palette.count
        {
            fail InvalidFormatError{"invalid palette index"}
        }
    }

    let count = source.count
    var x     = 0_u64
    while count - x >= 5
    {
        let four  = source[x until x + 4]
        let first = cast(u64, palette[four[0]]) | (cast(u64, palette[four[1]]) << 24)
        let last  = cast(u64, palette[four[2]]) | (cast(u64, palette[four[3]]) << 24)

        // Each overlapping store stays inside the output row.
        Slice.storeAt(destination, x * 3, first)
        Slice.storeAt(destination, x * 3 + 6, last)
        x += 4
    }

    while x < count
    {
        let color = palette[source[x]]
        let pixel = destination[x * 3 until x * 3 + 3]
        pixel[0] = cast(u8, color & 0xFF)
        pixel[1] = cast(u8, (color >> 8) & 0xFF)
        pixel[2] = cast(u8, (color >> 16) & 0xFF)
        x        += 1
    }
}

// Copies words of the type `T` from the bytes of a row to others, with the bytes of each word reversed.
private func swapWords!{T}(source: [..] const u8, target: [..] u8)
{
    const Size  = cast(u64, #sizeof(T))
    const Order = #sizeof(T) == 2 ? [1_u8, 0, 3, 2, 5, 4, 7, 6, 9, 8, 11, 10, 13, 12, 15, 14] :
                  #sizeof(T) == 4 ? [3_u8, 2, 1, 0, 7, 6, 5, 4, 11, 10, 9, 8, 15, 14, 13, 12] :
                  [7_u8, 6, 5, 4, 3, 2, 1, 0, 15, 14, 13, 12, 11, 10, 9, 8]
    const Mask = cast(Math.Simd.U8x16, Order)
    var offset: u64
    while source.count - offset >= 16
    {
        Slice.storeAt(target, offset, Math.Simd.shuffle(Slice.loadAt!{Math.Simd.U8x16}(source, offset), Mask))
        offset += 16
    }

    while offset < source.count
    {
        Slice.storeAt(target, offset, Math.byteSwap(Slice.loadAt!{T}(source, offset)))
        offset += Size
    }
}

// Reads the big-endian or little-endian words of a row and accumulates horizontal differences.
private func normalizeWords!{T}(source: [..] const u8, target: [..] u8, stride: u64, swapped, predicted: bool)
{
    const Size = cast(u64, #sizeof(T))
    let count  = source.count / Size
    let input  = source[until count * Size]
    let output = target[until count * Size]
    if not predicted
    {
        if swapped
        {
            swapWords!{T}(input, output)
        }
        else
        {
            Slice.copy(output, input)
        }

        return
    }

    for i in count
    {
        var value = Slice.loadAt!{T}(input, i * Size)
        if swapped
        {
            value = Math.byteSwap(value)
        }

        if i >= stride
        {
            value += #wrap Slice.loadAt!{T}(output, (i - stride) * Size)
        }

        Slice.storeAt(output, i * Size, value)
    }
}

// Expands one bit per sample into bytes holding zero or `one`.
private func expandBits(source: [..] const u8, target: [..] u8, one: u8)
{
    let count = target.count
    const Halves = cast(Math.Simd.U8x16, [0_u8, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 1, 1, 1, 1])
    const Masks  = cast(Math.Simd.U8x16, [128_u8, 64, 32, 16, 8, 4, 2, 1, 128, 64, 32, 16, 8, 4, 2, 1])
    let set    = Math.Simd.splat(one)
    var offset = 0_u64
    while count - offset >= 16
    {
        let pair = Slice.loadAt!{u16}(source, offset / 8)
        let bits = Math.Simd.shuffle(cast #bit(Math.Simd.U8x16, Math.Simd.splat(pair)), Halves)
        Slice.storeAt(target, offset, ((bits & Masks) == Masks) & set)
        offset += 16
    }

    while offset < count
    {
        target[offset] = source[offset / 8] & (128_u8 >> cast(u32, offset & 7)) ? one : 0
        offset         += 1
    }
}

// Unpacks samples stored without padding, most significant bit first, in the values of type `T` whose bytes are `target`.
private func unpackSamples!{T}(source: [..] const u8, target: [..] u8, bits, fullScale: u32)
{
    let mask    = (1_u32 << bits) - 1
    var input   = 0_u64
    var pending = 0_u32
    var held    = 0_u32
    for i in target.count / #sizeof(T)
    {
        while held < bits
        {
            pending = (pending << 8) | source[input]
            input   += 1
            held    += 8
        }

        held -= bits
        let value = (pending >> held) & mask
        Slice.storeAt(target, i * #sizeof(T), cast(T, fullScale ? (value * fullScale + mask / 2) / mask : value))
        pending &= (1_u32 << held) - 1
    }
}

// Keeps the color and alpha samples of type `T` at the start of each pixel and drops the others.
private func copyChannels!{T}(source: [..] const u8, target: [..] u8, pixels: u64, samples, channels: u32)
{
    const Size = cast(u64, #sizeof(T))
    if samples == channels
    {
        let bytes = pixels * channels * Size
        Slice.copy(target[until bytes], source[until bytes])
        return
    }

    for x in pixels
    {
        for channel in cast(u64, channels)
        {
            Slice.storeAt(target, (x * channels + channel) * Size, Slice.loadAt!{T}(source, (x * samples + channel) * Size))
        }
    }
}

// Multiplies the light left by a color ink and the black ink, in samples of type `T`. The target can be the source.
internal func convertCmykRow!{T}(source: [..] const u8, target: [..] u8, pixels: u64, samples, fullScale: u32)
{
    const Size = cast(u64, #sizeof(T))
    for x in pixels
    {
        let inks  = Slice.loadAt!{#type [4] T}(source, x * samples * Size)
        let light = fullScale - cast(u32, inks[3])
        var color: [3] T
        for channel in 3
        {
            let left = (fullScale - cast(u32, inks[channel])) * light
            color[channel] = cast(T, (left + fullScale / 2) / fullScale)
        }

        Slice.storeAt(target, x * 3 * Size, color)
    }
}

// CIE L*a*b* stores signed chroma. ICC L*a*b* adds an offset of 128 instead.
private func convertLabRow(source: [..] const u8, target: [..] u8, pixels: u64, samples: u32, signedChroma: bool)
{
    for x in pixels
    {
        let lab   = source[x * samples until x * samples + 3]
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
    #[Swag.View]
    inks: maybe *const Icc.Transform     // Colors of the inks of a page that names them.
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
    mtd const normalizeRow(source: [..] const u8, target: [..] u8, count, stride: u64, scratch: *Array!{u8})
        where ends scratch
    {
        let predicted = .predictor == 2
        let input     = source[until (count * .bits + 7) / 8]
        let output    = target[until count * .storage.byteCount()]
        if .predictor == 3
        {
            .restoreFloatRow(input, output, count, stride, scratch)
            return
        }

        if .integers
        {
            .convertIntegers(input, output, count, stride, scratch)
            return
        }

        let swapped = .littleEndian == BIG_ENDIAN
        switch .bits
        {
        case 8:
            if predicted
            {
                PackedPixel.restoreHorizontalDeltas(input, output, stride)
            }
            else
            {
                Slice.copy(output, input)
            }

        case 16:
            normalizeWords!{u16}(input, output, stride, swapped, predicted)

        case 32:
            normalizeWords!{u32}(input, output, stride, swapped, predicted)

        case 24:
            for i in count
            {
                Slice.storeAt(output, i * 4, expandFloat24(.readTriplet(input, i * 3)))
            }

        case 64:
            let words = blockBytes(scratch, count * 8)
            normalizeWords!{u64}(input, words, stride, swapped, predicted)
            for i in count
            {
                Slice.storeAt(output, i * 4, cast(f32, Slice.loadAt!{f64}(words, i * 8)))
            }

        case 1:
            expandBits(input, output, .photometric == PHOTO_PALETTE ? 1 : 255)

        default:
            if .storage == .U8
            {
                unpackSamples!{u8}(input, output, .bits, .photometric == PHOTO_PALETTE ? 0 : 255)
            }
            else
            {
                unpackSamples!{u16}(input, output, .bits, 65535)
            }
        }
    }

    // Converts normalized interleaved samples to one row of decoded pixels.
    mtd const convertRow(source: [..] const u8, target: [..] u8, pixels: u64, palette: [..] const u32, scratch: *Array!{u8}) fail
        where ends scratch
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
                    Icc.convertInkRow!{u16, true}(source, target, pixels, .samples, inks, isLight: false)
                }
            }
            else if .storage == .U8
            {
                convertCmykRow!{u8}(source, target, pixels, .samples, 255)
            }
            else
            {
                convertCmykRow!{u16}(source, target, pixels, .samples, 65535)
            }

            return

        case PHOTO_CIELAB, PHOTO_ICCLAB:
            convertLabRow(source, target, pixels, .samples, .photometric == PHOTO_CIELAB)
            return
        }

        let whiteIsZero = .photometric == PHOTO_WHITE_IS_ZERO
        let first       = cast(u64, .channels)
        switch #complete .storage
        {
        case .U8:
            if .samples == .channels
            {
                try .convertBytes(source, target, pixels, palette, whiteIsZero)
                return
            }

            let kept = blockBytes(scratch, pixels * .channels)
            copyChannels!{u8}(source, kept, pixels, .samples, .channels)
            try .convertBytes(kept, target, pixels, palette, whiteIsZero)

        case .U16, .F16:
            copyChannels!{u16}(source, target, pixels, .samples, .channels)
            if whiteIsZero
            {
                for x in pixels
                {
                    let at = x * first * 2
                    Slice.storeAt(target, at, 65535_u16 - Slice.loadAt!{u16}(target, at))
                }
            }

        case .F32:
            copyChannels!{f32}(source, target, pixels, .samples, .channels)
            .scaleIntegers(target, pixels)
            if whiteIsZero
            {
                for x in pixels
                {
                    let at = x * first * 4
                    Slice.storeAt(target, at, 1.0_f32 - Slice.loadAt!{f32}(target, at))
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

// Converts the first `count` integers of type `T` whose bytes are `words` to the floats whose bytes are `target`.
private func integersToFloats!{T}(words: [..] const u8, target: [..] u8, count: u64)
{
    for i in count
    {
        Slice.storeAt(target, i * 4, cast(f32, Slice.loadAt!{T}(words, i * #sizeof(T))))
    }
}

private impl SampleLayout
{
    // Converts byte samples whose pixels only have the decoded channels.
    mtd const convertBytes(source: [..] const u8, target: [..] u8, pixels: u64, palette: [..] const u32, whiteIsZero: bool) fail
    {
        let samples = source[until pixels * .channels]
        if .photometric == PHOTO_PALETTE
        {
            try expandPaletteRow(samples, target, palette)
        }
        else if .channels == 1
        {
            expandGrayRow(samples, target, whiteIsZero ? 255 : 0, false)
        }
        else if .channels == 2
        {
            expandGrayAlphaRow(samples, target, whiteIsZero ? 255 : 0)
        }
        else
        {
            Slice.copy(target[until samples.count], samples)
        }
    }

    mtd const readTriplet(bytes: [..] const u8, place: u64)->u32
    {
        let low  = cast(u32, bytes[place + (.littleEndian ? 0_u64 : 2_u64)])
        let high = cast(u32, bytes[place + (.littleEndian ? 2_u64 : 0_u64)])
        return low | (cast(u32, bytes[place + 1]) << 8) | (high << 16)
    }

    // Undoes prediction on the stored width, then converts each integer to the nearest float.
    mtd const convertIntegers(source: [..] const u8, target: [..] u8, count, stride: u64, scratch: *Array!{u8})
        where ends scratch
    {
        let swapped   = .littleEndian == BIG_ENDIAN
        let predicted = .predictor == 2
        let words     = blockBytes(scratch, source.count)
        switch .bits
        {
        case 8:
            if predicted
            {
                PackedPixel.restoreHorizontalDeltas(source, words, stride)
            }
            else
            {
                Slice.copy(words, source)
            }

            integersToFloats!{s8}(words, target, count)

        case 16:
            normalizeWords!{u16}(source, words, stride, swapped, predicted)
            integersToFloats!{s16}(words, target, count)

        case 24:
            for i in count
            {
                let value = .readTriplet(source, i * 3)
                Slice.storeAt(target, i * 4, .signed ? cast(f32, cast #bit(s32, value << 8) >> 8) : cast(f32, value))
            }

        case 32:
            normalizeWords!{u32}(source, words, stride, swapped, predicted)
            if .signed
            {
                integersToFloats!{s32}(words, target, count)
            }
            else
            {
                integersToFloats!{u32}(words, target, count)
            }

        default:
            normalizeWords!{u64}(source, words, stride, swapped, predicted)
            if .signed
            {
                integersToFloats!{s64}(words, target, count)
            }
            else
            {
                integersToFloats!{u64}(words, target, count)
            }
        }
    }

    // Grayscale integers are measurements that keep their value. RGB and alpha integers are
    // fractions of the largest value. The bytes of the floats are `target`.
    mtd const scaleIntegers(target: [..] u8, pixels: u64)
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
                let at = (x * .channels + channel) * 4
                Slice.storeAt(target, at, Slice.loadAt!{f32}(target, at) * scale)
            }
        }
    }

    // The floating-point predictor stores byte differences grouped by significance.
    // The most significant bytes come first, whatever the byte order of the file.
    mtd const restoreFloatRow(source: [..] const u8, target: [..] u8, count, stride: u64, scratch: *Array!{u8})
        where ends scratch
    {
        let sampleBytes = cast(u64, .bits) / 8
        let planes      = blockBytes(scratch, count * sampleBytes)
        PackedPixel.restoreHorizontalDeltas(source, planes, stride)
        for i in count
        {
            var word = 0_u64
            for plane in sampleBytes
            {
                word = (word << 8) | planes[plane * count + i]
            }

            switch .bits
            {
            case 16: Slice.storeAt(target, i * 2, cast(u16, word))
            case 24: Slice.storeAt(target, i * 4, expandFloat24(cast(u32, word)))
            case 32: Slice.storeAt(target, i * 4, cast(u32, word))
            default: Slice.storeAt(target, i * 4, cast(f32, cast #bit(f64, word)))
            }
        }
    }
}
