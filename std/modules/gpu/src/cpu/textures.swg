#global internal

using Core, Core.Math

// Shape of a texture of a [[Gpu.CpuDevice]].
struct CpuShape
{
    levels: u32     // Mip levels.
    images: u32     // Images of each level: six faces, the layers of an array, or one.
    slices: u32     // Slices of the first level of a 3D texture, one for any other.
}

// Where the CPU device touches the textures of SoftGpu.
//
// This file is the only one that calls `SoftGpu.Image.Texture` and `SoftGpu.Image.Sampler`: the byte layout
// of a texture, its creation, its upload and read back, its clear and its resolve. The other
// files reach the texels through the functions below.
impl CpuDevice
{
    // Returns the SoftGpu format of a texture format.
    func softFormat(format: TextureFormat)->SoftGpu.Image.Format
    {
        switch format
        {
        case .Bgra8:        return .Bgra8
        case .Rgba8:        return .Rgba8
        case .Rgba8Srgb:    return .Rgba8Srgb
        case .Rgba16Float:  return .Rgba16Float
        case .Rgba32Float:  return .Rgba32Float
        case .Rg16Float:    return .Rg16Float
        case .Depth32Float: return .Depth32Float
        case .R8:           return .R8
        case .R16Float:     return .R16Float
        case .R16Unorm:     return .R16Unorm
        case .R32Float:     return .R32Float
        case .Rg32Float:    return .Rg32Float
        case .R32Uint:      return .R32Uint
        case .Rg32Uint:     return .Rg32Uint
        case .Rg11B10Float: return .Rg11B10Float
        case .Rgb10A2:      return .Rgb10A2
        case .Bc1:          return .Bc1
        case .Bc1Srgb:      return .Bc1Srgb
        case .Bc2:          return .Bc2
        case .Bc2Srgb:      return .Bc2Srgb
        case .Bc3:          return .Bc3
        case .Bc3Srgb:      return .Bc3Srgb
        case .Bc4:          return .Bc4
        case .Bc5:          return .Bc5
        case .Bc6hUfloat:   return .Bc6hUfloat
        case .Bc6hSfloat:   return .Bc6hSfloat
        case .Bc7:          return .Bc7
        case .Bc7Srgb:      return .Bc7Srgb
        case .Astc4x4:      return .Astc4x4
        case .Astc4x4Srgb:  return .Astc4x4Srgb
        case .Etc2Rgb:      return .Etc2Rgb
        case .Etc2RgbSrgb:  return .Etc2RgbSrgb
        case .Etc2Rgba:     return .Etc2Rgba
        case .Etc2RgbaSrgb: return .Etc2RgbaSrgb
        }
    }

    // Returns the SoftGpu dimension of a texture dimension.
    func softDimension(dimension: TextureDimension)->SoftGpu.Image.Dimension
    {
        switch dimension
        {
        case .Texture2D: return .Texture2D
        case .Cube:      return .Cube
        case .Texture3D: return .Texture3D
        case .Array2D:   return .Array2D
        }
    }

    // Returns the SoftGpu sampler of a sampler description.
    //
    // A sampler without mip levels clamps its level range just above zero, as the Vulkan device
    // does, so that it never reads a level but the first.
    func makeSampler(desc: SamplerDesc)->SoftGpu.Image.Sampler
    {
        var result: SoftGpu.Image.Sampler
        with result
        {
            .addressU      = softAddress(desc.addressU)
            .addressV      = softAddress(desc.addressV)
            .addressW      = softAddress(desc.addressW)
            .magFilter     = desc.magFilter == .Linear ? SoftGpu.Image.FilterMode.Linear : SoftGpu.Image.FilterMode.Nearest
            .minFilter     = desc.minFilter == .Linear ? SoftGpu.Image.FilterMode.Linear : SoftGpu.Image.FilterMode.Nearest
            .maxAnisotropy = Math.max(desc.maxAnisotropy, 1)
            .compare       = desc.compare
            .minLod        = 0
            .maxLod        = desc.mipFilter == .None ? 0.25 : 1000
        }

        switch desc.mipFilter
        {
        case .None:    result.mipFilter = .None
        case .Nearest: result.mipFilter = .Nearest
        case .Linear:  result.mipFilter = .Linear
        }

        return result
    }

    // Returns the SoftGpu address mode of an address mode.
    func softAddress(mode: AddressMode)->SoftGpu.Image.AddressMode
    {
        switch mode
        {
        case .Repeat:         return .Repeat
        case .MirroredRepeat: return .MirroredRepeat
        case .ClampToEdge:    return .ClampToEdge
        }
    }

    // Returns the images of one level of a texture: its faces, its layers, or the slices of a 3D
    // level.
    func imagesAt(texture: *const CpuTexture, level: u32)->u32
    {
        if texture.desc.dimension == .Texture3D
        {
            return Math.max(texture.desc.depth >> level, 1)
        }

        return texture.images
    }

    // Returns the index of the image `view` names among those of its level.
    func imageOf(dimension: TextureDimension, view: TextureView)->u32
    {
        switch dimension
        {
        case .Cube: return view.face
        case .Array2D, .Texture3D: return view.layer
        default:    return 0
        }
    }

    // Returns the size of mip level `level` of an image of `width` by `height` texels.
    func levelSize(width, height, level: u32)->(u32, u32) => (Math.max(width >> level, 1), Math.max(height >> level, 1))

    // Checks a texture description and returns its shape.
    //
    // Fails when the device does not create such a texture.
    mtd textureShape(desc: TextureDesc)->CpuShape fail
    {
        let cube   = desc.dimension == .Cube
        let volume = desc.dimension == .Texture3D
        let faces  = desc.imageCount()
        let slices = volume ? desc.depth : 1_u32
        if not desc.width or
           not desc.height or
           (cube and desc.width != desc.height) or
           not slices or
           not faces
        {
            fail Errors.BadParameterError{"texture dimensions must be positive, and equal for a cube"}
        }

        if desc.width > 16384 or desc.height > 16384 or slices > 2048 or faces > 2048
        {
            fail Errors.BadParameterError{"texture dimensions exceed the sizes the device allows"}
        }

        if desc.storage and not desc.format.supportsStorage()
        {
            fail Swag.SystemError{"the CPU device has no storage textures of this format"}
        }

        if desc.renderable and volume
        {
            fail Errors.BadParameterError{"a 3D texture cannot be renderable: passes draw into 2D images"}
        }

        if desc.format.isCompressed() and (desc.renderable or volume)
        {
            fail Errors.BadParameterError{"a block-compressed texture is only sampled: it cannot be renderable or 3D"}
        }

        var fullChain = 1_u32
        while (Math.max(Math.max(desc.width, desc.height), slices) >> fullChain) != 0
        {
            fullChain += 1
        }

        let levels = desc.levels ? Math.min(desc.levels, fullChain) : (desc.mipmaps ? fullChain : 1)
        return {levels, faces, slices}
    }

    // Returns the bytes of all the images of a texture of `desc`.
    mtd textureBytes(desc: TextureDesc)->u64 fail
    {
        let shape = try .textureShape(desc)
        var total = 0_u64
        for level in shape.levels
        {
            let (width, height) = levelSize(desc.width, desc.height, level)
            let images = desc.dimension == .Texture3D ? Math.max(shape.slices >> level, 1) : shape.images
            total += desc.format.byteCount(width, height) * images
        }

        return total
    }

    // Creates the record of a texture of `desc`, its bytes zero.
    mtd makeTexture(desc: TextureDesc)->*CpuTexture fail
        where ends .textures
    {
        let shape  = try .textureShape(desc)
        let result = try .textures.take()
        defer #fail .textures.release(result)
        result.desc    = desc
        result.levels  = shape.levels
        result.images  = shape.images
        result.texture = try SoftGpu.Image.Texture.create({format: softFormat(desc.format), dimension: softDimension(desc.dimension),
                                                           width: desc.width, height: desc.height, depth: shape.slices,
                                                           layers: desc.dimension == .Array2D ? shape.images : 1_u32, levels: shape.levels, samples: 1})
        return result
    }

    // Writes the bytes of one image of one level of a texture, a slice of a 3D one.
    mtd writeImage(texture: *SoftGpu.Image.Texture, level, image: u32, bytes: [..] const u8) fail
    {
        if texture.dimension == .Texture3D
        {
            let (width, height) = levelSize(texture.width, texture.height, level)
            try texture.uploadRegion(level, 0, 0, 0, image, width, height, 1, bytes)
            return
        }

        try texture.upload(level, image, bytes)
    }

    // Returns the bytes of sample zero of one image of one level of a texture.
    mtd readImage(texture: *SoftGpu.Image.Texture, level, image: u32)->[..] const u8
        where result from texture
    {
        if texture.dimension != .Texture3D
        {
            return texture.readBytes(level, image)
        }

        let bytes = texture.readBytes(level, 0)
        let size  = bytes.count / Math.max(texture.depth >> level, 1)
        return bytes[image * size until (image + 1) * size]
    }

    // Fills the texture of a new `createTexture` with its pixels, then builds its mip levels.
    mtd fillTexture(texture: *CpuTexture, pixels: [..] const u8) fail
    {
        let desc       = texture.desc
        let format     = desc.format
        let compressed = format.isCompressed()
        if compressed
        {
            // Block formats hold every level, largest first, each with all its images.
            var offset = 0_u64
            for level in texture.levels
            {
                let (width, height) = levelSize(desc.width, desc.height, level)
                let bytes = format.byteCount(width, height)
                for image in texture.images
                {
                    try .writeImage(ref texture.texture, level, image, pixels[offset until offset + bytes])
                    offset += bytes
                }
            }

            return
        }

        let slices = desc.dimension == .Texture3D ? desc.depth : 1_u32
        let bytes  = format.byteCount(desc.width, desc.height)
        var offset = 0_u64
        for face in texture.images
        {
            for slice in slices
            {
                try .writeImage(ref texture.texture, 0, desc.dimension == .Texture3D ? slice : face, pixels[offset until offset + bytes])
                offset += bytes
            }
        }

        if desc.mipmaps and texture.levels > 1
        {
            try .generateMips(texture)
        }
    }

    // Builds every mip level of a texture below the first from the level above.
    //
    // Depth images and block-compressed images keep the levels they have. Each texel of a level is
    // the trilinear blend of the level above, computed in floating point in a fixed order: for sizes
    // that halve, the average of a block of two texels along each axis.
    mtd generateMips(texture: *CpuTexture) fail
    {
        let desc   = texture.desc
        let format = desc.format
        if format == .Depth32Float or format.isCompressed()
        {
            return
        }

        let volume = desc.dimension == .Texture3D
        for level in 1 until texture.levels
        {
            let (sourceWidth, sourceHeight) = levelSize(desc.width, desc.height, level - 1)
            let (destWidth, destHeight)     = levelSize(desc.width, desc.height, level)
            let sourceBytes                 = format.byteCount(sourceWidth, sourceHeight)
            let destBytes                   = format.byteCount(destWidth, destHeight)
            if volume
            {
                let sourceDepth = imagesAt(texture, level - 1)
                let destDepth   = imagesAt(texture, level)
                var source: Array!{u8}
                var dest:   Array!{u8}
                for slice in sourceDepth
                {
                    source.add(.readImage(ref texture.texture, level - 1, slice))
                }

                dest.resize(destBytes * destDepth)
                let destination = dest.toSlice()
                CpuTexel.downsample(format, source.toSlice(), sourceWidth, sourceHeight, sourceDepth, destination, destWidth, destHeight, destDepth)
                for slice in destDepth
                {
                    try .writeImage(ref texture.texture, level, slice, destination[slice * destBytes until (slice + 1) * destBytes])
                }
            }
            else
            {
                var dest: Array!{u8}
                dest.resize(destBytes)
                let destination = dest.toSlice()
                for image in texture.images
                {
                    let source = .readImage(ref texture.texture, level - 1, image)
                    Swag.assert(source.count == sourceBytes, "a mip source has the size of its level")
                    CpuTexel.downsample(format, source, sourceWidth, sourceHeight, 1, destination, destWidth, destHeight, 1)
                    try .writeImage(ref texture.texture, level, image, destination)
                }
            }
        }
    }

    // Checks a texture view and returns its texture and the size of its level.
    mtd textureView(view: TextureView)->(*CpuTexture, u32, u32) fail
    {
        let texture = try .texture(view.texture)
        var valid   = view.level < texture.levels
        switch texture.desc.dimension
        {
        case .Cube:      valid = valid and view.face < 6 and view.layer == 0
        case .Array2D:   valid = valid and view.face == 0 and view.layer < texture.images
        case .Texture3D: valid = valid and view.face == 0 and view.layer < Math.max(texture.desc.depth >> view.level, 1)
        default:         valid = valid and view.face == 0 and view.layer == 0
        }

        if not valid
        {
            fail Errors.BadParameterError{"the texture view names a level, a face or a layer the texture does not have"}
        }

        let (width, height) = levelSize(texture.desc.width, texture.desc.height, view.level)
        return (texture, width, height)
    }

    // Clears one image of one level of a texture to `color`, or the `region` of it, zero sizes
    // reaching the edge.
    mtd clearImage(texture: *SoftGpu.Image.Texture, level, image, width, height: u32, color: [4] f32, region: PassRegion) fail
    {
        let x              = Math.min(region.x, width)
        let y              = Math.min(region.y, height)
        let right          = region.width ? Math.min(x + region.width, width) : width
        let bottom         = region.height ? Math.min(y + region.height, height) : height
        let value: Vector4 = {color[0], color[1], color[2], color[3]}
        if x == 0 and y == 0 and right == width and bottom == height
        {
            texture.clear(level, image, value)
            return
        }

        for row in y until bottom
        {
            for column in x until right
            {
                texture.storeFloat(cast(s32, column), cast(s32, row), 0, level, image, 0, value)
            }
        }
    }

    // Returns the format, dimensions and tightly packed texels of a view, first row first.
    mtd readView(view: TextureView)->(TextureFormat, u32, u32, [..] const u8) fail
    {
        let (texture, width, height) = try .textureView(view)
        if texture.desc.format.isCompressed()
        {
            fail Errors.BadParameterError{"a block-compressed texture is not read back"}
        }

        return (texture.desc.format, width, height, .readImage(ref texture.texture, view.level, imageOf(texture.desc.dimension, view)))
    }

    // Returns the images a target of `desc` holds, with the sample count it chose.
    //
    // Fails when the device does not create such a target.
    mtd chosenTarget(desc: TargetDesc)->TargetDesc fail
    {
        var result = desc
        result.samples = desc.samples >= 4 ? 4_u32 : 1_u32
        if not desc.width or not desc.height
        {
            fail Errors.BadParameterError{"target dimensions must be positive"}
        }

        if desc.width > 16384 or desc.height > 16384
        {
            fail Errors.BadParameterError{"target dimensions exceed the sizes the device allows"}
        }

        if not desc.colorCount or desc.colorCount > .caps.maxColorImages
        {
            fail Errors.BadParameterError{"a target has one color image, or several up to the most the device draws into at once"}
        }

        for index in desc.colorCount
        {
            let format = desc.colorFormat(index)
            if format == .Depth32Float or format.isCompressed()
            {
                fail Swag.SystemError{"the CPU device does not draw into color images of this format"}
            }
        }

        if desc.resolve.isValid()
        {
            if (try .pipeline(desc.resolve)).compute
            {
                fail Errors.BadParameterError{"a target resolves its samples with a graphics pipeline"}
            }

            if result.samples == 1
            {
                result.resolve = {}
            }
        }

        return result
    }

    // Returns the bytes of the images of a target of `desc`: its color images, their multisampled
    // images, and its depth image, `desc` having the sample count the device chose.
    func targetBytes(desc: TargetDesc)->u64
    {
        let texels = cast(u64, desc.width) * desc.height
        var total  = 0_u64
        for index in desc.colorCount
        {
            total += texels * desc.colorFormat(index).bytesPerTexel() * (desc.samples > 1 ? 1_u64 + desc.samples : 1_u64)
        }

        return total + texels * 4 * desc.samples
    }

    // Creates the images of a target of `desc`, which has the sample count the device chose.
    mtd makeTarget(desc: TargetDesc)->*CpuTarget fail
    {
        let result = try .targets.take()
        defer #fail .dropTarget(result)
        result.desc = desc
        for index in desc.colorCount
        {
            let format = softFormat(desc.colorFormat(index))
            result.colors[index] = try SoftGpu.Image.Texture.create({format: format, width: desc.width, height: desc.height})
            if desc.samples > 1
            {
                result.samples[index] = try SoftGpu.Image.Texture.create({format: format, width: desc.width, height: desc.height, samples: desc.samples})
            }
        }

        result.depth = try SoftGpu.Image.Texture.create({format: .Depth32Float, width: desc.width, height: desc.height, samples: desc.samples})

        // A custom resolve reads the samples through the texture table.
        if desc.resolve.isValid()
        {
            result.entry = try .takeIndex(.Texture, {source: .TargetSamples, id: result.handleId})
        }

        return result
    }

    // Releases a target and its table entry.
    mtd dropTarget(target: *CpuTarget)
        where ends .tableFree
        where ends .targets
    {
        if target.entry
        {
            .tables[cast(u32, DescriptorKind.Texture)][target.entry] = {}
            .tableFree[cast(u32, DescriptorKind.Texture)].add(target.entry)
        }

        .targets.release(target)
    }

    // Resolves the multisampled images of a target into its color images, the average of the
    // samples. The color image zero of a target with a custom resolve is left to the pipeline.
    mtd resolveTarget(target: *CpuTarget, custom: bool) fail
    {
        if target.desc.samples == 1
        {
            return
        }

        for index in target.desc.colorCount where not (index == 0 and custom)
        {
            try target.samples[index].resolve(ref target.colors[index])
        }
    }

    // Returns the texels of color image zero of a target, tightly packed, row zero first.
    mtd targetTexels(target: *CpuTarget)->[..] const u8
        where result from target => .readImage(ref target.colors[0], 0, 0)
}
