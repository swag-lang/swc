using Core, Core.Math, Core.Math.Simd

struct GpuVideoPlanes
{
    luma:    GpuTexture
    chromaB: GpuTexture
    chromaR: GpuTexture
    opacity: GpuTexture
}

struct GpuYuvTexture
{
    planes:      GpuVideoPlanes
    matrix:      YuvMatrix
    studioRange: bool
    halfAxes:    u32
}

struct GpuHdrTexture
{
    planes:   GpuVideoPlanes
    halfAxes: u32
}

impl GpuYuvTexture
{
    mtd const sampling(chromaSampler: u32)->DeviceShaders.YuvSampling
    {
        let factors = yuvConversionFactors(.matrix, .studioRange)
        return {
            lumaRed: [cast(f32, factors.lumaOffset), cast(f32, factors.lumaScale), cast(f32, factors.redCr), cast(f32, factors.blueCb)],
            green: [cast(f32, factors.greenCb), cast(f32, factors.greenCr), cast(f32, factors.sideLuma), cast(f32, factors.sideBias)],
            chromaB: .planes.chromaB.descriptor.index, chromaR: .planes.chromaR.descriptor.index,
            opacity: .planes.opacity.handle.isValid() ? .planes.opacity.descriptor.index : DeviceShaders.NoOpacityPlane,
            chromaSampler: chromaSampler}
    }
}

internal func videoHalfAxes(shift: s32, fullHeight: bool)->u32
{
    return shift ? (fullHeight ? 1 : 3) : 0
}

internal impl RenderGpu
{
    mtd createVideoPlanes!{V}(view: *const V, format: Gpu.TextureFormat)->GpuVideoPlanes fail
    {
        var result: GpuVideoPlanes
        defer #fail .dropVideoPlanes(result)
        result.luma    = try .createNativeTexture(view.width, view.height, [], false, false, format)
        result.chromaB = try .createNativeTexture(view.chromaWidth(), view.chromaHeight(), [], false, false, format)
        result.chromaR = try .createNativeTexture(view.chromaWidth(), view.chromaHeight(), [], false, false, format)
        if view.alpha
        {
            result.opacity = try .createNativeTexture(view.width, view.height, [], false, false, format)
        }

        return result
    }

    mtd dropChromaPlanes(planes: GpuVideoPlanes)
    {
        .dropNativeTexture(planes.chromaB)
        .dropNativeTexture(planes.chromaR)
        .dropNativeTexture(planes.opacity)
    }

    mtd dropVideoPlanes(planes: GpuVideoPlanes)
    {
        .dropNativeTexture(planes.luma)
        .dropChromaPlanes(planes)
    }

    mtd videoUpload(planes: GpuVideoPlanes)->Gpu.UploadRing fail
    {
        var bytes = 0_u64
        for plane in [planes.luma, planes.chromaB, planes.chromaR, planes.opacity] where plane.handle.isValid()
        {
            bytes += plane.format.byteCount(cast(u32, plane.width), cast(u32, plane.height)) + 15
        }

        var upload = try Gpu.UploadRing.create(unwrap .device, bytes, 1)
        upload.begin(0)
        return #move upload
    }

    mtd stageVideoPlane!{T}(list: *Gpu.CommandList, upload: *Gpu.UploadRing, target: GpuTexture, src: [..] const T, stride: u64) fail
    {
        let rowBytes = cast(u64, target.width) * #sizeof(T)
        let next     = try upload.allocate(rowBytes * cast(u64, target.height))
        for row in cast(u64, target.height)
        {
            Slice.copy(next.bytes[row * rowBytes until (row + 1) * rowBytes], Slice.asBytes(src[row * stride to][0 until cast(u64, target.width)]))
        }

        list.barrier(Gpu.Barrier.ofTexture(target.handle, .ShaderRead, .CopyDest))
        list.copyBufferToTexture(next.buffer, next.offset, {texture: target.handle})
        list.barrier(Gpu.Barrier.ofTexture(target.handle, .CopyDest, .ShaderRead))
    }

    mtd stageVideoFrame!{V}(list: *Gpu.CommandList, upload: *Gpu.UploadRing, planes: GpuVideoPlanes, view: *const V) fail
    {
        try .stageVideoPlane(list, upload, planes.luma, view.luma, view.lumaStride)
        try .stageVideoPlane(list, upload, planes.chromaB, view.chromaB, view.chromaStride)
        try .stageVideoPlane(list, upload, planes.chromaR, view.chromaR, view.chromaStride)
        if view.alpha
        {
            try .stageVideoPlane(list, upload, planes.opacity, view.alpha, view.alphaStride)
        }

        try upload.flush()
    }

    mtd recordConversion!{T}(list: *Gpu.CommandList, target: GpuTexture, pipeline: Gpu.PipelineHandle, push: T)
    {
        list.barrier(Gpu.Barrier.ofTexture(target.handle, .ShaderRead, .ColorTarget))
        list.beginTexturePass({texture: target.handle}, {})
        list.setPipeline(pipeline)
        list.setPushConstants(push)
        list.draw(3)
        list.endPass()
        list.barrier(Gpu.Barrier.ofTexture(target.handle, .ColorTarget, .ShaderRead))
    }

    mtd convertToTexture!{T}(target: GpuTexture, pipeline: Gpu.PipelineHandle, push: T) fail
    {
        let device = unwrap .device
        var list: Gpu.CommandList
        .recordConversion(ref list, target, pipeline, push)
        discard try device.submit({lists: [ref list]})
    }

    mtd uploadYuvFrame(planes: GpuVideoPlanes, view: *const YuvPlanarView) fail
    {
        let device = unwrap .device
        var upload = try .videoUpload(planes)
        var list: Gpu.CommandList
        try .stageVideoFrame(ref list, ref upload, planes, view)
        discard try device.submit({lists: [ref list]})
    }

    mtd addYuvTexture(view: *const YuvPlanarView)->Texture fail
    {
        if not view.isValidLayout()
        {
            fail RenderResourceError{"the video planes have an invalid layout"}
        }

        let planes = try .createVideoPlanes(view, .R8)
        defer #fail .dropVideoPlanes(planes)
        try .uploadYuvFrame(planes, view)
        let id = .registerNativeTexture(planes.luma)
        .yuvTextures.add(id, {planes, view.matrix, view.studioRange, videoHalfAxes(view.chromaShift, view.fullHeightChroma)})
        var result: Texture
        result.attach(cast(TextureHandle, id), view.planarFormat(), view.width, view.height, .generation)
        return result
    }

    mtd updateYuvTexture(texture: Texture, view: *const YuvPlanarView) fail
    {
        discard try .resolveTexture(texture)
        let entry = .yuvTextures.tryFind(cast(u64, texture.handle))
        if not entry or
           not view.isValidLayout() or
           texture.width != view.width or
           texture.height != view.height or
           texture.pixelFormat != view.planarFormat()
        {
            fail RenderResourceError{"the video frame does not match the texture"}
        }

        var planes = entry.value.planes
        let previousOpacity = planes.opacity
        if view.alpha and not previousOpacity.handle.isValid()
        {
            planes.opacity = try .createNativeTexture(view.width, view.height, [], false, false, .R8)
        }
        else if not view.alpha
        {
            planes.opacity = {}
        }

        defer #fail
        {
            if planes.opacity.handle != previousOpacity.handle
            {
                .dropNativeTexture(planes.opacity)
            }
        }

        try .uploadYuvFrame(planes, view)
        if not view.alpha
        {
            .dropNativeTexture(previousOpacity)
        }

        entry.value.planes      = planes
        entry.value.matrix      = view.matrix
        entry.value.studioRange = view.studioRange
    }

    mtd updateYuvBytes(texture: Texture, pixels: [..] const u8) fail
    {
        discard try .resolveTexture(texture)
        let entry = .yuvTextures.tryFind(cast(u64, texture.handle))
        if not entry
        {
            fail RenderResourceError{"the texture does not hold a planar video frame"}
        }

        let planes     = entry.value.planes
        let lumaSize   = cast(u64, planes.luma.width) * cast(u64, planes.luma.height)
        let chromaSize = cast(u64, planes.chromaB.width) * cast(u64, planes.chromaB.height)
        if pixels.count < lumaSize + 2 * chromaSize
        {
            fail RenderResourceError{"the source does not hold all the planes of the texture"}
        }

        let data = pixels[0 until lumaSize + 2 * chromaSize]
        let view = YuvPlanarView{
            luma: data[0 until lumaSize], chromaB: data[lumaSize until lumaSize + chromaSize], chromaR: data[lumaSize + chromaSize to],
            lumaStride: cast(u64, planes.luma.width), chromaStride: cast(u64, planes.chromaB.width),
            width: planes.luma.width, height: planes.luma.height, chromaShift: texture.pixelFormat == .Yuv444 ? 0 : 1,
            fullHeightChroma: texture.pixelFormat == .Yuv422, matrix: entry.value.matrix, studioRange: entry.value.studioRange}
        try .updateYuvTexture(texture, ref view)
    }

    mtd readYuvTexture(yuv: GpuYuvTexture)->Image fail
    {
        let luma   = yuv.planes.luma
        let target = try .createNativeTexture(luma.width, luma.height, [], true, false, .Rgba8)
        defer .dropNativeTexture(target)
        let pipeline = try .pipelineFor({.UnpackYuv, .Opaque, .All, .Rgba8})
        let push     = DeviceShaders.UnpackYuvPush{yuv.sampling(0), luma.descriptor.index, yuv.halfAxes}
        try .convertToTexture(target, pipeline, push)
        return try .readNativeRgba(target)
    }
}
