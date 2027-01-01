#global internal
#global namespace Viewers.Model.Unreal

using Core, Core.Math, Core.Errors

private const PngHeader = [0x89_u8, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]

struct SourceTexture
{
    image:     Pixel.Image
    srgb:      bool = true
    flipGreen: bool
}

struct TextureSource
{
    width, height: u32
    format:        String
    compression:   String
    layers:        u32 = 1
    slices:        u32 = 1
    hasBlocks:     bool
}

// The description of a source texture, and where its pixels are stored.
struct StoredTexture
{
    source:    TextureSource
    payload:   PayloadLocation
    srgb:      bool = true
    flipGreen: bool
}

func readTexture(package: *const Package, object: ObjectExport, maximumPixels = Swag.U64.Max, cube = false)->SourceTexture fail
{
    var stored = try locateTexture(package, object, cube)
    if cast(u64, stored.source.width) * stored.source.height > maximumPixels
    {
        fail UnsupportedFormatError{"The Unreal texture exceeds the pixels its reader accepts."}
    }

    let bytes = try readPayload(package, stored.payload)
    return {image: try decodeTextureSource(ref stored.source, bytes.toSlice()), srgb: stored.srgb, flipGreen: stored.flipGreen}
}

// Opens the texture that `reference` names: a content path, or the file of a package and the
// one-based number of one of its exports.
func openTexture(mounts: *ProjectMounts, reference: string)->struct {package: Package, number: u64} fail
    where ends mounts.engine
    where ends mounts.plugins
{
    let mark = Utf8.lastIndexOf(reference, '#'_rune)
    if not isContentReference(reference) and mark != Swag.U64.Max
    {
        let number = try StrConv.toU64(reference[mark + 1 until reference.count])
        var owner  = try Package.load(reference[0 until mark])
        if not number or number > owner.exports.count
        {
            fail InvalidFormatError{"Invalid Unreal texture reference."}
        }

        return {#move owner, number - 1}
    }

    var package = try loadMountedAsset(mounts, reference)
    for object, number in package.exports where package.className(object) == "Texture2D"
    {
        return {#move package, number}
    }

    fail UnsupportedFormatError{"The Unreal package has no Texture2D export."}
}

// Reads what describes a texture and leaves its pixels in the package.
//
// With `cube`, a texture of six slices is described as one image that holds them from top to bottom.
func locateTexture(package: *const Package, object: ObjectExport, cube = false)->StoredTexture fail
{
    var result: StoredTexture
    let source = ref result.source
    var reader = try package.objectData(object)
    try package.beginObjectProperties(ref reader)
    var property = Property{}
    while try package.readProperty(ref reader, ref property)
    {
        switch package.name(property.nameIndex)
        {
        case "Source":            result.source = try readTextureSource(package, property.data)
        case "SRGB", "sRGB":      result.srgb = property.truth
        case "bFlipGreenChannel": result.flipGreen = property.truth
        default:                  break
        }
    }

    if cube and source.slices == 6 and source.height == source.width and source.height <= cast(u32, Swag.S32.Max) / 6
    {
        source.height *= 6
        source.slices  = 1
    }

    if not source.width or
       not source.height or
       source.width > cast(u32, Swag.S32.Max) or
       source.height > cast(u32, Swag.S32.Max) or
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

    result.payload = package.version ? try locateEditorPayload(package, ref reader) :
                     try locateLegacyPayload(package, ref reader)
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
        case "Format":            result.format = try package.readNumberedName(ref value)
        case "CompressionFormat": result.compression = try package.readNumberedName(ref value)
        default:          break
        }
    }

    return #move result
}

func decodeProgramTexture(source: *const TextureSource, bytes: #move Array!{u8}, previewSide: s32)->Pixel.Image fail
{
    let png  = bytes.count >= PngHeader.count and Slice.equals(bytes.toSlice()[until PngHeader.count], PngHeader)
    let jpeg = bytes.count >= 2 and bytes[0] == 0xFF and bytes[1] == 0xD8
    if not previewSide or not (png or jpeg)
    {
        return try decodeTextureSource(source, bytes.toSlice(), previewSide)
    }

    let options = Pixel.DecodeOptions{maxPixels: cast(u64, source.width) * source.height, decodeMetadata: false}
    var reader = try Pixel.ImageReader.decodeOwned("", #move bytes, options)
    if reader.info.frames.isEmpty() or reader.info.frames[0].width != source.width or reader.info.frames[0].height != source.height
    {
        fail InvalidFormatError{"Unreal image size disagrees with its source metadata."}
    }

    var preview = try reader.readPreview(0, previewSide)
    return textureChannels(source, #move preview.image, png)
}

private func textureChannels(source: *const TextureSource, image: #move Pixel.Image, png: bool)->Pixel.Image
{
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

func decodeTextureSource(source: *const TextureSource, bytes: [..] const u8, previewSide = 0_s32)->Pixel.Image fail
{
    let png  = bytes.count >= PngHeader.count and Slice.equals(bytes[until PngHeader.count], PngHeader)
    let jpeg = bytes.count >= 2 and bytes[0] == 0xFF and bytes[1] == 0xD8
    if png or jpeg
    {
        let options = Pixel.DecodeOptions{maxPixels: cast(u64, source.width) * source.height, decodeMetadata: false}
        var image = try Pixel.Image.decode(bytes, options)
        if image.width != source.width or image.height != source.height
        {
            fail InvalidFormatError{"Unreal image size disagrees with its source metadata."}
        }

        return textureChannels(source, #move image, png)
    }

    if source.format == "TSF_BGRE8"
    {
        var hdr = try decodeBgreTexture(source.width, source.height, bytes)
        if previewSide and Math.max(hdr.width, hdr.height) > previewSide
        {
            hdr.resize(hdr.width >= hdr.height ? previewSide : 0, hdr.width >= hdr.height ? 0 : previewSide, .Area)
        }

        return #move hdr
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

    let delta = source.compression == "TSCF_UEDELTA"
    var image = Pixel.Image.create(cast(s32, source.width), cast(s32, source.height), format)
    if delta
    {
        copyUnrealDeltaRows(bytes, image.pixels.toSlice(), stride, source.height, format.bitsPerPixel() / 8, deltaSampleBytes(format))
    }
    else
    {
        copyUnrealTextureRows(bytes, image.pixels.toSlice(), stride, source.height)
    }

    if previewSide and Math.max(image.width, image.height) > previewSide
    {
        image.resize(image.width >= image.height ? previewSide : 0, image.width >= image.height ? 0 : previewSide, .Area)
    }
    return #move image
}

// Unreal stores linear HDR panorama source pixels as blue, green, red and a shared exponent.
func decodeBgreTexture(width, height: u32, bytes: [..] const u8)->Pixel.Image fail
{
    let count = cast(u64, width) * height
    if not count or count > bytes.count / 4
    {
        fail InvalidFormatError{"Invalid Unreal BGRE texture dimensions or payload."}
    }

    var exponentScale: [256] f32
    for exponent in 1 until 256
    {
        exponentScale[exponent] = Math.exp2(cast(f32, exponent) - 136)
    }

    var image = Pixel.Image.create(cast(s32, width), cast(s32, height), .RGBF32)
    let target = Swag.makeSlice(cast([*] Vector3, image.pixels.storage()), count)
    for row in height
    {
        try checkCancellation()
        let source = cast(u64, row) * width * 4
        let destination = (cast(u64, height) - 1 - row) * width
        for column in width
        {
            let at = source + column * 4
            let scale = exponentScale[bytes[at + 3]]
            target[destination + column] = Vector3{cast(f32, bytes[at + 2]), cast(f32, bytes[at + 1]), cast(f32, bytes[at])} * scale
        }
    }

    return #move image
}

// Pixel stores the rows of an image from the opposite origin.
func copyUnrealTextureRows(source: [..] const u8, target: [..] u8, stride: u64, height: u32)
{
    for row in cast(u64, height)
    {
        let decoded = (cast(u64, height) - 1 - row) * stride
        Memory.copy(target[decoded until decoded + stride].buffer, source[row * stride until (row + 1) * stride].buffer, stride)
    }
}

// Bytes of the samples whose differences a delta image stores.
private func deltaSampleBytes(format: Pixel.PixelFormat)->u64
{
    switch format
    {
    case .Gray16, .RGBA16, .RGBAF16: return 2
    case .RGBAF32:                   return 4
    default:                         return 1
    }
}

// UE5 stores each row of an image as its difference with the row above. It first cuts a large
// image into vertical strips and independent row bands, whose first row is stored as it is.
// The rows written run from the opposite origin.
func copyUnrealDeltaRows(source: [..] const u8, target: [..] u8, stride: u64, height: u32, pixelBytes, sampleBytes: u64)
{
    const PixelsPerBand = 32768_u64
    const MaximumBands = 512_u64
    const MaximumStripBytes = 4096_u64
    const StripAlignment = 64_u64
    const MinimumSplitPixels = 136 * 136_u64

    let width = stride / pixelBytes
    let split = width * height > MinimumSplitPixels
    var stripPixels = width
    if split and stride > MaximumStripBytes
    {
        let strips = (stride + MaximumStripBytes - 1) / MaximumStripBytes
        let bytes  = (stride + strips / 2) / strips
        stripPixels = (bytes + StripAlignment - 1) / StripAlignment * StripAlignment / pixelBytes
    }

    for strip in (width + stripPixels - 1) / stripPixels
    {
        let start  = strip * stripPixels
        let pixels = Math.min(stripPixels, width - start)
        var bands  = split ? Math.max(1_u64, (pixels * height) / PixelsPerBand) : 1_u64
        while bands > MaximumBands
        {
            bands >>= 1
        }

        let rows   = (cast(u64, height) + bands - 1) / bands
        let offset = start * pixelBytes
        let bytes  = pixels * pixelBytes
        for row in cast(u64, height)
        {
            let encoded = source[row * stride + offset until row * stride + offset + bytes]
            let decoded = (cast(u64, height) - 1 - row) * stride + offset
            if row % rows == 0
            {
                Memory.copy(target[decoded until decoded + bytes].buffer, encoded.buffer, bytes)
                continue
            }

            // Samples wider than a byte carry a bias.
            let above  = target[decoded + stride until decoded + stride + bytes]
            let output = target[decoded until decoded + bytes]
            switch sampleBytes
            {
            case 2: addDeltaRow!{u16}(output, encoded, above, 0x8080)
            case 4: addDeltaRow!{u32}(output, encoded, above, 0x80808080)
            default: addDeltaRow!{u8}(output, encoded, above, 0)
            }
        }
    }
}

private func addDeltaRow!{T}(output: [..] u8, encoded, above: [..] const u8, bias: T)
{
    let target = Swag.makeSlice(cast([*] T, output.buffer), output.count / #sizeof(T))
    let delta  = Swag.makeSlice(cast([*] const T, encoded.buffer), target.count)
    let before = Swag.makeSlice(cast([*] const T, above.buffer), target.count)
    for index in target.count
    {
        target[index] = delta[index] + #wrap before[index] - #wrap bias
    }
}
