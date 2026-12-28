#global internal
#global namespace Viewers.Model.Unreal

using Core, Core.Math, Core.Errors

private const MaximumTexturePixels = 8192 * 8192_u64
private const MaximumTextureBytes  = MaximumTexturePixels * 8
private const PngHeader = [0x89_u8, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]

struct SourceTexture
{
    image:     Pixel.Image
    srgb:      bool = true
    flipGreen: bool
}

private struct TextureSource
{
    width, height: u32
    format:        String
    layers:        u32 = 1
    slices:        u32 = 1
    hasBlocks:     bool
}

func readTexture(package: *const Package, object: ObjectExport, maximumPixels = MaximumTexturePixels)->SourceTexture fail
{
    var result: SourceTexture
    var source: TextureSource
    var reader = try package.objectData(object)
    try package.beginObjectProperties(ref reader)
    var property = Property{}
    while try package.readProperty(ref reader, ref property)
    {
        switch package.name(property.nameIndex)
        {
        case "Source":            source = try readTextureSource(package, property.data)
        case "SRGB", "sRGB":      result.srgb = property.truth
        case "bFlipGreenChannel": result.flipGreen = property.truth
        default:                  break
        }
    }

    if not source.width or
       not source.height or
       cast(u64, source.width) * source.height > maximumPixels or
       source.layers > 1 or
       source.slices > 1 or
       source.hasBlocks
    {
        fail UnsupportedFormatError{"Unsupported Unreal texture source dimensions or layout."}
    }

    if try reader.number!{u32}()
    {
        try reader.skip(16)     // UObject GUID.
    }

    let stripFlags = try reader.number!{u16}()
    if stripFlags & 1
    {
        fail UnsupportedFormatError{"The Unreal texture has no editor source pixels."}
    }

    let limit   = Math.min(MaximumTextureBytes, maximumPixels * 8)
    let payload = package.version ? try readEditorPayload(package, ref reader, limit) :
                  try readLegacyPayload(package, ref reader, limit)
    result.image = try decodeTextureSource(ref source, payload.toSlice())
    return #move result
}

private func readTextureSource(package: *const Package, bytes: [..] const u8)->TextureSource fail
{
    var result: TextureSource
    var reader   = Archive{bytes: bytes}
    var property = Property{}
    while try package.readProperty(ref reader, ref property)
    {
        var value = Archive{bytes: property.data}
        switch package.name(property.nameIndex)
        {
        case "SizeX":     result.width = try value.number!{u32}()
        case "SizeY":     result.height = try value.number!{u32}()
        case "NumLayers": result.layers = try value.number!{u32}()
        case "NumSlices": result.slices = try value.number!{u32}()
        case "Blocks":    result.hasBlocks = (try value.number!{u32}()) > 1
        case "Format":    result.format = try package.readNumberedName(ref value)
        default:          break
        }
    }

    return #move result
}

private func decodeTextureSource(source: *const TextureSource, bytes: [..] const u8)->Pixel.Image fail
{
    let png  = bytes.count >= PngHeader.count and Slice.equals(bytes[until PngHeader.count], PngHeader)
    let jpeg = bytes.count >= 2 and bytes[0] == 0xFF and bytes[1] == 0xD8
    if png or jpeg
    {
        let options = Pixel.DecodeOptions{maxPixels: cast(u64, source.width) * source.height, decodeMetadata: false}
        var image   = try Pixel.Image.decode(bytes, options)
        if image.width != source.width or image.height != source.height
        {
            fail InvalidFormatError{"Unreal image size disagrees with its source metadata."}
        }

        if png and source.format == "TSF_BGRA8"
        {
            // TextureSource writes its BGRA source samples to PNG in RGBA byte order.
            if image.pixelFormat != .RGBA8
            {
                image = image.convertedSamplesTo(.RGBA8)
            }

            for i in cast(u64, image.width) * cast(u64, image.height)
            {
                swap(ref image.pixels[i * 4], ref image.pixels[i * 4 + 2])
            }
        }

        return #move image
    }

    var format: Pixel.PixelFormat = .BGRA8
    switch source.format.toString()
    {
    case "", "TSF_Invalid", "TSF_BGRA8": format = .BGRA8
    case "TSF_RGBA8":   format = .RGBA8
    case "TSF_G8":      format = .Gray8
    case "TSF_G16":     format = .Gray16
    case "TSF_RGBA16":  format = .RGBA16
    case "TSF_RGBA16F": format = .RGBAF16
    case "TSF_RGBA32F": format = .RGBAF32
    default:            fail UnsupportedFormatError{"Unsupported Unreal texture source pixel format."}
    }

    let stride = cast(u64, source.width) * format.bitsPerPixel() / 8
    if stride * source.height > bytes.count
    {
        fail InvalidFormatError{"Truncated Unreal source image."}
    }

    var image = Pixel.Image.create(cast(s32, source.width), cast(s32, source.height), format)
    for row in source.height
    {
        let top    = cast(u64, row) * stride
        let bottom = cast(u64, source.height - 1 - row) * stride
        Memory.copy(image.pixels.toSlice()[bottom until bottom + stride].buffer, bytes[top until top + stride].buffer, stride)
    }

    return #move image
}
