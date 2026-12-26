//! Format: Uncompressed texture pixels that no image format stores directly.
//! Supported: Packed 16- and 32-bit colors, shared-exponent and small floats, alpha-only pixels, and signed
//!            normalized channels.
//! Role: This file unpacks rows for the texture containers.
//
#global #[Swag.StrictSafety]
#global namespace PackedTexels

using Core, Core.Math

// Pixel layouts named like the DXGI formats: the first channel occupies the lowest bits.
internal enum Layout: u8
{
    None
    Alpha8
    B5G6R5
    R5G6B5
    B5G5R5A1
    R5G5B5A1         // Red in the highest bits, alpha in the lowest one.
    B5G5R5A1High     // Blue in the highest bits, alpha in the lowest one.
    B4G4R4A4
    A4B4G4R4
    R4G4B4A4         // Red in the highest bits.
    B4G4R4A4High     // Blue in the highest bits.
    R10G10B10A2
    B10G10R10A2
    R11G11B10Float
    R9G9B9E5
    Signed8
    Signed8x2
    Signed8x3
    Signed8x4
    Signed16
    Signed16x2
    Signed16x3
    Signed16x4
}

// Position and width of the red, green, blue and alpha fields of a packed color.
struct Fields
{
    shifts: [4] u32
    widths: [4] u32
}

func packedFields(layout: Layout)->Fields
{
    switch layout
    {
    case .B5G6R5:              return {[11, 5, 0, 0], [5, 6, 5, 0]}
    case .R5G6B5:              return {[0, 5, 11, 0], [5, 6, 5, 0]}
    case .B5G5R5A1:            return {[10, 5, 0, 15], [5, 5, 5, 1]}
    case .R5G5B5A1:            return {[11, 6, 1, 0], [5, 5, 5, 1]}
    case .B5G5R5A1High:        return {[1, 6, 11, 0], [5, 5, 5, 1]}
    case .B4G4R4A4:            return {[8, 4, 0, 12], [4, 4, 4, 4]}
    case .A4B4G4R4, .R4G4B4A4: return {[12, 8, 4, 0], [4, 4, 4, 4]}
    case .B4G4R4A4High:        return {[4, 8, 12, 0], [4, 4, 4, 4]}
    case .R10G10B10A2:         return {[0, 10, 20, 30], [10, 10, 10, 2]}
    case .B10G10R10A2:         return {[20, 10, 0, 30], [10, 10, 10, 2]}
    default:                   unreachable
    }
}

internal func texelBytes(layout: Layout)->u64
{
    switch #complete layout
    {
    case .None: unreachable
    case .Alpha8, .Signed8: return 1

    case .B5G6R5, .R5G6B5, .B5G5R5A1, .R5G5B5A1, .B5G5R5A1High, .B4G4R4A4,
         .A4B4G4R4, .R4G4B4A4, .B4G4R4A4High, .Signed8x2, .Signed16:
        return 2

    case .Signed8x3:  return 3
    case .R10G10B10A2, .B10G10R10A2, .R11G11B10Float, .R9G9B9E5, .Signed8x4, .Signed16x2: return 4
    case .Signed16x3: return 6
    case .Signed16x4: return 8
    }
}

// Pairs of signed channels keep the red and green roles of a normal map.
internal func decodedFormat(layout: Layout)->PixelFormat
{
    switch #complete layout
    {
    case .None: unreachable

    case .Alpha8, .B5G5R5A1, .R5G5B5A1, .B5G5R5A1High,
         .B4G4R4A4, .A4B4G4R4, .R4G4B4A4, .B4G4R4A4High:
        return .RGBA8

    case .B5G6R5, .R5G6B5:           return .RGB8
    case .R10G10B10A2, .B10G10R10A2: return .RGBA16
    case .R11G11B10Float, .R9G9B9E5, .Signed8x2, .Signed8x3: return .RGBF16
    case .Signed8:                   return .GrayF16
    case .Signed8x4:                 return .RGBAF16
    case .Signed16:                  return .GrayF32
    case .Signed16x2, .Signed16x3:   return .RGBF32
    case .Signed16x4:                return .RGBAF32
    }
}

// Unsigned small floats hold linear light. The signed layouts hold vectors and data.
internal func colorEncoding(layout: Layout)->ColorEncoding => layout == .R11G11B10Float or layout == .R9G9B9E5 ? .Linear : .Unspecified

func unpackFields!{T}(source: [..] const u8, target: [..] u8, width, channels: u64, layout: Layout)
{
    const Largest = T == u8 ? 255_u32 : 65535_u32
    let fields = packedFields(layout)
    let bytes  = texelBytes(layout)
    for x in width
    {
        let word = bytes == 2 ? cast(u32, Slice.loadAt!{u16}(source, x * 2)) : Slice.loadAt!{u32}(source, x * 4)
        for channel in channels
        {
            let limit = (1_u32 << fields.widths[channel]) - 1
            let value = (word >> fields.shifts[channel]) & limit
            Slice.storeAt(target, (x * channels + channel) * #sizeof(T), cast(T, (value * Largest + limit / 2) / limit))
        }
    }
}

// Widens an unsigned float of five exponent bits, whose mantissa a half float can hold.
#[Swag.Inline]
func smallFloatToHalf(value, mantissaBits: u32)->u16 => cast(u16, value << (10 - mantissaBits))

func unpackSmallFloats(source: [..] const u8, target: [..] u8, width: u64)
{
    for x in width
    {
        let word   = Slice.loadAt!{u32}(source, x * 4)
        let output = target[x * 6 until x * 6 + 6]
        Slice.storeAt(output, 0, smallFloatToHalf(word & 0x7FF, 6))
        Slice.storeAt(output, 2, smallFloatToHalf((word >> 11) & 0x7FF, 6))
        Slice.storeAt(output, 4, smallFloatToHalf(word >> 22, 5))
    }
}

func unpackSharedExponent(source: [..] const u8, target: [..] u8, width: u64)
{
    var scales: [32] f32
    for i in 32
    {
        scales[i] = Math.pow(2_f32, cast(f32, cast(s32, i) - 24))
    }

    for x in width
    {
        let word  = Slice.loadAt!{u32}(source, x * 4)
        let scale = scales[word >> 27]
        for channel in 3_u32
        {
            Slice.storeAt(target, (x * 3 + channel) * 2, floatToHalf(cast(f32, (word >> (9 * channel)) & 511) * scale))
        }
    }
}

// Converts `channels` signed samples per pixel. A missing blue channel is zero.
func unpackSigned!{S, T}(source: [..] const u8, target: [..] u8, width, channels, outputs: u64)
{
    const Largest = S == s8 ? 127_s32 : 32767_s32
    for x in width
    {
        for channel in outputs
        {
            let sample = channel < channels ? cast(f32, Math.max(cast(s32, Slice.loadAt!{S}(source, (x * channels + channel) * #sizeof(S))), -Largest)) / Largest : 0_f32
            #static if T == u16
            {
                Slice.storeAt(target, (x * outputs + channel) * 2, floatToHalf(sample))
            }
            else
            {
                Slice.storeAt(target, (x * outputs + channel) * 4, sample)
            }
        }
    }
}

// Fills an image from rows of `pitch` bytes, which the caller has checked.
internal func unpack(image: *Image, source: [..] const u8, pitch: u64, layout: Layout, sourceTopDown: bool)
{
    let width    = cast(u64, image.width)
    let channels = cast(u64, image.pixelFormat.channels())
    for y in cast(u64, image.height)
    {
        let row    = source[y * pitch until y * pitch + width * texelBytes(layout)]
        let line   = sourceTopDown ? cast(u64, image.height) - 1 - y : y
        let target = image.pixels[line * cast(u64, image.rowStride) until (line + 1) * cast(u64, image.rowStride)]
        switch #complete layout
        {
        case .None:
            unreachable

        case .Alpha8:
            for x in width
            {
                Slice.storeAt(target, x * 4, cast(u32, row[x]) << 24)
            }

        case .B5G6R5, .R5G6B5, .B5G5R5A1, .R5G5B5A1, .B5G5R5A1High,
             .B4G4R4A4, .A4B4G4R4, .R4G4B4A4, .B4G4R4A4High:
            unpackFields!{u8}(row, target, width, channels, layout)

        case .R10G10B10A2, .B10G10R10A2:
            unpackFields!{u16}(row, target, width, channels, layout)

        case .R11G11B10Float:
            unpackSmallFloats(row, target, width)

        case .R9G9B9E5:
            unpackSharedExponent(row, target, width)

        case .Signed8, .Signed8x2, .Signed8x3, .Signed8x4:
            unpackSigned!{s8, u16}(row, target, width, texelBytes(layout), channels)

        case .Signed16, .Signed16x2, .Signed16x3, .Signed16x4:
            unpackSigned!{s16, f32}(row, target, width, texelBytes(layout) / 2, channels)
        }
    }
}
