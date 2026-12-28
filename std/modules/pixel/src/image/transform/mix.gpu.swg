#global #[Swag.StrictSafety]

using Core

private struct ByteMixPush
{
    base, overlay:    Gpu.Canvas.ConstElements!{u32}
    target:           Gpu.Canvas.Elements!{u32}
    width, height:    s32
    overlayWidth:     s32
    region:           ImageMixRegion
    swapRedBlue:      u32
    sourceOver:       u32
}

#[Swag.Shader.Compute(8, 8)]
private func mixByteImages(push: ByteMixPush)
{
    let cell = Swag.Shader.globalInvocationId()
    if cell.x >= cast(u32, push.width) or cell.y >= cast(u32, push.height)
    {
        return
    }

    let x           = cast(s32, cell.x)
    let y           = cast(s32, cell.y)
    let index       = cast(u32, y * push.width + x)
    let destination = push.base[index]
    let left        = x - push.region.dstX
    let low         = y - push.region.dstY
    if left < 0 or low < 0 or left >= push.region.width or low >= push.region.height
    {
        push.target[index] = destination
        return
    }

    let sourceX = push.region.srcX + left
    let sourceY = push.region.srcY + low
    var source = push.overlay[cast(u32, sourceY * push.overlayWidth + sourceX)]
    if push.swapRedBlue != 0
    {
        source = (source & 0xFF00FF00_u32) | ((source & 255) << 16) | ((source >> 16) & 255)
    }
    push.target[index] = push.sourceOver != 0 ? blendRgba8Pixel(source, destination) : source
}

private func byteMixPush(overlay: ImageComputeBuffer, region: ImageMixRegion, width, height, overlayWidth: s32,
                         swapRedBlue, sourceOver: bool)->ByteMixPush fail
{
    return {overlay: try Gpu.Canvas.ConstElements!{u32}.fromDescriptor(overlay.descriptor),
            width: width, height: height, overlayWidth: overlayWidth, region: region,
            swapRedBlue: swapRedBlue ? 1_u32 : 0_u32, sourceOver: sourceOver ? 1_u32 : 0_u32}
}

internal func recordSourceOverGpu(commands: *Gpu.CommandList, compute: *Gpu.ComputeContext,
                                  base, overlay, target: ImageComputeBuffer, region: ImageMixRegion,
                                  width, height, overlayWidth: s32) fail
    where ends commands.commands
{
    var push = try byteMixPush(overlay, region, width, height, overlayWidth, false, true)
    push.base = try Gpu.Canvas.ConstElements!{u32}.fromDescriptor(base.descriptor)
    push.target = try Gpu.Canvas.Elements!{u32}.fromDescriptor(target.descriptor)
    try compute.dispatch(commands, mixByteImages, push, cast(u32, width), cast(u32, height))
}

public impl Image
{
    // Draws the source into the image and returns the compute placement used.
    //
    // The bottom-left position and clipping match the eager [[Pixel.Image.mix]] call.
    // Cpu and Auto use the eager implementation. Gpu Copy accepts any matching packed format
    // and alpha association. All combinations of straight RGBA8 and BGRA8 also support Copy
    // and SourceOver. A supplied hardware compute device is borrowed.
    // Copy and pixels outside the region match the CPU exactly. SourceOver matches
    // CPU alpha exactly and stays within one color sample unit of the CPU.
    // The source is read as a snapshot. Failure leaves the previous image intact.
    mtd mix(srcImage: Image, x, y: s32, mode: MixMode, placement: Swag.ComputePlacement,
            device: maybe *Gpu.VulkanDevice = null)->Swag.ComputePlacement fail
        where lends me
        where ends .pixels
        where ends .workingBuffer
        where waits
    {
        if placement != .Gpu
        {
            .mix(srcImage, x, y, mode)
            return .Cpu
        }

        var result = try .mixedOnHardware(ref srcImage, x, y, mode, device)
        .applyWorkingImage(ref result)
        return .Gpu
    }

    // Returns a composited copy and the compute placement used, with destination metadata.
    // See the fallible [[Pixel.Image.mix]] overload for the precision and device contract.
    mtd const mixed(srcImage: Image, x, y: s32, mode: MixMode, placement: Swag.ComputePlacement,
                    device: maybe *Gpu.VulkanDevice = null)->struct { image: Image, placement: Swag.ComputePlacement } fail
        where waits
    {
        if placement != .Gpu
        {
            return {.mixed(srcImage, x, y, mode), .Cpu}
        }

        var result = try .mixedOnHardware(ref srcImage, x, y, mode, device)
        result.metadata = .metadata
        return {#move result, .Gpu}
    }
}

impl Image
{
    private mtd const checkMixCompute(source: *const Image, mode: MixMode) fail
    {
        if mode == .Copy and .pixelFormat == source.pixelFormat and .alphaMode == source.alphaMode
        {
            try .checkPixelMapCompute()
            try source.checkPixelMapCompute()
            return
        }

        try .checkStraightColorCompute()
        try source.checkStraightColorCompute()
        if mode != .Copy and mode != .SourceOver
        {
            fail ImageProcessingError{"Unknown GPU image compositing mode"}
        }
    }

    private mtd const mixedOnHardware(source: *const Image, x, y: s32, mode: MixMode,
                                      device: maybe *Gpu.VulkanDevice)->Image fail
        where waits
    {
        try .checkMixCompute(source, mode)
        if let borrowed = device
        {
            if not borrowed.hasHardwareCompute()
            {
                fail ImageProcessingError{"Image compositing needs a hardware compute device"}
            }
            return try .mixBytesOnDevice(source, x, y, mode, borrowed)
        }

        let owned = try Gpu.VulkanDevice.open({requireHardwareCompute: true})
        defer Gpu.VulkanDevice.close(owned)
        return try .mixBytesOnDevice(source, x, y, mode, owned)
    }

    internal mtd const mixedByteGpu(source: *const Image, x, y: s32, mode: MixMode, device: Gpu.IDevice)->Image fail
        where waits
    {
        try .checkMixCompute(source, mode)
        return try .mixBytesOnDevice(source, x, y, mode, device)
    }

    private mtd const mixBytesOnDevice(source: *const Image, x, y: s32, mode: MixMode, device: Gpu.IDevice)->Image fail
        where waits
    {
        let region = clipImageMix(.width, .height, source.width, source.height, x, y)
        if mode == .Copy and .pixelFormat == source.pixelFormat and .alphaMode == source.alphaMode
        {
            return try .mixedPackedCopyGpu(source, region, device)
        }

        let buffer = try createImageComputeBuffer(device, source.byteCount, source.pixels.toSlice())
        defer releaseImageComputeBuffer(device, buffer)

        let push = try byteMixPush(buffer, region, .width, .height, source.width,
                                  source.pixelFormat != .pixelFormat, mode == .SourceOver)
        let bind = func|push|(base: Gpu.Canvas.ConstElements!{u32}, target: Gpu.Canvas.Elements!{u32})->ByteMixPush
        {
            var args = push
            args.base   = base
            args.target = target
            return args
        }

        var result = .createSimilar(.width, .height)
        var compute: Gpu.ComputeContext
        try compute.open(device)
        defer compute.close()
        try compute.dispatchTransformBytes(Swag.Shader.of!{ByteMixPush}(mixByteImages), .pixels.toSlice(), result.pixels.toSlice(),
                                           bind, cast(u32, .width), cast(u32, .height))
        return #move result
    }
}
