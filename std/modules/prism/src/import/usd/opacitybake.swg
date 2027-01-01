#global namespace Usd

using Core, Core.Math

// Texels of the largest image made from two others.
private const MinBakedTexels = 1_u64 << 28
private func maxBakedTexels()->u64 => hostLimit(MinBakedTexels, 16)

// Where a row or a column of a baked image reads one of its sources: between two texels.
private struct TexelMix
{
    first:  u64
    second: u64
    share:  f32     // Weight of the second.
}

// Multiplies the alpha of the base color texture of unlit materials by their opacity texture: a preview
// surface cannot, and nothing else in a USD file shows an unlit material.
impl SceneWriter
{
    // Returns the file of the base color texture of the unlit `material`, whose alpha is multiplied by
    // its opacity texture. Materials that read the same two images share it. Returns an empty string
    // when the base color texture turns out to have no alpha, so that nothing needs a product.
    //
    // The product has a texel for each one of the larger source, so both must be read at the same
    // place. Fails otherwise, since the file would lose one of the two.
    mtd bakedOpacity(material: Material)->String fail
    {
        let base      = material.texture(.BaseColor)
        let mask      = material.texture(.Opacity)
        let sampler   = .scene.samplerOf(base)
        let other     = .scene.samplerOf(mask)
        let isAligned = base.texCoord == mask.texCoord and
                        base.transform == mask.transform and
                        sampler.wrapS == other.wrapS and
                        sampler.wrapT == other.wrapT and
                        not .animatesCoordinates(.BaseColor) and
                        not .animatesCoordinates(.Opacity)
        let color = .scene.imageOf(base)
        if not isAligned
        {
            if not (try .decodedImage(color)).pixelFormat.hasAlpha()
            {
                return {}
            }

            fail unsupportedError("USD cannot store the unlit material \"%\": its opacity texture multiplies the alpha of its base color texture, and the two have different coordinates; give both the same texture coordinate set, transform and wrap modes",
                                  material.name)
        }

        let opacity = .scene.imageOf(mask)
        let key     = Format.toString("%/%/%/%", color, opacity, cast(u32, sampler.wrapS), cast(u32, sampler.wrapT))
        if let known = .bakedPaths.tryFind(key)
        {
            return known.value
        }

        let baked     = try bakeOpacity(try .decodedImage(color), try .decodedImage(opacity), sampler, material.name)
        let extension = imageExtension(baked)
        let name      = .scene.textures[base.texture].name
        var file: PackageFile
        file.path  = .texturePath(Format.toString("%_opacity", name.isEmpty() ? material.name : name), color)
        file.path  += extension
        file.bytes = try encodeImage(baked, extension, color)
        .bakedPaths.add(key, file.path)
        let result = file.path
        .textures.add(#move file)
        return result
    }

    // Returns the pixels of scene image `image`, which the scene has.
    private mtd const decodedImage(image: u32)->Pixel.Image fail
    {
        if .scene.images[image].isValid()
        {
            return .scene.images[image]
        }

        let bytes = try readImageFile(.scene.imageFiles[image], image)
        return try decodeImageFile(bytes.toSlice(), .scene.imageFiles[image], image)
    }
}

// Returns `color` with its alpha multiplied by the first channel of `opacity`. Both are read with
// the wrap modes of `sampler`, and the smaller one is interpolated as a renderer does.
private func bakeOpacity(color, opacity: Pixel.Image, sampler: Sampler, material: string)->Pixel.Image fail
{
    let width  = Math.max(color.width, opacity.width)
    let height = Math.max(color.height, opacity.height)
    if cast(u64, width) * cast(u64, height) > maxBakedTexels()
    {
        fail limitError("USD cannot store the unlit material \"%\": the product of its opacity textures has % x % texels", material, width, height)
    }

    // Images of floating-point numbers hold linear colors and the others encoded ones, so the result
    // stays of the kind of the color.
    func isWide(format: Pixel.PixelFormat)->bool => format.bitsPerPixel() > 32 or
                                                    format == .Gray16 or
                                                    format == .GrayAlpha16 or
                                                    format == .GrayF16 or
                                                    format == .GrayAlphaF16 or
                                                    format == .GrayF32

    if imageExtension(color) == ".exr"
    {
        return bakeTexels!{f32}(color, opacity, sampler, width, height, .RGBAF32, 1)
    }

    if isWide(color.pixelFormat) or isWide(opacity.pixelFormat)
    {
        return bakeTexels!{u16}(color, opacity, sampler, width, height, .RGBA16, Swag.U16.Max)
    }

    return bakeTexels!{u8}(color, opacity, sampler, width, height, .RGBA8, Swag.U8.Max)
}

private func straightTexels(image: Pixel.Image, format: Pixel.PixelFormat)->Pixel.Image
{
    return image.pixelFormat.hasAlpha() ? image.convertedAlphaTo(.Straight).convertedSamplesTo(format) : image.convertedSamplesTo(format)
}

private func bakeTexels!{T}(color, opacity: Pixel.Image, sampler: Sampler, width, height: s32, format: Pixel.PixelFormat, one: f32)->Pixel.Image
{
    let base                          = straightTexels(color, format)
    let mask                          = straightTexels(opacity, format)
    var result:  #returntype          = Pixel.Image.create(width, height, format)
    let columns: [2] Array!{TexelMix} = [mixesOf(base.width, width, sampler.wrapS), mixesOf(mask.width, width, sampler.wrapS)]
    let rows:    [2] Array!{TexelMix} = [mixesOf(base.height, height, sampler.wrapT), mixesOf(mask.height, height, sampler.wrapT)]
    let target                        = cast([*] T, result.pixels.storage())
    let sources                       = [cast([*] const T, base.pixels.storage()), cast([*] const T, mask.pixels.storage())]
    let strides                       = [cast(u64, base.width) * 4, cast(u64, mask.width) * 4]
    var write:   u64
    for y in cast(u64, height)
    {
        for x in cast(u64, width)
        {
            var texels: [2] Vector4
            for ref texel, side in texels
            {
                let column = columns[side][x]
                let row    = rows[side][y]
                let first  = readTexel(sources[side] + row.first * strides[side], column)
                deref texel = row.share == 0 ? first : first * (1 - row.share) + readTexel(sources[side] + row.second * strides[side], column) * row.share
            }

            let alpha = texels[0].w * texels[1].x / one
            for value, channel in [texels[0].x, texels[0].y, texels[0].z, alpha]
            {
                #static if T == f32
                {
                    target[write + channel] = value
                }
                else
                {
                    target[write + channel] = cast(T, Math.clamp(value + 0.5, 0, one))
                }
            }

            write += 4
        }
    }

    return result
}

private func readTexel!{T}(row: [*] const T, column: TexelMix)->Vector4
{
    let a     = row + column.first * 4
    let first = Vector4{cast(f32, a[0]), cast(f32, a[1]), cast(f32, a[2]), cast(f32, a[3])}
    if column.share == 0
    {
        return first
    }

    let b = row + column.second * 4
    return first * (1 - column.share) + Vector4{cast(f32, b[0]), cast(f32, b[1]), cast(f32, b[2]), cast(f32, b[3])} * column.share
}

// Returns where each of `count` texels reads a side of `size` texels.
private func mixesOf(size, count: s32, wrap: TextureWrap)->Array!{TexelMix}
{
    func wrapped(index, size: s32, wrap: TextureWrap)->u64
    {
        if index >= 0 and index < size
        {
            return cast(u64, index)
        }

        // Interpolation goes one texel past a side at most: a mirrored image repeats its last one.
        let isBefore = index < 0
        return cast(u64, (wrap == .Repeat) == isBefore ? size - 1 : 0)
    }

    var result: #returntype
    result.reserve(cast(u64, count))
    for index in count
    {
        let place = (cast(f64, index) + 0.5) * cast(f64, size) / cast(f64, count) - 0.5
        let first = cast(s32, Math.floor(place))
        result.add({wrapped(first, size, wrap), wrapped(first + 1, size, wrap), cast(f32, place - Math.floor(place))})
    }

    return result
}
