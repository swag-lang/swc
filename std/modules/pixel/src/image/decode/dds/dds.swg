//! Format: DirectDraw Surface decoder.
//! Supported: Mip levels, array layers, cube faces, and volume slices of legacy or DX10 DDS files; RGB/luminance integer pixels,
//!            RGBA 8/16-bit, packed, signed, and half/full-float D3D9 or DXGI pixels, and BC1 through BC7 compression.
//!            One-bit pixels, 8-bit palettes, packed YUY2 and UYVY chroma, and the RXGB layout of BC3 normal maps.
//!            Typeless DXGI formats that only have one reading, or that applications write for normalized pixels.
//!            Original BC1/BC2/BC3 extraction includes DXGI sRGB labels, the legacy DXT1 alpha
//!            flag, and straight/premultiplied alpha metadata. Unsigned BC4/BC5 and BC7 payload
//!            extraction is also supported, and so is BC6H, unsigned and signed.
//! Not supported: 4-bit palettes, integer formats without normalization, or packed RGBG and GRGB chroma. Signed
//!                BC4/BC5 and RXGB payloads are decoded, not extracted.
//! Role: This file validates DDS headers and exposes their base texture as a Pixel image.
//
#global #[Swag.StrictSafety]
#global namespace Dds

using Core, Core.Errors

const Magic         = 0x20534444_u32
const HeaderSize    = 128_u64
const PaletteBytes  = 1024_u64
const RxgbCode      = 0x42475852_u32
const PitchFlag     = 0x00000008_u32
const LinearFlag    = 0x00080000_u32
const PaletteFlag   = 0x00000020_u32
const FourCcFlag    = 0x00000004_u32
const RgbFlag       = 0x00000040_u32
const AlphaFlag     = 0x00000001_u32
const AlphaOnlyFlag = 0x00000002_u32
const LumaFlag      = 0x00020000_u32
const SignedFlag    = 0x00080000_u32

// Rows whose samples are not whole color fields.
private enum RowLayout: u8
{
    None
    Bilevel     // One bit per pixel, the first one in the highest bit.
    Palette     // One byte per pixel, after a table of 256 RGBA colors.
    Yuy2        // Two pixels sharing one chroma pair, in the order Y0 U Y1 V.
    Uyvy        // Two pixels sharing one chroma pair, in the order U Y0 V Y1.
}

private struct ChromaSurface
{
    layout: RowLayout
    offset, pitch: u64
}

private struct BlockSurface
{
    format: TextureBlocks.Format
    offset, length: u64
    alphaToRed: bool
}

internal struct Decoder
{
    bytes:  maybe [..] const u8
    frames: Array!{ImageFrameInfo}
}

func blockFormat(fourCc: u32)->TextureBlocks.Format
{
    switch fourCc
    {
    case 0x31545844:
        return .BC1     // DXT1

    case 0x32545844, 0x33545844:
        return .BC2     // DXT2, DXT3

    case 0x34545844, 0x35545844, RxgbCode:
        return .BC3     // DXT4, DXT5, RXGB

    case 0x31495441, 0x55344342:
        return .BC4     // ATI1, BC4U

    case 0x32495441, 0x55354342:
        return .BC5     // ATI2, BC5U

    case 0x53344342:
        return .BC4Signed     // BC4S

    case 0x53354342:
        return .BC5Signed     // BC5S
    }

    return .None
}

private func fourCcRowLayout(fourCc: u32)->RowLayout
{
    switch fourCc
    {
    case 0x20203147:
        return .Bilevel     // G1

    case 0x20203850:
        return .Palette     // P8

    case 0x32595559:
        return .Yuy2     // YUY2

    case 0x59565955:
        return .Uyvy     // UYVY

    default:
        return .None
    }
}

private func dxgiRowLayout(dxgi: u32)->RowLayout
{
    switch dxgi
    {
    case 66:  return .Bilevel
    case 107: return .Yuy2
    default:  return .None
    }
}

private func rowLayoutFormat(layout: RowLayout)->PixelFormat
{
    switch #complete layout
    {
    case .None:        unreachable
    case .Bilevel:     return .Gray8
    case .Palette:     return .RGBA8
    case .Yuy2, .Uyvy: return .RGB8
    }
}

private func rowLayoutBytes(layout: RowLayout, width: u64)->u64
{
    switch #complete layout
    {
    case .None:        unreachable
    case .Bilevel:     return (width + 7) / 8
    case .Palette:     return width
    case .Yuy2, .Uyvy: return (width + 1) / 2 * 4
    }
}

// Builds a refusal that names the FourCC when it is readable, and its value otherwise.
private func fourCcError(fourCc: u32)->UnsupportedFormatError
{
    var name: [4] u8
    for i in 4_u32
    {
        name[i] = Math.byteAt(fourCc, i)
        if name[i] < ' ' or name[i] > '~'
        {
            return {Errors.mkString(Format.toString("DDS pixel format code % is not supported", fourCc))}
        }
    }

    return {Errors.mkString(Format.toString("DDS pixel format '%' is not supported", cast(string, name)))}
}

// D3D9 used numeric FourCC fields for these uncompressed pixel formats.
private func legacyPackedFormat(fourCc: u32, format: *PixelFormat, packed: *PackedTexels.Layout)->bool
{
    switch fourCc
    {
    case 110:
        deref packed = .Signed16x4     // Q16W16V16U16

    case 36:
        deref format = .RGBA16     // A16B16G16R16

    case 111:
        deref format = .GrayF16     // R16F

    case 112:
        deref format = .GrayAlphaF16     // G16R16F

    case 113:
        deref format = .RGBAF16     // A16B16G16R16F

    case 114:
        deref format = .GrayF32     // R32F

    case 115:
        deref format = .GrayAlphaF32     // G32R32F

    case 116:
        deref format = .RGBAF32     // A32B32G32R32F

    default:
        return false
    }

    return true
}

// Bump maps of D3D9 store two or four signed channels.
private func legacySignedLayout(bits, redMask, greenMask, blueMask, alphaMask: u32)->PackedTexels.Layout
{
    if bits == 16 and redMask == 0xFF and greenMask == 0xFF00 and not blueMask
    {
        return .Signed8x2     // V8U8
    }

    if bits == 32 and redMask == 0xFFFF and greenMask == 0xFFFF_0000 and not blueMask
    {
        return .Signed16x2     // V16U16
    }

    if bits == 32 and
       redMask == 0xFF and
       greenMask == 0xFF00 and
       blueMask == 0xFF_0000 and
       alphaMask == 0xFF00_0000
    {
        return .Signed8x4     // Q8W8V8U8
    }

    return .None
}

func dxgiFormat(dxgi: u32, pixelFormat: *PixelFormat, blocks: *TextureBlocks.Format, packed: *PackedTexels.Layout)->bool
{
    switch dxgi
    {
    case 2:          deref pixelFormat = .RGBAF32
    case 6:          deref pixelFormat = .RGBF32
    case 10:         deref pixelFormat = .RGBAF16
    case 11:         deref pixelFormat = .RGBA16
    case 16:         deref pixelFormat = .GrayAlphaF32
    case 34:         deref pixelFormat = .GrayAlphaF16
    case 35:         deref pixelFormat = .GrayAlpha16
    case 27, 28, 29: deref pixelFormat = .RGBA8
    case 41:         deref pixelFormat = .GrayF32
    case 48, 49:     deref pixelFormat = .GrayAlpha8
    case 54:         deref pixelFormat = .GrayF16
    case 56:         deref pixelFormat = .Gray16
    case 60, 61:     deref pixelFormat = .Gray8
    case 70, 71, 72: deref blocks = .BC1
    case 73, 74, 75: deref blocks = .BC2
    case 76, 77, 78: deref blocks = .BC3
    case 79, 80:     deref blocks = .BC4
    case 82, 83:     deref blocks = .BC5
    case 95:         deref blocks = .BC6HUnsigned
    case 96:         deref blocks = .BC6HSigned
    case 97, 98, 99: deref blocks = .BC7
    case 87, 90, 91: deref pixelFormat = .BGRA8
    case 88, 92, 93: deref pixelFormat = .BGRA8
    case 81:         deref blocks = .BC4Signed
    case 84:         deref blocks = .BC5Signed
    case 13:         deref packed = .Signed16x4
    case 23, 24:     deref packed = .R10G10B10A2
    case 26:         deref packed = .R11G11B10Float
    case 31:         deref packed = .Signed8x4
    case 37:         deref packed = .Signed16x2
    case 51:         deref packed = .Signed8x2
    case 58:         deref packed = .Signed16
    case 63:         deref packed = .Signed8
    case 65:         deref packed = .Alpha8
    case 67:         deref packed = .R9G9B9E5
    case 85:         deref packed = .B5G6R5
    case 86:         deref packed = .B5G5R5A1
    case 115:        deref packed = .B4G4R4A4
    case 191:        deref packed = .A4B4G4R4
    default:         return false
    }

    return true
}

private struct MaskField
{
    mask:     u32
    shift:    u32
    limit:    u32
    fallback: u8
}

private func prepareField(mask: u32, fallback: u8)->MaskField
{
    if not mask
    {
        return {0, 0, 1, fallback}
    }

    let shift = Math.trailingZeros(mask)
    return {mask, shift, mask >> shift, fallback}
}

#[Swag.Inline]
private func maskToByte(value: u32, field: MaskField)->u8
{
    if not field.mask
    {
        return field.fallback
    }

    let sample = cast(u64, ((value & field.mask) >> field.shift))
    return cast(u8, ((sample * 255 + field.limit / 2) / field.limit))
}

private func isByteField(field: MaskField, bits: u32)->bool
{
    return not field.mask or (field.shift % 8 == 0 and field.shift < bits and field.mask == (255_u32 << field.shift))
}

private func decodeByteFieldsRow(source: [..] const u8, target: [..] u8, width, pixelBytes: u64, fields: *const ([4] MaskField), order, fallback: Math.Simd.U8x16)
{
    using Math.Simd
    let rowBytes = width * pixelBytes
    var x        = 0_u64
    var offset   = 0_u64
    while width - x >= 16 and rowBytes - offset >= 12 * pixelBytes + 16
    {
        let input  = source[offset until offset + 12 * pixelBytes + 16]
        let output = target[x * 4 until x * 4 + 64]
        Slice.storeAt(output, 0, shuffle(Slice.loadAt!{U8x16}(input, 0), order) | fallback)
        Slice.storeAt(output, 16, shuffle(Slice.loadAt!{U8x16}(input, 4 * pixelBytes), order) | fallback)
        Slice.storeAt(output, 32, shuffle(Slice.loadAt!{U8x16}(input, 8 * pixelBytes), order) | fallback)
        Slice.storeAt(output, 48, shuffle(Slice.loadAt!{U8x16}(input, 12 * pixelBytes), order) | fallback)
        x      += 16
        offset += 16 * pixelBytes
    }

    while width - x >= 4 and rowBytes - offset >= 16
    {
        Slice.storeAt(target, x * 4, shuffle(Slice.loadAt!{U8x16}(source, offset), order) | fallback)
        x      += 4
        offset += 4 * pixelBytes
    }

    while x < width
    {
        for channel in 4
        {
            let field = (deref fields)[channel]
            target[x * 4 + channel] = field.mask ? source[offset + field.shift / 8] : field.fallback
        }

        x      += 1
        offset += pixelBytes
    }
}

#[Swag.Inline]
private func scaleTenBit(samples: Math.Simd.U32x4)->Math.Simd.U32x4
{
    // Division by 1023 with round-to-nearest over the full ten-bit range.
    let biased = samples * 255_u32 + 512_u32
    return (biased + (biased >> 10)) >> 10
}

private func decodeRgb10Row(source: [..] const u8, target: [..] u8, width: u64, fields: *const ([4] MaskField), hasAlpha: bool)
{
    using Math.Simd
    let opaque = splat(0xFF00_0000_u32)
    var x      = 0_u64
    while width - x >= 4
    {
        let word  = Slice.loadAt!{U32x4}(source, x * 4)
        let red   = scaleTenBit((word >> 20) & 1023_u32)
        let green = scaleTenBit((word >> 10) & 1023_u32)
        let blue  = scaleTenBit(word & 1023_u32)
        let alpha = hasAlpha ? (((word >> 30) * 85_u32) << 24) : opaque
        Slice.storeAt(target, x * 4, red | (green << 8) | (blue << 16) | alpha)
        x += 4
    }

    for i in x until width
    {
        let word = Slice.loadAt!{u32}(source, i * 4)
        for channel in 4
        {
            target[i * 4 + channel] = maskToByte(word, (deref fields)[channel])
        }
    }
}

func decodeMasked(image: *Image, buffer: [..] const u8, offset, pitch: u64, bits: u32, redMask, greenMask, blueMask, alphaMask: u32, luminance: bool) fail
{
    let width      = cast(u64, image.width)
    let pixelBytes = cast(u64, (bits + 7)) / 8
    let rowBytes   = width * pixelBytes
    if pitch < rowBytes or cast(u64, image.height) > (buffer.count - offset) / pitch
    {
        fail InvalidFormatError{"DDS pixel rows are truncated"}
    }

    let fields: [4] MaskField = [prepareField(redMask, 0), prepareField(greenMask, 0), prepareField(blueMask, 0), prepareField(alphaMask, 255)]
    let rgb565 = not luminance and
                 bits == 16 and
                 redMask == 0xF800 and
                 greenMask == 0x07E0 and
                 blueMask == 0x1F and
                 not alphaMask
    let rgb10 = not luminance and
                bits == 32 and
                redMask == 0x3FF0_0000 and
                greenMask == 0x000F_FC00 and
                blueMask == 0x3FF and
                (not alphaMask or alphaMask == 0xC000_0000)
    let copyLuminance = luminance and
                        redMask == 255 and
                        ((bits == 8 and not alphaMask) or (bits == 16 and alphaMask == 0xFF00))
    var byteFields = not luminance
    for field in fields
    {
        byteFields = byteFields and isByteField(field, bits)
    }

    var orderBytes:    [16] u8
    var fallbackBytes: [16] u8
    if byteFields
    {
        for lane in 4
        {
            for channel in 4
            {
                let field = fields[channel]
                let index = lane * 4 + channel
                orderBytes[index]    = field.mask ? cast(u8, (lane * pixelBytes + field.shift / 8)) : 0x80
                fallbackBytes[index] = field.mask ? 0 : field.fallback
            }
        }
    }

    let order    = cast(Math.Simd.U8x16, orderBytes)
    let fallback = cast(Math.Simd.U8x16, fallbackBytes)
    for y in image.height
    {
        let first   = offset + cast(u64, y) * pitch
        let source  = buffer[first until first + rowBytes]
        let targetY = cast(u64, image.height - y - 1)
        let target  = image.pixels[targetY * cast(u64, image.rowStride) until (targetY + 1) * cast(u64, image.rowStride)]
        if copyLuminance
        {
            Slice.copy(target[0 until rowBytes], source)
            continue
        }

        if rgb565
        {
            PackedPixel.decodeRgb565ToRgbaRow(source, target, width)
            continue
        }

        if rgb10
        {
            decodeRgb10Row(source, target, width, ref fields, alphaMask != 0)
            continue
        }

        if byteFields
        {
            decodeByteFieldsRow(source, target, width, pixelBytes, ref fields, order, fallback)
            continue
        }

        for x in width
        {
            let texel  = source[x * pixelBytes until (x + 1) * pixelBytes]
            let output = target[x * image.bytesPerPixel until (x + 1) * image.bytesPerPixel]
            var value  = 0_u32
            for byte in pixelBytes
            {
                value |= cast(u32, texel[byte]) << (byte * 8)
            }

            output[0] = maskToByte(value, fields[0])
            if luminance
            {
                if image.pixelFormat == .GrayAlpha8
                {
                    output[1] = maskToByte(value, fields[3])
                }
            }
            else
            {
                output[1] = maskToByte(value, fields[1])
                output[2] = maskToByte(value, fields[2])
                output[3] = maskToByte(value, fields[3])
            }
        }
    }
}

private func decodeBilevelRows(image: *Image, source: [..] const u8, pitch: u64)
{
    let width = cast(u64, image.width)
    for y in cast(u64, image.height)
    {
        let row    = source[y * pitch to]
        let target = image.pixels[(cast(u64, image.height) - y - 1) * cast(u64, image.rowStride) until ((cast(u64, image.height) - y - 1) + 1) * cast(u64, image.rowStride)]
        for x in width
        {
            target[x] = (row[x / 8] & (0x80_u8 >> cast(u32, x % 8))) ? 255 : 0
        }
    }
}

private func decodePaletteRows(image: *Image, palette, source: [..] const u8, pitch: u64)
{
    let width = cast(u64, image.width)
    for y in cast(u64, image.height)
    {
        let row    = source[y * pitch to]
        let target = image.pixels[(cast(u64, image.height) - y - 1) * cast(u64, image.rowStride) until ((cast(u64, image.height) - y - 1) + 1) * cast(u64, image.rowStride)]
        for x in width
        {
            Slice.storeAt(target, x * 4, Slice.loadAt!{u32}(palette, cast(u64, row[x]) * 4))
        }
    }
}

// Separates the packed samples into planes, which the shared 4:2:2 conversion reads.
private func decodePackedChroma(image: *Image, source: [..] const u8, pitch: u64, lumaFirst: bool, placement: Swag.ComputePlacement) fail
{
    let width      = cast(u64, image.width)
    let height     = cast(u64, image.height)
    let pairs      = (width + 1) / 2
    let lumaByte   = lumaFirst ? 0_u64 : 1_u64
    let chromaByte = 1 - lumaByte

    var planes: Array!{u8}
    planes.resize(pairs * 4 * height)
    let area  = pairs * height
    let luma  = planes[0 until area * 2]
    let blueD = planes[area * 2 until area * 3]
    let redD  = planes[area * 3 until area * 4]
    for y in height
    {
        let row = source[y * pitch until y * pitch + pairs * 4]
        for pair in pairs
        {
            let samples = row[pair * 4 until pair * 4 + 4]
            let target  = y * pairs + pair
            luma[target * 2]     = samples[lumaByte]
            luma[target * 2 + 1] = samples[lumaByte + 2]
            blueD[target]        = samples[chromaByte]
            redD[target]         = samples[chromaByte + 2]
        }
    }

    let view = YuvPlanarView{
        luma: luma,
        chromaB: blueD,
        chromaR: redD,
        lumaStride: pairs * 2,
        chromaStride: pairs,
        width: image.width,
        height: image.height,
        fullHeightChroma: true}
    discard try view.convertToRgb(image, placement)
}

// RXGB normal maps store red in the alpha block, which is the most precise one.
private func moveAlphaToRed(image: *Image)
{
    let pixels = image.pixels.toSlice()
    for i in cast(u64, image.width) * cast(u64, image.height)
    {
        pixels[i * 4]     = pixels[i * 4 + 3]
        pixels[i * 4 + 3] = 255
    }
}

func copyRows(image: *Image, buffer: [..] const u8, offset, pitch: u64, forceOpaqueAlpha: bool) fail
{
    let rowBytes = cast(u64, image.rowStride)
    if pitch < rowBytes or cast(u64, image.height) > (buffer.count - offset) / pitch
    {
        fail InvalidFormatError{"DDS pixel rows are truncated"}
    }

    for y in image.height
    {
        let targetY = cast(u64, image.height - y - 1)
        let target  = image.pixels[targetY * cast(u64, image.rowStride) until (targetY + 1) * cast(u64, image.rowStride)]
        let first   = offset + cast(u64, y) * pitch
        let source  = buffer[first until first + rowBytes]
        if not forceOpaqueAlpha
        {
            Slice.copy(target, source)
            continue
        }

        using Math.Simd
        let width = cast(u64, image.width)
        var x     = 0_u64
        while width - x >= 4
        {
            Slice.storeAt(target, x * 4, Slice.loadAt!{U32x4}(source, x * 4) | 0xFF000000_u32)
            x += 4
        }

        for i in x until width
        {
            Slice.storeAt(target, i * 4, Slice.loadAt!{u32}(source, i * 4) | 0xFF000000_u32)
        }
    }
}

impl Decoder
{
    private mtd readSurface(buffer: [..] const u8, options: DecodeOptions, selected: u32 = 0, collect = false, compressedTarget: maybe *CompressedTextureSource = null, compressedReady: maybe *bool = null, chroma: maybe *ChromaSurface = null, blockSurface: maybe *BlockSurface = null)->Image fail
        where ends .frames
        where ends compressedTarget.blocks
    {
        if compressedReady
        {
            deref compressedReady = false
        }

        if buffer.count < HeaderSize or Math.readLittleEndian!{u32}(buffer, 0) != Magic
        {
            fail InvalidFormatError{"DDS signature or header is truncated"}
        }

        if Math.readLittleEndian!{u32}(buffer, 4) != 124 or Math.readLittleEndian!{u32}(buffer, 76) != 32
        {
            fail InvalidFormatError{"DDS header sizes are invalid"}
        }

        var height = Math.readLittleEndian!{u32}(buffer, 12)
        var width  = Math.readLittleEndian!{u32}(buffer, 16)
        if width == 0 or
           height == 0 or
           width > cast(u32, Swag.S32.Max) or
           height > cast(u32, Swag.S32.Max)
        {
            fail UnsupportedFormatError{"DDS dimensions exceed the image limits"}
        }

        let pfFlags   = Math.readLittleEndian!{u32}(buffer, 80)
        let fourCc    = Math.readLittleEndian!{u32}(buffer, 84)
        let bits      = Math.readLittleEndian!{u32}(buffer, 88)
        var redMask   = Math.readLittleEndian!{u32}(buffer, 92)
        var greenMask = Math.readLittleEndian!{u32}(buffer, 96)
        var blueMask  = Math.readLittleEndian!{u32}(buffer, 100)
        var alphaMask = Math.readLittleEndian!{u32}(buffer, 104)
        if (pfFlags & AlphaFlag) == 0
        {
            alphaMask = 0
        }

        // Some writers set the masks of 32-bit pixels whatever the depth is.
        if bits and bits < 32
        {
            let pixelMask = (1_u32 << bits) - 1
            redMask   &= pixelMask
            greenMask &= pixelMask
            blueMask  &= pixelMask
            alphaMask &= pixelMask
            if (pfFlags & LumaFlag) != 0 and not redMask
            {
                redMask = pixelMask & ~alphaMask
            }
        }

        var offset    = HeaderSize
        var format    = PixelFormat.RGBA8
        var blocks:           TextureBlocks.Format
        var packed:           PackedTexels.Layout
        var rows:             RowLayout
        var isSrgb:           bool
        var hasAlpha:         bool
        var directCopy:       bool
        var forceOpaqueAlpha: bool
        var alphaMode = AlphaMode.Straight
        let caps2     = Math.readLittleEndian!{u32}(buffer, 112)
        var layers    = 1_u32
        var faces:            Array!{u32}
        var depth     = (caps2 & 0x200000) ? Math.readLittleEndian!{u32}(buffer, 24) : 1_u32
        if caps2 & 0x200
        {
            for face in 6_u32 where caps2 & (0x400_u32 << face)
            {
                faces.add(face)
            }

            if not faces.count
            {
                fail InvalidFormatError{"DDS cubemap declares no faces"}
            }
        }
        else
        {
            faces.add(0)
        }

        if pfFlags & FourCcFlag
        {
            if fourCc == 0x30315844     // DX10
            {
                if buffer.count < 148
                {
                    fail InvalidFormatError{"DDS DX10 header is truncated"}
                }

                let dxgi      = Math.readLittleEndian!{u32}(buffer, 128)
                var dimension = Math.readLittleEndian!{u32}(buffer, 132)
                if not dimension
                {
                    dimension = 3     // Some writers leave the dimension of a plain texture unset.
                }

                if dimension < 2 or dimension > 4
                {
                    fail InvalidFormatError{"DDS texture dimension is invalid"}
                }

                // Zero stands for a texture that is not an array.
                let arraySize = Math.max(Math.readLittleEndian!{u32}(buffer, 140), 1_u32)

                layers = arraySize
                depth  = dimension == 4 ? Math.readLittleEndian!{u32}(buffer, 24) : 1
                if dimension == 4 and arraySize != 1
                {
                    fail InvalidFormatError{"DDS volume texture cannot be an array"}
                }

                if dimension == 2 and height != 1
                {
                    fail InvalidFormatError{"DDS one-dimensional texture has multiple rows"}
                }

                faces.clear()
                if Math.readLittleEndian!{u32}(buffer, 136) & 4
                {
                    if dimension != 3 or width != height
                    {
                        fail InvalidFormatError{"DDS cubemap dimensions are invalid"}
                    }

                    for face in 6_u32
                    {
                        faces.add(face)
                    }
                }
                else
                {
                    faces.add(0)
                }

                rows = dxgiRowLayout(dxgi)
                if rows == .None and not dxgiFormat(dxgi, ref format, ref blocks, ref packed)
                {
                    fail UnsupportedFormatError{Errors.mkString(Format.toString("DDS DXGI pixel format % is not supported", dxgi))}
                }

                isSrgb   = dxgi == 72 or dxgi == 75 or dxgi == 78 or dxgi == 99
                hasAlpha = blocks == .BC1 or blocks == .BC2 or blocks == .BC3 or blocks == .BC7

                let mode = Math.readLittleEndian!{u32}(buffer, 144) & 7
                if mode == 2 and hasAlpha
                {
                    alphaMode = .Premultiplied
                }

                forceOpaqueAlpha = dxgi == 88 or dxgi == 92 or dxgi == 93
                directCopy       = blocks == .None and rows == .None
                offset           = 148
            }
            else
            {
                blocks   = blockFormat(fourCc)
                rows     = fourCcRowLayout(fourCc)
                hasAlpha = blocks == .BC2 or
                           (blocks == .BC3 and fourCc != RxgbCode) or
                           (blocks == .BC1 and (pfFlags & AlphaFlag) != 0)
                if blocks == .None and rows == .None
                {
                    if not legacyPackedFormat(fourCc, ref format, ref packed)
                    {
                        fail fourCcError(fourCc)
                    }

                    directCopy = true
                }

                if fourCc == 0x32545844 or fourCc == 0x34545844
                {
                    alphaMode = .Premultiplied
                }
            }
        }
        else if pfFlags & SignedFlag
        {
            packed     = legacySignedLayout(bits, redMask, greenMask, blueMask, Math.readLittleEndian!{u32}(buffer, 104))
            directCopy = true
            if packed == .None
            {
                fail UnsupportedFormatError{"DDS signed pixel layout is not supported"}
            }
        }
        else if pfFlags & PaletteFlag
        {
            rows = .Palette
        }
        else if (pfFlags & (AlphaOnlyFlag | RgbFlag | LumaFlag)) == AlphaOnlyFlag and bits == 8
        {
            packed     = .Alpha8
            directCopy = true
        }
        else if pfFlags & LumaFlag
        {
            if bits != 8 and bits != 16
            {
                fail UnsupportedFormatError{"DDS luminance depth is not supported"}
            }

            format = alphaMask ? .GrayAlpha8 : .Gray8
        }
        else if pfFlags & RgbFlag
        {
            if bits != 8 and bits != 16 and bits != 24 and bits != 32
            {
                fail UnsupportedFormatError{"DDS RGB depth is not supported"}
            }

            format = .RGBA8
        }
        else
        {
            fail UnsupportedFormatError{"DDS pixel format is not RGB, luminance, or block compressed"}
        }

        if blocks != .None
        {
            format = TextureBlocks.decodedFormat(blocks)
        }
        else if packed != .None
        {
            format = PackedTexels.decodedFormat(packed)
        }
        else if rows != .None
        {
            format = rowLayoutFormat(rows)
        }

        // One table serves every image of the file.
        let paletteOffset = offset
        if rows == .Palette
        {
            if buffer.count - offset < PaletteBytes
            {
                fail InvalidFormatError{"DDS palette is truncated"}
            }

            offset += PaletteBytes
        }

        if not depth or (depth > 1 and faces.count != 1)
        {
            fail InvalidFormatError{"DDS volume depth is invalid"}
        }

        let declaredLevels = Math.max(Math.readLittleEndian!{u32}(buffer, 28), 1_u32)
        if declaredLevels > 32
        {
            fail InvalidFormatError{"DDS mip count exceeds its dimensions"}
        }

        // Some writers count one level after the single pixel that ends the chain.
        let largestSide = Math.max(width, height, depth)
        let levels      = Math.min(declaredLevels, 32 - Math.leadingZeros(largestSide))

        try options.checkFrameCount(cast(u64, layers) * faces.count * levels)

        // The field holds the byte count of the whole image when the header says so.
        let headerFlags = Math.readLittleEndian!{u32}(buffer, 8)
        let topPitch    = (headerFlags & (PitchFlag | LinearFlag)) == LinearFlag ? 0_u64 : cast(u64, Math.readLittleEndian!{u32}(buffer, 20))
        let topImages   = cast(u64, layers) * faces.count * depth

        let baseWidth  = width
        let baseHeight = height
        var cursor     = offset
        var current    = 0_u64
        var selectedPitch:  u64
        var selectedLength: u64
        var selectedFrame:  ImageFrameInfo
        if collect
        {
            .frames.clear()
        }

        for layer in layers
        {
            for face in faces
            {
                for level in levels
                {
                    let frameWidth  = Math.max(baseWidth >> level, 1_u32)
                    let frameHeight = Math.max(baseHeight >> level, 1_u32)
                    let slices      = Math.max(depth >> level, 1_u32)
                    try options.checkFrameCount(current + slices)
                    try options.checkImage(cast(s32, frameWidth), cast(s32, frameHeight), format)

                    var pitch: u64
                    if rows != .None
                    {
                        pitch = rowLayoutBytes(rows, frameWidth)
                    }
                    else if packed != .None
                    {
                        pitch = cast(u64, frameWidth) * PackedTexels.texelBytes(packed)
                    }
                    else
                    {
                        pitch = (cast(u64, frameWidth) * (directCopy ? format.bitsPerPixel() : bits) + 7) / 8
                    }

                    // Many writers declare a pitch that their rows do not follow.
                    if level == 0 and
                       topPitch > pitch and
                       topPitch * frameHeight <= (buffer.count - offset) / topImages
                    {
                        pitch = topPitch
                    }

                    let length = blocks != .None ? TextureBlocks.encodedBytes(blocks, frameWidth, frameHeight) : pitch * frameHeight

                    // Some files keep the mip count of a chain that they do not store.
                    if level != 0 and
                       layers == 1 and
                       faces.count == 1 and
                       length > (buffer.count - cursor) / slices
                    {
                        break
                    }

                    for slice in slices
                    {
                        if cursor > buffer.count or length > buffer.count - cursor
                        {
                            fail InvalidFormatError{"DDS texture subresource is truncated"}
                        }

                        let frame = ImageFrameInfo{kind: .Texture, width: cast(s32, frameWidth), height: cast(s32, frameHeight), pixelFormat: format, layer: layer, face: face, level: level, depthSlice: slice}
                        if current == selected
                        {
                            width          = frameWidth
                            height         = frameHeight
                            offset         = cursor
                            selectedPitch  = pitch
                            selectedLength = length
                            selectedFrame  = frame
                        }

                        if collect
                        {
                            .frames.add(frame)
                        }

                        cursor  += length
                        current += 1
                    }
                }
            }
        }

        if selected >= current
        {
            fail InvalidFormatError{"DDS image index is out of range"}
        }

        var result: #returntype
        result.init(cast(s32, width), cast(s32, height), format, alphaMode)
        result.setColorEncoding(blocks != .None ? TextureBlocks.colorEncoding(blocks) :
                                packed != .None ? PackedTexels.colorEncoding(packed) :
                                format.isFloat() ? .Linear : .Unspecified)
        if compressedTarget and compressedReady
        {
            var compressedFormat: CompressedTextureFormat
            if fourCc != RxgbCode and TextureFile.compressedFormat(blocks, ref compressedFormat)
            {
                try compressedTarget.initialize(compressedFormat,
                                                selectedFrame,
                                                isSrgb,
                                                hasAlpha,
                                                alphaMode,
                                                true,
                                                buffer[offset until offset + selectedLength],
                                                colorEncoding: result.colorEncoding)
                deref compressedReady = true
            }

            return result
        }

        if not options.decodePixels
        {
            return result
        }

        if rows == .Yuy2 or rows == .Uyvy
        {
            deref unwrap chroma = {rows, offset, selectedPitch}
            return result
        }

        if blocks != .None
        {
            deref unwrap blockSurface = {blocks, offset, selectedLength, fourCc == RxgbCode}
            return result
        }

        result.allocPixels()

        if packed != .None
        {
            if selectedPitch * height > buffer.count - offset
            {
                fail InvalidFormatError{"DDS pixel rows are truncated"}
            }

            PackedTexels.unpack(ref result, buffer[offset to], selectedPitch, packed, true)
        }
        else if rows != .None
        {
            // The walk over the subresources checked that these rows lie in the file.
            let source = buffer[offset to]
            switch #complete rows
            {
            case .None, .Yuy2, .Uyvy: unreachable
            case .Bilevel: decodeBilevelRows(ref result, source, selectedPitch)
            case .Palette: decodePaletteRows(ref result, buffer[paletteOffset until paletteOffset + 1024], source, selectedPitch)
            }
        }
        else if directCopy
        {
            try copyRows(ref result, buffer, offset, selectedPitch, forceOpaqueAlpha)
        }
        else
        {
            try decodeMasked(ref result, buffer, offset, selectedPitch, bits, redMask, greenMask, blueMask, alphaMask, (pfFlags & LumaFlag) != 0)
        }

        return result
    }
    private mtd decodeSurface(buffer: [..] const u8, options: DecodeOptions, selected: u32 = 0)->Image fail
        where ends .frames
        where waits
    {
        var chroma: ChromaSurface
        var blocks: BlockSurface
        var result = try .readSurface(buffer, options, selected, chroma: ref chroma, blockSurface: ref blocks)
        if chroma.layout != .None
        {
            result.allocPixels()
            try decodePackedChroma(ref result, buffer[chroma.offset to], chroma.pitch, chroma.layout == .Yuy2, options.yuvPlacement)
        }
        else if blocks.format != .None
        {
            if options.blockPlacement == .Gpu
            {
                discard try TextureBlocks.checkBlockDecodeGpu(ref result, blocks.length, blocks.format)
            }

            result.allocPixels()
            let source = buffer[blocks.offset until blocks.offset + blocks.length]
            discard try TextureBlocks.decode(ref result, source, blocks.format, options.blockPlacement)
            if blocks.alphaToRed
            {
                moveAlphaToRed(ref result)
            }
        }

        return result
    }
}

impl IImageDecoder for Decoder
{
    mtd impl format()->ImageFormat => {"DDS - DirectDraw Surface", ".dds"}

    mtd impl decode(buffer: [..] const u8, options: DecodeOptions)->Image fail
        where ends .frames
    {
        return try .decodeSurface(buffer, options)
    }
}

impl IImageSetDecoder for Decoder
{
    mtd impl open(buffer: [..] const u8, options: DecodeOptions)->ImageSetInfo fail
        where ends .frames
        where .bytes keeps buffer
    {
        .bytes = buffer
        var probeOptions = options
        probeOptions.decodePixels = false
        discard try .readSurface(buffer, probeOptions, collect: true)
        var result: #returntype
        result.frames = .frames
        return result
    }

    mtd impl readFrame(index: u32, options: DecodeOptions)->Image fail
        where ends .frames
    {
        return try .decodeSurface(unwrap .bytes, options, index)
    }
}

impl IImageCompressedTextureDecoder for Decoder
{
    mtd impl readCompressed(target: *CompressedTextureSource, buffer: [..] const u8, index: u32, _: ImageFrameInfo, options: DecodeOptions)->bool fail
        where ends .frames
        where ends target.blocks
    {
        var probeOptions = options
        probeOptions.decodePixels = false
        var available: bool
        discard try .readSurface(buffer, probeOptions, index, compressedTarget: target, compressedReady: ref available)
        return available
    }
}
