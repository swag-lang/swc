//! Format: Binary Netpbm portable anymap.
//! Supported: PBM, PGM, PPM and visual PAM from unsigned integer pixels.
//! Role: Writes big-endian samples or packed bilevel data in top-down row order.
#global namespace Pnm

using Swag, Core, Core.Errors

internal enum EncodeKind
{
    Auto
    Bitmap
    Gray
    Color
    Arbitrary
}

internal struct Encoder!{Kind: EncodeKind} {}

private func chooseKind(requested: EncodeKind, format: PixelFormat)->EncodeKind fail
{
    switch format
    {
    case .Gray8, .Gray16:
        if requested != .Color
        {
            return requested == .Auto ? .Gray : requested
        }

    case .RGB8, .BGR8, .RGB16:
        if requested == .Auto or requested == .Color or requested == .Arbitrary
        {
            return requested == .Auto ? .Color : requested
        }

    case .GrayAlpha8, .GrayAlpha16, .RGBA8, .BGRA8, .RGBA16:
        if requested == .Arbitrary
        {
            return requested
        }

    default:
        break
    }

    fail UnsupportedFormatError{"pixel format is unsupported by the requested Netpbm encoder"}
}

private func writeHeader(buf: *ConcatBuffer, kind: EncodeKind, width, height: s32, format: PixelFormat)
{
    let w       = cast(u32, width)
    let h       = cast(u32, height)
    let maximum = format.bitDepth() == 8 ? "255" : "65535"
    switch kind
    {
    case .Auto:
        unreachable

    case .Bitmap:
        Format.append(buf, "P4\n% %\n", w, h)

    case .Gray, .Color:
        let magic = kind == .Gray ? "P5" : "P6"
        Format.append(buf, "%\n% %\n%\n", magic, w, h, maximum)

    case .Arbitrary:
        let channels = format.channels()
        const Tuples = ["GRAYSCALE", "GRAYSCALE_ALPHA", "RGB", "RGB_ALPHA"]
        Format.append(buf, "P7\nWIDTH %\nHEIGHT %\nDEPTH %\nMAXVAL %\nTUPLTYPE %\nENDHDR\n", w, h, channels, maximum, Tuples[channels - 1])
    }
}

private func writeBitmap!{Wide: bool}(source: [*] const u8, target: [*] u8, width: u64)
{
    using Math.Simd
    var x: u64
    while width - x >= 16
    {
        #static if Wide
        {
            let words = cast([*] const s16, source) + x

            // Signed saturation preserves the high bit of each unsigned sample.
            let packed = cast #bit(U8x16, packSigned(load(words), load(words + 8)))
        }
        else
        {
            let packed = load(source + x)
        }

        let mask = cast #wrap(u16, ~bitmask(packed))
        cast([*] u16, target + x / 8)[0] = Math.nativeToBigEndian(Math.reverse(mask))
        x += 16
    }

    #static if Wide
    {
        if width - x >= 8
        {
            let words = cast([*] const u16, source) + x
            let mask  = cast #wrap(u8, ~bitmask(load(words)))
            target[x / 8] = Math.reverse(mask)
            x += 8
        }
    }

    while x < width
    {
        let count = Math.min(8_u64, width - x)
        var mask: u8
        for bit in count
        {
            #static if Wide
            {
                let black = cast([*] const u16, source)[x + bit] < 32768
            }
            else
            {
                let black = source[x + bit] < 128
            }

            if black
            {
                mask |= 0x80_u8 >> cast(u32, bit)
            }
        }

        target[x / 8] = mask
        x += count
    }
}

private func writeRows(buf: *ConcatBuffer, image: *const Image, kind: EncodeKind)
{
    const HeaderCapacity = 128_u64
    let width  = cast(u64, image.width)
    let height = cast(u64, image.height)
    let stride = cast(u64, image.rowStride)
    let pitch  = kind == .Bitmap ? (width + 7) / 8 : stride
    let bytes  = pitch * height
    let format = image.pixelFormat
    let wide   = format.bitDepth() == 16

    buf.grow(bytes + HeaderCapacity)
    writeHeader(buf, kind, image.width, image.height, format)
    let output = buf.reserveInPlace(bytes).buffer
    let pixels = image.pixels.storage()
    for y in height
    {
        let source = pixels + (height - 1 - y) * stride
        let target = output + y * pitch
        if kind == .Bitmap
        {
            if wide
            {
                writeBitmap!{true}(source, target, width)
            }
            else
            {
                writeBitmap!{false}(source, target, width)
            }
        }
        else if format == .BGR8
        {
            discard PackedPixel.swapRedBlue24Row(Swag.makeSlice(source, pitch), Swag.makeSlice(target, pitch))
        }
        else if format == .BGRA8
        {
            PackedPixel.swapRedBlue32(Swag.makeSlice(source, width * 4), Swag.makeSlice(target, width * 4))
        }
        else if wide and not Core.BIG_ENDIAN
        {
            Dpx.swapSampleBytes!{16}(Swag.makeSlice(source, (pitch / 2) * 2), Swag.makeSlice(target, (pitch / 2) * 2), pitch / 2)
        }
        else
        {
            Memory.copy(target, source, pitch)
        }
    }
}

internal impl IImageEncoder for Encoder
{
    mtd impl format()->ImageFormat
    {
        switch Kind
        {
        case .Auto:   return {"PNM - Portable AnyMap", ".pnm"}
        case .Bitmap: return {"PBM - Portable BitMap", ".pbm"}
        case .Gray:   return {"PGM - Portable GrayMap", ".pgm"}
        case .Color:  return {"PPM - Portable PixMap", ".ppm"}
        default:      return {"PAM - Portable Arbitrary Map", ".pam"}
        }
    }

    mtd impl encode(buf: *ConcatBuffer, image: Image, options: maybe any) fail
    {
        if options
        {
            fail BadParameterError{"binary Netpbm encoders do not take options"}
        }

        let kind = try chooseKind(Kind, image.pixelFormat)
        writeRows(buf, ref image, kind)
    }
}
