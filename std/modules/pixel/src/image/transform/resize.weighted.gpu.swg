#global #[Swag.StrictSafety]

using Core, Core.Math, Core.Math.Simd

internal const WeightedResizeMaxSide = 16_384

private struct WeightedResizePush
{
    source, target: u32
    weights:        u32
    normalized:     u32
    sourceWidth:    u32
    width, height:  u32
    packedBytes:    u32
    rgbFloats:      u32
    straightAlpha:  u32
    targetStart:    u32
}

// A rectangle in the resized image's bottom-up storage coordinates.
internal struct WeightedResizeRegion
{
    left, bottom:  s32
    width, height: s32
}

internal struct WeightedResizePass
{
    sourceWidth, sourceHeight: s32
    width, height:             s32
    region:                    WeightedResizeRegion
    mode:                      Image.ResizeMode
    bytePixels:                bool
    grayFloats:                bool
    rgbFloats:                 bool
    straightAlpha:             bool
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
    else if push.rgbFloats != 0
    {
        let pixels = Swag.Shader.readBuffer!{f32}(0, 2, push.source)
        var rgb: F32x3
        for i in count
        {
            let offset = (first + i) * 3
            let sample = cast(F32x3, [pixels[offset], pixels[offset + 1], pixels[offset + 2]])
            rgb = accumulateResizeRgb(rgb, sample, cast #bit(f32, table[start + i]))
        }
        sum = [rgb, 0.0]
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
    let index = at.y * push.width + at.x
    if push.rgbFloats != 0
    {
        var rgb: F32x3
        for i in count
        {
            let value = pixels[(first + i) * push.width + at.x]
            rgb = accumulateResizeRgb(rgb, value.xyz, cast #bit(f32, table[start + i]))
        }
        let target = Swag.Shader.buffer!{f32}(0, 2, push.target)
        target[index * 3]     = rgb.x
        target[index * 3 + 1] = rgb.y
        target[index * 3 + 2] = rgb.z
        return
    }

    var sum: F32x4
    for i in count
    {
        let weight = cast #bit(f32, table[start + i])
        sum += pixels[(first + i) * push.width + at.x] * weight
    }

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

private struct WeightedResizeGrayPush
{
    source, target, weights: u32
    sourceWidth:             u32
    width, height:           u32
    targetStart:             u32
    vertical:                u32
}

#[Swag.Shader.Compute(8, 8), Swag.Shader.StrictFloat32]
private func weightedResizeGray(push: WeightedResizeGrayPush)
{
    let at = Swag.Shader.globalInvocationId()
    if at.x >= push.width or at.y >= push.height
    {
        return
    }

    let table = Swag.Shader.readBuffer!{u32}(0, 2, push.weights)
    let pixels = Swag.Shader.readBuffer!{f32}(0, 2, push.source)
    let vertical = push.vertical != 0
    let header = 3 * ((vertical ? at.y : at.x) + push.targetStart)
    let first  = vertical ? table[header] * push.sourceWidth + at.x : at.y * push.sourceWidth + table[header]
    let stride = vertical ? push.sourceWidth : 1_u32
    let start  = table[header + 1]
    let count  = table[header + 2]
    var sum: f32
    for i in count
    {
        let factor = cast #bit(f32, table[start + i])
        sum = accumulateResizeSample(sum, pixels[first + i * stride], factor)
    }

    // The eager GrayF32 pass stores Rec.709 luminance even for three equal channels.
    let target = Swag.Shader.buffer!{f32}(0, 2, push.target)
    target[at.y * push.width + at.x] = pixelLuminance({sum, sum, sum, 1})
}

internal func supportsWeightedResizeFloat(device: Gpu.IDevice)->bool
{
    let features = device.features()
    return features.float32Rte and features.float32DenormPreserve and features.float32SignedZeroInfNanPreserve
}

private func keepResizeBuffer(device: Gpu.IDevice, buffers: *Array!{ImageComputeBuffer},
                              byteCount: u64, contents: [..] const u8 = [])->ImageComputeBuffer fail
    where ends buffers
{
    let buffer = try createImageComputeBuffer(device, byteCount, contents)
    buffers.add(buffer)
    return buffer
}

internal func recordWeightedResizeGpu(commands: *Gpu.CommandList, compute: *Gpu.ComputeContext,
                                      tracker: *Gpu.ComputeResourceTracker, device: Gpu.IDevice,
                                      buffers: *Array!{ImageComputeBuffer}, input, output: ImageComputeBuffer,
                                      pass: WeightedResizePass)->u64 fail
    where ends commands.commands
    where ends tracker
    where ends buffers
{
    let horizontal = weightedResizeAxis(pass.sourceWidth, pass.width, pass.mode)
    let horizontalBytes = Slice.asBytes(horizontal.toSlice())
    let columns = try keepResizeBuffer(device, buffers, horizontalBytes.count, horizontalBytes)
    let vertical = weightedResizeAxis(pass.sourceHeight, pass.height, pass.mode)
    let verticalBytes = Slice.asBytes(vertical.toSlice())
    let rows = try keepResizeBuffer(device, buffers, verticalBytes.count, verticalBytes)
    let dstWidth  = cast(u32, pass.region.width)
    let dstHeight = cast(u32, pass.region.height)
    let sourceHeight = cast(u32, pass.sourceHeight)
    let scratchPixelBytes = pass.grayFloats ? 4_u64 : 16_u64
    let between = try keepResizeBuffer(device, buffers, cast(u64, dstWidth) * sourceHeight * scratchPixelBytes)

    var uploaded = horizontalBytes.count + verticalBytes.count
    if pass.grayFloats
    {
        tracker.transition(commands, [Gpu.ComputeAccess.read(input.handle), Gpu.ComputeAccess.read(columns.handle),
                                       Gpu.ComputeAccess.write(between.handle)])
        try compute.dispatch(commands, weightedResizeGray,
                             WeightedResizeGrayPush{input.descriptor.index, between.descriptor.index, columns.descriptor.index,
                                                     cast(u32, pass.sourceWidth), dstWidth, sourceHeight, cast(u32, pass.region.left), 0},
                             dstWidth, sourceHeight)
        tracker.transition(commands, [Gpu.ComputeAccess.read(between.handle), Gpu.ComputeAccess.read(rows.handle),
                                       Gpu.ComputeAccess.write(output.handle)])
        try compute.dispatch(commands, weightedResizeGray,
                             WeightedResizeGrayPush{between.descriptor.index, output.descriptor.index, rows.descriptor.index,
                                                     dstWidth, dstWidth, dstHeight, cast(u32, pass.region.bottom), 1},
                             dstWidth, dstHeight)
        return uploaded
    }

    var normalized: ImageComputeBuffer
    if pass.bytePixels
    {
        var samples: [256] f32
        for i in samples.count
        {
            samples[i] = cast(f32, i) / 255.0
        }
        let bytes = Slice.asBytes(samples)
        normalized = try keepResizeBuffer(device, buffers, bytes.count, bytes)
        uploaded += bytes.count
    }

    let packedBytes   = pass.bytePixels ? 1_u32 : 0_u32
    let rgbFloats     = pass.rgbFloats ? 1_u32 : 0_u32
    let straightAlpha = pass.straightAlpha ? 1_u32 : 0_u32
    tracker.transition(commands, [Gpu.ComputeAccess.read(input.handle), Gpu.ComputeAccess.read(columns.handle),
                                   Gpu.ComputeAccess.read(normalized.handle), Gpu.ComputeAccess.write(between.handle)])
    try compute.dispatch(commands, weightedResizeRows,
                         WeightedResizePush{input.descriptor.index, between.descriptor.index, columns.descriptor.index,
                                            normalized.descriptor.index, cast(u32, pass.sourceWidth), dstWidth, sourceHeight,
                                            packedBytes, rgbFloats, straightAlpha, cast(u32, pass.region.left)},
                         dstWidth, sourceHeight)
    tracker.transition(commands, [Gpu.ComputeAccess.read(between.handle), Gpu.ComputeAccess.read(rows.handle),
                                   Gpu.ComputeAccess.write(output.handle)])
    try compute.dispatch(commands, weightedResizeColumns,
                         WeightedResizePush{between.descriptor.index, output.descriptor.index, rows.descriptor.index,
                                            0, dstWidth, dstWidth, dstHeight, packedBytes, rgbFloats, straightAlpha, cast(u32, pass.region.bottom)},
                         dstWidth, dstHeight)
    return uploaded
}

internal func validWeightedResizeExtent(sourceWidth, sourceHeight, width, height: s32,
                                       bytesPerPixel: u8, scratchPixelBytes: u64 = 16)->bool
{
    return width > 0 and height > 0 and
           width <= WeightedResizeMaxSide and height <= WeightedResizeMaxSide and
           sourceWidth <= WeightedResizeMaxSide and sourceHeight <= WeightedResizeMaxSide and
           cast(u64, width) * cast(u64, sourceHeight) * scratchPixelBytes <= ImageMapStorageBytes and
           cast(u64, width) * cast(u64, height) * bytesPerPixel <= ImageMapStorageBytes
}

impl Image
{
    internal mtd const checkWeightedResizeFormat() fail
    {
        let packed = .pixelFormat == .RGBA8 or .pixelFormat == .BGRA8
        let floats = .pixelFormat == .RGBF32 or .pixelFormat == .RGBAF32
        let gray = .pixelFormat == .GrayF32
        if not floats and not ((packed or gray) and .alphaMode == .Straight)
        {
            fail ImageProcessingError{"GPU weighted resize supports straight RGBA8/BGRA8/GrayF32, RGBF32 and RGBAF32"}
        }
    }

    #[Swag.StrictFloat]
    internal mtd const checkWeightedResizeGpu(width, height: s32) fail
    {
        try .checkPixelMapCompute()
        try .checkWeightedResizeFormat()

        let scratchPixelBytes = .pixelFormat == .GrayF32 ? 4_u64 : 16_u64
        if not validWeightedResizeExtent(.width, .height, width, height, .bytesPerPixel, scratchPixelBytes)
        {
            fail ImageProcessingError{"Weighted resize exceeds the compute extent limits"}
        }

        if .pixelFormat == .GrayF32 or .pixelFormat == .RGBF32
        {
            let bytes = .pixels.toSlice()
            for index in .byteCount / 4
            {
                let sample = Slice.loadAt!{f32}(bytes, index * 4)
                if not (sample >= -1.0 and sample <= 1.0)
                {
                    fail ImageProcessingError{"GPU weighted GrayF32 and RGBF32 resize needs samples in [-1, 1]"}
                }
            }
        }
        else if .pixelFormat == .RGBAF32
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

        var buffers: Array!{ImageComputeBuffer}
        defer
        {
            for buffer in buffers
            {
                releaseImageComputeBuffer(device, buffer)
            }
        }
        let input = try keepResizeBuffer(device, ref buffers, .byteCount, .pixels.toSlice())
        let outputBytes = cast(u64, region.width) * cast(u64, region.height) * .bytesPerPixel
        let output = try keepResizeBuffer(device, ref buffers, outputBytes)
        let readback = try device.createBuffer({size: outputBytes, usage: .CopyDest, memory: .Readback}, [])
        defer device.destroyBuffer(readback)
        var compute: Gpu.ComputeContext
        try compute.open(device)
        defer compute.close()
        var tracker: Gpu.ComputeResourceTracker
        var commands: Gpu.CommandList
        let pass = WeightedResizePass{sourceWidth: .width, sourceHeight: .height, width: width, height: height,
                                      region: region, mode: mode, bytePixels: .pixelFormat == .RGBA8 or .pixelFormat == .BGRA8,
                                      grayFloats: .pixelFormat == .GrayF32, rgbFloats: .pixelFormat == .RGBF32,
                                      straightAlpha: .pixelFormat.hasAlpha() and .alphaMode == .Straight}
        discard try recordWeightedResizeGpu(ref commands, ref compute, ref tracker, device, ref buffers, input, output, pass)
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
