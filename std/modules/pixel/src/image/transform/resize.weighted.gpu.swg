#global #[Swag.StrictSafety]

using Core, Core.Math, Core.Math.Simd

private const WeightedResizeMaxSide = 16_384

private struct WeightedResizePush
{
    source, target: u32
    weights:        u32
    normalized:     u32
    sourceWidth:    u32
    width, height:  u32
    packedBytes:    u32
    straightAlpha:  u32
    targetStart:    u32
}

// A rectangle in the resized image's bottom-up storage coordinates.
internal struct WeightedResizeRegion
{
    left, bottom:  s32
    width, height: s32
}

// Serializes the CPU's contributions in their original accumulation order.
private func weightedResizeAxis(source, destination: s32, mode: Image.ResizeMode)->Array!{u32}
{
    let count = cast(u64, destination)
    var words: #returntype
    words.resize(3 * count)
    let contributions = ResizeTools.calcContributions(destination, source, cast(f64, destination) / source, mode)
    for ref cell, index in contributions.row
    {
        let weights = cell.used()
        let header  = index * 3
        words[header]     = cast(u32, cell.left)
        words[header + 1] = cast(u32, words.count)
        words[header + 2] = cast(u32, weights.count)
        for weight in weights
        {
            words.add(cast #bit(u32, cast(f32, weight)))
        }
    }
    return #move words
}

#[Swag.Shader.Compute(8, 8), Swag.Shader.StrictFloat32]
private func weightedResizeRows(push: WeightedResizePush)
{
    let at = Swag.Shader.globalInvocationId()
    if at.x >= push.width or at.y >= push.height
    {
        return
    }

    let table = Swag.Shader.readBuffer!{u32}(0, 2, push.weights)
    let column = 3 * (at.x + push.targetStart)
    let first  = at.y * push.sourceWidth + table[column]
    let start  = table[column + 1]
    let count  = table[column + 2]
    var sum: F32x4
    if push.packedBytes != 0
    {
        let pixels = Swag.Shader.readBuffer!{u32}(0, 2, push.source)
        let normalized = Swag.Shader.readBuffer!{f32}(0, 2, push.normalized)
        for i in count
        {
            let rgba   = pixels[first + i]
            let alpha  = normalized[rgba >> 24]
            let sample = cast(F32x4, [normalized[rgba & 255] * alpha, normalized[(rgba >> 8) & 255] * alpha,
                                     normalized[(rgba >> 16) & 255] * alpha, alpha])
            let weight = cast #bit(f32, table[start + i])
            sum += sample * weight
        }
    }
    else
    {
        let pixels = Swag.Shader.readBuffer!{F32x4}(0, 2, push.source)
        for i in count
        {
            let rgba   = pixels[first + i]
            let sample = push.straightAlpha != 0 ? cast(F32x4, [rgba.xyz * rgba.w, rgba.w]) : rgba
            let weight = cast #bit(f32, table[start + i])
            sum += sample * weight
        }
    }

    let target = Swag.Shader.buffer!{F32x4}(0, 2, push.target)
    target[at.y * push.width + at.x] = sum
}

#[Swag.Shader.Compute(8, 8), Swag.Shader.StrictFloat32]
private func weightedResizeColumns(push: WeightedResizePush)
{
    let at = Swag.Shader.globalInvocationId()
    if at.x >= push.width or at.y >= push.height
    {
        return
    }

    let table = Swag.Shader.readBuffer!{u32}(0, 2, push.weights)
    let pixels = Swag.Shader.readBuffer!{F32x4}(0, 2, push.source)
    let row    = 3 * (at.y + push.targetStart)
    let first  = table[row]
    let start  = table[row + 1]
    let count  = table[row + 2]
    var sum: F32x4
    for i in count
    {
        let weight = cast #bit(f32, table[start + i])
        sum += pixels[(first + i) * push.width + at.x] * weight
    }

    let index = at.y * push.width + at.x
    if push.straightAlpha == 0
    {
        let target = Swag.Shader.buffer!{F32x4}(0, 2, push.target)
        target[index] = sum
        return
    }

    var rgb: F32x3
    if sum.w > 0
    {
        // For a small positive alpha, scale both sides by the same power of two
        // before division. Its quotient does not depend on denormal division.
        if sum.w < cast #bit(f32, 0x00800000_u32)
        {
            rgb = (sum.xyz * 16_777_216.0_f32) / (sum.w * 16_777_216.0_f32)
        }
        else
        {
            rgb = sum.xyz / sum.w
        }
    }

    if push.packedBytes != 0
    {
        let target = Swag.Shader.buffer!{u32}(0, 2, push.target)
        target[index] = cast(u32, normalizedToU8(rgb.x)) | (cast(u32, normalizedToU8(rgb.y)) << 8) |
                        (cast(u32, normalizedToU8(rgb.z)) << 16) | (cast(u32, normalizedToU8(sum.w)) << 24)
    }
    else
    {
        let target = Swag.Shader.buffer!{F32x4}(0, 2, push.target)
        target[index] = [rgb, sum.w]
    }
}

internal func supportsWeightedResizeFloat(device: Gpu.IDevice)->bool
{
    let features = device.features()
    return features.float32Rte and features.float32DenormPreserve and features.float32SignedZeroInfNanPreserve
}

impl Image
{
    internal mtd const checkWeightedResizeFormat() fail
    {
        let packed = .pixelFormat == .RGBA8 or .pixelFormat == .BGRA8
        if .pixelFormat != .RGBAF32 and not (packed and .alphaMode == .Straight)
        {
            fail ImageProcessingError{"GPU weighted resize supports straight RGBA8/BGRA8 and RGBAF32"}
        }
    }

    #[Swag.StrictFloat]
    internal mtd const checkWeightedResizeGpu(width, height: s32) fail
    {
        try .checkPixelMapCompute()
        try .checkWeightedResizeFormat()

        if width <= 0 or height <= 0 or
           width > WeightedResizeMaxSide or height > WeightedResizeMaxSide or .width > WeightedResizeMaxSide or .height > WeightedResizeMaxSide or
           cast(u64, width) * cast(u64, .height) * 16 > ImageMapStorageBytes or
           cast(u64, width) * cast(u64, height) * .bytesPerPixel > ImageMapStorageBytes
        {
            fail ImageProcessingError{"Weighted resize exceeds the compute extent limits"}
        }

        if .pixelFormat == .RGBAF32
        {
            let bytes = .pixels.toSlice()
            let maximum = .alphaMode == .Straight ? 1.0_f32 : 65504.0_f32
            for index in .byteCount / 16
            {
                let pixel = Slice.loadAt!{F32x4}(bytes, index * 16)
                if not (pixel.x >= -maximum and pixel.x <= maximum and pixel.y >= -maximum and pixel.y <= maximum and
                        pixel.z >= -maximum and pixel.z <= maximum and pixel.w >= 0.0 and pixel.w <= 1.0)
                {
                    if .alphaMode == .Straight
                    {
                        fail ImageProcessingError{"GPU weighted straight RGBAF32 resize needs RGB in [-1, 1] and alpha in [0, 1]"}
                    }
                    fail ImageProcessingError{"GPU weighted premultiplied RGBAF32 resize needs RGB in [-65504, 65504] and alpha in [0, 1]"}
                }
            }
        }
    }

    internal mtd const weightedResizeGpu(width, height: s32, mode: ResizeMode, device: Gpu.IDevice,
                                         crop: WeightedResizeRegion = {})->Image fail
    {
        try .checkWeightedResizeGpu(width, height)
        let region = crop.width != 0 ? crop : WeightedResizeRegion{width: width, height: height}
        if region.left < 0 or region.bottom < 0 or region.width <= 0 or region.height <= 0 or
           region.left > width - region.width or region.bottom > height - region.height
        {
            fail ImageProcessingError{"The requested weighted resize rectangle exceeds the resized image"}
        }
        if not supportsWeightedResizeFloat(device)
        {
            fail ImageProcessingError{"GPU weighted resize needs strict 32-bit floating-point controls"}
        }
        if width == .width and height == .height
        {
            return try .rearrangedGpu({width: region.width, height: region.height,
                                       origin: region.bottom * .width + region.left, rowStep: .width}, device)
        }

        let input = try createImageComputeBuffer(device, .byteCount, .pixels.toSlice())
        defer releaseImageComputeBuffer(device, input)
        let horizontal = weightedResizeAxis(.width, width, mode)
        let horizontalBytes = Slice.asBytes(horizontal.toSlice())
        let columns = try createImageComputeBuffer(device, horizontalBytes.count, horizontalBytes)
        defer releaseImageComputeBuffer(device, columns)
        let vertical = weightedResizeAxis(.height, height, mode)
        let verticalBytes = Slice.asBytes(vertical.toSlice())
        let rows = try createImageComputeBuffer(device, verticalBytes.count, verticalBytes)
        defer releaseImageComputeBuffer(device, rows)

        let between = try createImageComputeBuffer(device, cast(u64, region.width) * cast(u64, .height) * 16)
        defer releaseImageComputeBuffer(device, between)
        let outputBytes = cast(u64, region.width) * cast(u64, region.height) * .bytesPerPixel
        let output = try createImageComputeBuffer(device, outputBytes)
        defer releaseImageComputeBuffer(device, output)
        let readback = try device.createBuffer({size: outputBytes, usage: .CopyDest, memory: .Readback}, [])
        defer device.destroyBuffer(readback)

        var normalized: ImageComputeBuffer
        let bytePixels = .pixelFormat == .RGBA8 or .pixelFormat == .BGRA8
        if bytePixels
        {
            var samples: [256] f32
            for i in samples.count
            {
                samples[i] = cast(f32, i) / 255.0
            }
            let bytes = Slice.asBytes(samples)
            normalized = try createImageComputeBuffer(device, bytes.count, bytes)
        }
        defer if normalized.handle.id { releaseImageComputeBuffer(device, normalized) }

        var compute: Gpu.ComputeContext
        try compute.open(device)
        defer compute.close()
        var tracker: Gpu.ComputeResourceTracker
        var commands: Gpu.CommandList
        let dstWidth  = cast(u32, region.width)
        let dstHeight = cast(u32, region.height)
        let sourceHeight = cast(u32, .height)
        let packedBytes   = bytePixels ? 1_u32 : 0_u32
        let straightAlpha = .alphaMode == .Straight ? 1_u32 : 0_u32
        tracker.transition(ref commands, [Gpu.ComputeAccess.read(input.handle), Gpu.ComputeAccess.read(columns.handle),
                                          Gpu.ComputeAccess.read(normalized.handle), Gpu.ComputeAccess.write(between.handle)])
        try compute.dispatch(ref commands, weightedResizeRows,
                             WeightedResizePush{input.descriptor.index, between.descriptor.index, columns.descriptor.index,
                                                normalized.descriptor.index, cast(u32, .width), dstWidth, sourceHeight, packedBytes, straightAlpha,
                                                cast(u32, region.left)},
                             dstWidth, sourceHeight)
        tracker.transition(ref commands, [Gpu.ComputeAccess.read(between.handle), Gpu.ComputeAccess.read(rows.handle),
                                          Gpu.ComputeAccess.write(output.handle)])
        try compute.dispatch(ref commands, weightedResizeColumns,
                             WeightedResizePush{between.descriptor.index, output.descriptor.index, rows.descriptor.index,
                                                0, dstWidth, dstWidth, dstHeight, packedBytes, straightAlpha, cast(u32, region.bottom)},
                             dstWidth, dstHeight)
        tracker.restore(ref commands)
        commands.barrier(Gpu.Barrier.ofBuffer(output.handle, .AnyRead, .CopySource))
        commands.copyBuffer(output.handle, 0, readback, 0, outputBytes)
        try device.wait(try device.submit({lists: [ref commands]}))
        try device.invalidateBuffer(readback, 0, outputBytes)

        var result = .createSimilar(region.width, region.height)
        let mapped = try device.mapBuffer(readback)
        Slice.copy(result.pixels.toSlice(), mapped[until outputBytes])
        return #move result
    }
}
