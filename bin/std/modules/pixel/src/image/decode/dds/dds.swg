//! Format: DirectDraw Surface decoder.
//! Supported: Mip levels, array layers, cube faces, and volume slices of legacy or DX10 DDS files; RGB/luminance integer pixels,
//!            RGBA 8/16-bit, packed, signed, and half/full-float D3D9 or DXGI pixels, and BC1 through BC7 compression.
//!            Original BC1/BC2/BC3 extraction includes DXGI sRGB labels, the legacy DXT1 alpha
//!            flag, and straight/premultiplied alpha metadata. Unsigned BC4/BC5 and BC7 payload
//!            extraction is also supported, and so is BC6H, unsigned and signed.
//! Not supported: Palette data, integer formats without normalization, or packed chroma. Signed BC4/BC5
//!                payloads are decoded, not extracted.
//! Role: This file validates DDS headers and exposes their base texture as a Pixel image.
//
#global namespace Dds

using Core, Core.Errors

const Magic         = 0x20534444_u32
const HeaderSize    = 128_u64
const FourCcFlag    = 0x00000004_u32
const RgbFlag       = 0x00000040_u32
const AlphaFlag     = 0x00000001_u32
const AlphaOnlyFlag = 0x00000002_u32
const LumaFlag      = 0x00020000_u32
const SignedFlag    = 0x00080000_u32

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

    case 0x34545844, 0x35545844:
        return .BC3     // DXT4, DXT5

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
    case 2:      deref pixelFormat = .RGBAF32
    case 6:      deref pixelFormat = .RGBF32
    case 10:     deref pixelFormat = .RGBAF16
    case 11:     deref pixelFormat = .RGBA16
    case 16:     deref pixelFormat = .GrayAlphaF32
    case 34:     deref pixelFormat = .GrayAlphaF16
    case 35:     deref pixelFormat = .GrayAlpha16
    case 28, 29: deref pixelFormat = .RGBA8
    case 41:     deref pixelFormat = .GrayF32
    case 49:     deref pixelFormat = .GrayAlpha8
    case 54:     deref pixelFormat = .GrayF16
    case 56:     deref pixelFormat = .Gray16
    case 61:     deref pixelFormat = .Gray8
    case 71, 72: deref blocks = .BC1
    case 74, 75: deref blocks = .BC2
    case 77, 78: deref blocks = .BC3
    case 80:     deref blocks = .BC4
    case 83:     deref blocks = .BC5
    case 95:     deref blocks = .BC6HUnsigned
    case 96:     deref blocks = .BC6HSigned
    case 98, 99: deref blocks = .BC7
    case 87, 91: deref pixelFormat = .BGRA8
    case 88, 93: deref pixelFormat = .BGRA8
    case 81:     deref blocks = .BC4Signed
    case 84:     deref blocks = .BC5Signed
    case 13:     deref packed = .Signed16x4
    case 24:     deref packed = .R10G10B10A2
    case 26:     deref packed = .R11G11B10Float
    case 31:     deref packed = .Signed8x4
    case 37:     deref packed = .Signed16x2
    case 51:     deref packed = .Signed8x2
    case 58:     deref packed = .Signed16
    case 63:     deref packed = .Signed8
    case 65:     deref packed = .Alpha8
    case 67:     deref packed = .R9G9B9E5
    case 85:     deref packed = .B5G6R5
    case 86:     deref packed = .B5G5R5A1
    case 115:    deref packed = .B4G4R4A4
    case 191:    deref packed = .A4B4G4R4
    default:     return false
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
    let bits  = Math.countOnes(mask)
    let limit = bits == 32 ? Swag.U32.Max : (1_u32 << bits) - 1
    return {mask, shift, limit, fallback}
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

private func decodeByteFieldsRow(source: [*] const u8, target: [*] u8, width, pixelBytes: u64, fields: *const ([4] MaskField), order, fallback: Math.Simd.U8x16)
{
    using Math.Simd
    let rowBytes = width * pixelBytes
    var x        = 0_u64
    var offset   = 0_u64
    while width - x >= 4 and rowBytes - offset >= 16
    {
        store(target + x * 4, shuffle(load(source + offset), order) | fallback)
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

private func decodeRgb10Row(source: [*] const u8, target: [*] u8, width: u64, fields: *const ([4] MaskField), hasAlpha: bool)
{
    using Math.Simd
    let input  = cast([*] const u32, source)
    let output = cast([*] u32, target)
    let opaque = splat(0xFF00_0000_u32)
    var x      = 0_u64
    while width - x >= 4
    {
        let word  = load(input + x)
        let red   = scaleTenBit((word >> 20) & 1023_u32)
        let green = scaleTenBit((word >> 10) & 1023_u32)
        let blue  = scaleTenBit(word & 1023_u32)
        let alpha = hasAlpha ? (((word >> 30) * 85_u32) << 24) : opaque
        store(output + x, red | (green << 8) | (blue << 16) | alpha)
        x += 4
    }

    for i in x until width
    {
        let word = input[i]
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
        var source  = buffer.buffer + offset + cast(u64, y) * pitch
        let targetY = image.height - y - 1
        var target  = image.pixels.storage() + cast(u64, targetY) * cast(u64, image.rowStride)
        if copyLuminance
        {
            Memory.copy(target, source, rowBytes)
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

        for width
        {
            var value = 0_u32
            for byte in pixelBytes
            {
                value |= cast(u32, source[byte]) << (byte * 8)
            }

            target[0] = maskToByte(value, fields[0])
            if luminance
            {
                if image.pixelFormat == .GrayAlpha8
                {
                    target[1] = maskToByte(value, fields[3])
                }
            }
            else
            {
                target[1] = maskToByte(value, fields[1])
                target[2] = maskToByte(value, fields[2])
                target[3] = maskToByte(value, fields[3])
            }

            source += pixelBytes
            target += image.bytesPerPixel
        }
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
        let targetY = image.height - y - 1
        let target  = image.pixels.storage() + cast(u64, targetY) * cast(u64, image.rowStride)
        let source  = buffer.buffer + offset + cast(u64, y) * pitch
        if not forceOpaqueAlpha
        {
            Memory.copy(target, source, rowBytes)
            continue
        }

        using Math.Simd
        let width  = cast(u64, image.width)
        let input  = cast([*] const u32, source)
        let output = cast([*] u32, target)
        var x      = 0_u64
        while width - x >= 4
        {
            store(output + x, load(input + x) | 0xFF000000_u32)
            x += 4
        }

        for i in x until width
        {
            output[i] = input[i] | 0xFF000000_u32
        }
    }
}

impl Decoder
{
    mtd decodeSurface(buffer: [..] const u8, options: DecodeOptions, selected: u32 = 0, collect = false, compressedTarget: maybe *CompressedTextureSource = null, compressedReady: maybe *bool = null)->Image fail
    {
        if compressedReady
        {
            deref compressedReady = false
        }

        if buffer.count < HeaderSize or Math.readLittleEndian!{u32}(buffer.buffer) != Magic
        {
            fail InvalidFormatError{"DDS signature or header is truncated"}
        }

        if Math.readLittleEndian!{u32}(buffer.buffer + 4) != 124 or Math.readLittleEndian!{u32}(buffer.buffer + 76) != 32
        {
            fail InvalidFormatError{"DDS header sizes are invalid"}
        }

        var height = Math.readLittleEndian!{u32}(buffer.buffer + 12)
        var width  = Math.readLittleEndian!{u32}(buffer.buffer + 16)
        if width == 0 or
           height == 0 or
           width > cast(u32, Swag.S32.Max) or
           height > cast(u32, Swag.S32.Max)
        {
            fail UnsupportedFormatError{"DDS dimensions exceed the image limits"}
        }

        let pfFlags   = Math.readLittleEndian!{u32}(buffer.buffer + 80)
        let fourCc    = Math.readLittleEndian!{u32}(buffer.buffer + 84)
        let bits      = Math.readLittleEndian!{u32}(buffer.buffer + 88)
        let redMask   = Math.readLittleEndian!{u32}(buffer.buffer + 92)
        let greenMask = Math.readLittleEndian!{u32}(buffer.buffer + 96)
        let blueMask  = Math.readLittleEndian!{u32}(buffer.buffer + 100)
        var alphaMask = Math.readLittleEndian!{u32}(buffer.buffer + 104)
        if (pfFlags & AlphaFlag) == 0
        {
            alphaMask = 0
        }

        var offset    = HeaderSize
        var format    = PixelFormat.RGBA8
        var blocks:           TextureBlocks.Format
        var packed:           PackedTexels.Layout
        var isSrgb:           bool
        var hasAlpha:         bool
        var directCopy:       bool
        var forceOpaqueAlpha: bool
        var alphaMode = AlphaMode.Straight
        let caps2     = Math.readLittleEndian!{u32}(buffer.buffer + 112)
        var layers    = 1_u32
        var faces:            Array!{u32}
        var depth     = (caps2 & 0x200000) ? Math.readLittleEndian!{u32}(buffer.buffer + 24) : 1_u32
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

                let dxgi      = Math.readLittleEndian!{u32}(buffer.buffer + 128)
                let dimension = Math.readLittleEndian!{u32}(buffer.buffer + 132)
                let arraySize = Math.readLittleEndian!{u32}(buffer.buffer + 140)
                if dimension < 2 or dimension > 4 or arraySize == 0
                {
                    fail InvalidFormatError{"DDS texture dimension or array size is invalid"}
                }

                layers = arraySize
                depth  = dimension == 4 ? Math.readLittleEndian!{u32}(buffer.buffer + 24) : 1
                if dimension == 4 and arraySize != 1
                {
                    fail InvalidFormatError{"DDS volume texture cannot be an array"}
                }

                if dimension == 2 and height != 1
                {
                    fail InvalidFormatError{"DDS one-dimensional texture has multiple rows"}
                }

                faces.clear()
                if Math.readLittleEndian!{u32}(buffer.buffer + 136) & 4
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

                if not dxgiFormat(dxgi, ref format, ref blocks, ref packed)
                {
                    fail UnsupportedFormatError{"DDS DXGI pixel format is not supported"}
                }

                isSrgb   = dxgi == 72 or dxgi == 75 or dxgi == 78 or dxgi == 99
                hasAlpha = blocks == .BC1 or blocks == .BC2 or blocks == .BC3 or blocks == .BC7

                let mode = Math.readLittleEndian!{u32}(buffer.buffer + 144) & 7
                if mode == 2 and hasAlpha
                {
                    alphaMode = .Premultiplied
                }

                forceOpaqueAlpha = dxgi == 88 or dxgi == 93
                directCopy       = blocks == .None
                offset           = 148
            }
            else
            {
                blocks   = blockFormat(fourCc)
                hasAlpha = blocks == .BC2 or blocks == .BC3 or (blocks == .BC1 and (pfFlags & AlphaFlag) != 0)
                if blocks == .None
                {
                    if not legacyPackedFormat(fourCc, ref format, ref packed)
                    {
                        fail UnsupportedFormatError{"DDS FourCC pixel format is not supported"}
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
            packed     = legacySignedLayout(bits, redMask, greenMask, blueMask, Math.readLittleEndian!{u32}(buffer.buffer + 104))
            directCopy = true
            if packed == .None
            {
                fail UnsupportedFormatError{"DDS signed pixel layout is not supported"}
            }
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

        if not depth or (depth > 1 and faces.count != 1)
        {
            fail InvalidFormatError{"DDS volume depth is invalid"}
        }

        let levels = Math.max(Math.readLittleEndian!{u32}(buffer.buffer + 28), 1_u32)
        if levels > 32
        {
            fail InvalidFormatError{"DDS mip count exceeds its dimensions"}
        }

        try options.checkFrameCount(cast(u64, layers) * faces.count * levels)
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
                    let rowBytes      = packed != .None ? cast(u64, frameWidth) * PackedTexels.texelBytes(packed) : directCopy ? cast(u64, frameWidth) * format.bitsPerPixel() / 8 : (cast(u64, frameWidth) * bits + 7) / 8
                    let declaredPitch = level == 0 ? cast(u64, Math.readLittleEndian!{u32}(buffer.buffer + 20)) : 0
                    let pitch         = Math.max(rowBytes, declaredPitch)
                    let length        = blocks != .None ? TextureBlocks.encodedBytes(blocks, frameWidth, frameHeight) : pitch * frameHeight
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
        if compressedTarget and compressedReady
        {
            if blocks == .BC1 or
               blocks == .BC2 or
               blocks == .BC3 or
               blocks == .BC4 or
               blocks == .BC5 or
               blocks == .BC6HUnsigned or
               blocks == .BC6HSigned or
               blocks == .BC7
            {
                var compressedFormat: CompressedTextureFormat
                switch #complete blocks
                {
                case .None, .UASTC, .ASTC4x4, .ETC2RGB, .ETC2RGBA,
                     .BC4Signed, .BC5Signed, .ETC2PunchThrough, .EacR11,
                     .EacR11Signed, .EacRg11, .EacRg11Signed, .ASTC, .AstcHdr:
                    unreachable

                case .BC6HUnsigned: compressedFormat = .BC6HUnsigned
                case .BC6HSigned:   compressedFormat = .BC6HSigned
                case .BC1:          compressedFormat = .BC1
                case .BC2:          compressedFormat = .BC2
                case .BC3:          compressedFormat = .BC3
                case .BC4:          compressedFormat = .BC4
                case .BC5:          compressedFormat = .BC5
                case .BC7:          compressedFormat = .BC7
                }

                try compressedTarget.initialize(compressedFormat,
                                                selectedFrame,
                                                isSrgb,
                                                hasAlpha,
                                                alphaMode,
                                                true,
                                                buffer[offset until offset + selectedLength])
                deref compressedReady = true
            }

            return result
        }

        if not options.decodePixels
        {
            return result
        }

        result.allocPixels()

        if blocks != .None
        {
            try TextureBlocks.decode(ref result, buffer[offset until offset + selectedLength], blocks)
        }
        else if packed != .None
        {
            if selectedPitch * height > buffer.count - offset
            {
                fail InvalidFormatError{"DDS pixel rows are truncated"}
            }

            PackedTexels.unpack(ref result, buffer.buffer + offset, selectedPitch, packed, true)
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
}

impl IImageDecoder for Decoder
{
    mtd impl format()->ImageFormat => {"DDS - DirectDraw Surface", ".dds"}
    mtd impl decode(buffer: [..] const u8, options: DecodeOptions)->Image fail => try .decodeSurface(buffer, options)
}

impl IImageSetDecoder for Decoder
{
    mtd impl open(buffer: [..] const u8, options: DecodeOptions)->ImageSetInfo fail
    {
        .bytes = buffer
        var probeOptions = options
        probeOptions.decodePixels = false
        discard try .decodeSurface(buffer, probeOptions, collect: true)
        var result: #returntype
        result.frames = .frames
        return result
    }

    mtd impl readFrame(index: u32, options: DecodeOptions)->Image fail => try .decodeSurface(unwrap .bytes, options, index)
}

impl IImageCompressedTextureDecoder for Decoder
{
    mtd impl readCompressed(target: *CompressedTextureSource, buffer: [..] const u8, index: u32, _: ImageFrameInfo, options: DecodeOptions)->bool fail
    {
        var probeOptions = options
        probeOptions.decodePixels = false
        var available: bool
        discard try .decodeSurface(buffer, probeOptions, index, compressedTarget: target, compressedReady: ref available)
        return available
    }
}
