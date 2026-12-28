#global #[Swag.StrictSafety]

using Core

private struct ExpandImagePush
{
    source:                       Gpu.Canvas.ConstElements!{u32}
    target:                       Gpu.Canvas.Elements!{u32}
    sourceWidth, width:           u32
    gridWidth, bytes, pixelBytes: u32
    region:                       ImageMixRegion
    border0, border1:             u32
    border2, border3:             u32
}

private func expandSourceOffset(push: ExpandImagePush, pixel: u32)->u32
{
    let x = cast(s32, pixel % push.width) - push.region.dstX
    let y = cast(s32, pixel / push.width) - push.region.dstY
    if x < 0 or y < 0 or x >= push.region.width or y >= push.region.height
    {
        return Swag.U32.Max
    }

    let sourceX = cast(u32, push.region.srcX + x)
    let sourceY = cast(u32, push.region.srcY + y)
    return (sourceY * push.sourceWidth + sourceX) * push.pixelBytes
}

private func expandBorderWord(push: ExpandImagePush, word: u32)->u32
{
    return word == 0 ? push.border0 : word == 1 ? push.border1 : word == 2 ? push.border2 : push.border3
}

#[Swag.Shader.Compute(8, 8)]
private func expandImageShader(push: ExpandImagePush)
{
    let cell = Swag.Shader.globalInvocationId()
    if cell.x >= push.gridWidth
    {
        return
    }

    let word   = cell.y * push.gridWidth + cell.x
    let offset = word * 4
    if offset >= push.bytes
    {
        return
    }

    let source = push.source.items()
    if push.pixelBytes % 4 == 0
    {
        let from = expandSourceOffset(push, offset / push.pixelBytes)
        let channel = offset % push.pixelBytes
        if from == Swag.U32.Max
        {
            push.target[word] = expandBorderWord(push, channel / 4)
        }
        else
        {
            push.target[word] = source[(from + channel) / 4]
        }
        return
    }

    // One writer per whole word, even when it contains parts of neighboring pixels.
    var result: u32
    for lane in 4_u32
    {
        let at = offset + lane
        if at >= push.bytes
        {
            break
        }

        let from    = expandSourceOffset(push, at / push.pixelBytes)
        let channel = at % push.pixelBytes
        var sample: u32
        if from == Swag.U32.Max
        {
            sample = (expandBorderWord(push, channel / 4) >> (8 * (channel % 4))) & 255
        }
        else
        {
            let sourceByte = from + channel
            sample = (source[sourceByte / 4] >> (8 * (sourceByte % 4))) & 255
        }
        result |= sample << (8 * lane)
    }
    push.target[word] = result
}

public impl Image
{
    // Changes the margins in place and returns the compute placement used.
    //
    // The margins and fill color have the same meaning as in the eager [[Pixel.Image.expand]] call.
    // Cpu and Auto use the eager implementation. Gpu accepts all packed formats within the
    // compute storage limit. A supplied hardware compute device is borrowed for this call.
    // The encoded pixels match the CPU exactly. Failure leaves the previous image intact.
    mtd expand(l, t, r, b: s32, placement: Swag.ComputePlacement, color: Color = Color.fromArgb(Argb.White),
               device: maybe *Gpu.VulkanDevice = null)->Swag.ComputePlacement fail
        where lends me
        where ends .pixels
        where ends .workingBuffer
        where waits
    {
        if placement != .Gpu
        {
            .expand(l, t, r, b, color)
            return .Cpu
        }

        var result = try .expandedOnHardware(l, t, r, b, color, device)
        .applyWorkingImage(ref result)
        return .Gpu
    }

    // Returns a copy with changed margins and the compute placement used, with source metadata.
    // See the fallible [[Pixel.Image.expand]] overload for the precision and device contract.
    mtd const expanded(l, t, r, b: s32, placement: Swag.ComputePlacement, color: Color = Color.fromArgb(Argb.White),
                       device: maybe *Gpu.VulkanDevice = null)->struct { image: Image, placement: Swag.ComputePlacement } fail
        where waits
    {
        if placement != .Gpu
        {
            return {.expanded(l, t, r, b, color), .Cpu}
        }

        var result = try .expandedOnHardware(l, t, r, b, color, device)
        result.metadata = .metadata
        return {#move result, .Gpu}
    }
}

impl Image
{
    private mtd const checkExpandCompute(l, t, r, b: s32)->struct { width, height: s32 } fail
    {
        try .checkPixelMapCompute()
        let size = .expandedDimensions(l, t, r, b)
        if size.width <= 0 or size.width > Swag.S32.Max or size.height <= 0 or size.height > Swag.S32.Max
        {
            fail ImageProcessingError{"GPU margin changes need a positive supported extent"}
        }

        let rowBytes = cast(u64, size.width) * .bytesPerPixel
        if rowBytes > ImageMapStorageBytes / cast(u64, size.height)
        {
            fail ImageProcessingError{"GPU margin changes exceed the compute storage limit"}
        }
        return {cast(s32, size.width), cast(s32, size.height)}
    }

    private mtd const expandedOnHardware(l, t, r, b: s32, color: Color, device: maybe *Gpu.VulkanDevice)->Image fail
        where waits
    {
        let size = try .checkExpandCompute(l, t, r, b)
        if let borrowed = device
        {
            if not borrowed.hasHardwareCompute()
            {
                fail ImageProcessingError{"Image margins need a hardware compute device"}
            }
            return try .expandPackedOnDevice(size.width, size.height, l, b, color, borrowed)
        }

        let owned = try Gpu.VulkanDevice.open({requireHardwareCompute: true})
        defer Gpu.VulkanDevice.close(owned)
        return try .expandPackedOnDevice(size.width, size.height, l, b, color, owned)
    }

    internal mtd const expandedPackedGpu(l, t, r, b: s32, color: Color, device: Gpu.IDevice)->Image fail
        where waits
    {
        let size = try .checkExpandCompute(l, t, r, b)
        return try .expandPackedOnDevice(size.width, size.height, l, b, color, device)
    }

    private mtd const expandPackedOnDevice(width, height, left, bottom: s32, color: Color, device: Gpu.IDevice)->Image fail
        where waits
    {
        var result = .createSimilar(width, height)
        let region = clipImageMix(width, height, .width, .height, left, bottom)
        if region.width == 0
        {
            try result.fillGpu(color, device)
            return #move result
        }

        let size      = .byteCount
        let fullWords = size & ~3_u64
        let source    = .pixels.toSlice()
        let input     = try createImageComputeBuffer(device, (size + 3) & ~3_u64, source[until fullWords])
        defer releaseImageComputeBuffer(device, input)
        if fullWords < size
        {
            var tail: [4] u8
            Slice.copy(tail[until size - fullWords], source[fullWords to])
            try device.writeBuffer(input.handle, fullWords, tail)
        }

        var pixel = .createSimilar(1, 1)
        pixel.fill(color)
        var border: [4] u32
        Slice.copy(Slice.asMutableBytes(border)[until pixel.byteCount], pixel.pixels.toSlice())

        let resultBytes = result.byteCount
        let words = cast(u32, (resultBytes + 3) / 4)
        var push = ExpandImagePush{source: try Gpu.Canvas.ConstElements!{u32}.fromDescriptor(input.descriptor),
                                   sourceWidth: cast(u32, .width), width: cast(u32, width),
                                   gridWidth: Math.min(words, 4096_u32), bytes: cast(u32, resultBytes),
                                   pixelBytes: .bytesPerPixel, region: region,
                                   border0: border[0], border1: border[1], border2: border[2], border3: border[3]}
        let rows = (words + push.gridWidth - 1) / push.gridWidth
        let bind = func|ref push|(target: Gpu.Canvas.Elements!{u32})->ExpandImagePush
        {
            var args = push
            args.target = target
            return args
        }

        var compute: Gpu.ComputeContext
        try compute.open(device)
        defer compute.close()
        result.pixels.resize(cast(u64, words) * 4)
        try compute.dispatchWriteBytes(Swag.Shader.of!{ExpandImagePush}(expandImageShader), result.pixels.toSlice(),
                                       bind, push.gridWidth, rows)
        result.pixels.resize(resultBytes)
        return #move result
    }
}
