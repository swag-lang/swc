#global #[Swag.StrictSafety]

using Core

public impl ICompressedTextureRenderer for RenderGpu
{
    mtd impl addCompressedImage(source: *const CompressedTextureSource)->Texture
    {
        return catch .uploadCompressedTexture(source) orelse {}
    }
}

internal impl RenderGpu
{
    mtd uploadCompressedTexture(source: *const CompressedTextureSource)->Texture fail
    {
        // The fallback in CompressedTextureSource.upload preserves conversions for these color and alpha policies.
        if source.isSrgb or
           source.alphaMode != .Straight or
           (source.format == .BC1 and not source.hasAlpha)
        {
            fail RenderResourceError{"the compressed texture needs its decoded-image conversion"}
        }

        var format: Gpu.TextureFormat
        switch #complete source.format
        {
        case .BC1:      format = .Bc1
        case .BC2:      format = .Bc2
        case .BC3:      format = .Bc3
        case .BC4:      format = .Bc4
        case .BC5:      format = .Bc5
        case .BC7:      format = .Bc7
        case .ASTC4x4:  format = .Astc4x4
        case .ETC2RGB:  format = .Etc2Rgb
        case .ETC2RGBA: format = .Etc2Rgba
        case .BC6HUnsigned, .BC6HSigned: fail RenderResourceError{"linear HDR blocks need their display encoding"}
        }

        let id = try .allocateTexture(source.width, source.height, source.data(), false, not source.isTopDown(), format)
        var result: Texture
        result.attach(cast(TextureHandle, id), .RGBA8, source.width, source.height, .generation)
        return result
    }

    mtd readCompressedTexture(source: GpuTexture)->Image fail
    {
        let target = try .createNativeTexture(source.width, source.height, [], true, source.bottomUp, .Rgba8)
        defer .dropNativeTexture(target)
        let pipeline = try .pipelineFor({.UnpackBlocks, .Opaque, .All, .Rgba8})
        let push     = DeviceShaders.UnpackBlocksPush{source.descriptor.index, source.format == .Bc4 ? 1 : 0}
        try .convertToTexture(target, pipeline, push)
        return try .readNativeRgba(target)
    }
}
