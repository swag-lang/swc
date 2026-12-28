#global #[Swag.StrictSafety]

using Core, Core.Math.Simd

private struct ByteKernelPush
{
    source:        Gpu.Canvas.ConstElements!{u32}
    target:        Gpu.Canvas.Elements!{u32}
    width, height: s32
    size, divisor: s32
    filterAlpha:   u32
    weights:       [25] s32
}

#assert(#sizeof(ByteKernelPush) == 128)

private func readByteKernelPixel!{Rgb: bool}(source: Gpu.Canvas.ConstElements!{u32}, pixel: u32)->u32
{
    #static if Rgb
    {
        let address = pixel * 3
        let word = address / 4
        let shift = (address % 4) * 8
        var color = source[word] >> shift
        if shift > 8
        {
            color |= source[word + 1] << (32 - shift)
        }
        return color & 0x00FF_FFFF_u32
    }
    else
    {
        return source[pixel]
    }
}

private func convolvedBytePixel!{Rgb: bool}(push: ByteKernelPush, x, y: s32)->u32
{
    let radius      = push.size / 2
    let filterAlpha = not Rgb and push.filterAlpha != 0
    var colors: S32x3
    var coverage: s32

    for row in push.size
    {
        // The image buffer is bottom-up, while the coefficients start at the top.
        let sourceY   = Math.clamp(y + radius - row, 0, push.height - 1)
        let sourceRow = sourceY * push.width
        for column in push.size
        {
            let coefficient = push.weights[row * push.size + column]
            if coefficient == 0
            {
                continue
            }

            let sourceX = Math.clamp(x - radius + column, 0, push.width - 1)
            let sample  = readByteKernelPixel!{Rgb}(push.source, cast(u32, sourceRow + sourceX))
            let channels: S32x3 = [cast(s32, sample & 255), cast(s32, (sample >> 8) & 255), cast(s32, (sample >> 16) & 255)]
            if filterAlpha
            {
                let weight = coefficient * cast(s32, sample >> 24)
                colors += channels * weight
                coverage += weight
            }
            else
            {
                colors += channels * coefficient
            }
        }
    }

    let index  = cast(u32, y * push.width + x)
    let center = readByteKernelPixel!{Rgb}(push.source, index)
    if filterAlpha
    {
        if coverage == 0
        {
            return center
        }

        // All terms are nonnegative. Round the associated weighted mean to the nearest byte.
        colors = (colors + coverage / 2) / coverage
    }
    else
    {
        colors /= Math.max(push.divisor, 1)
    }

    let low   = cast(u32, Math.clamp(colors.x, 0, 255))
    let green = cast(u32, Math.clamp(colors.y, 0, 255))
    let high  = cast(u32, Math.clamp(colors.z, 0, 255))
    return (center & 0xFF000000_u32) | low | (green << 8) | (high << 16)
}

#[Swag.Shader.Compute(8, 8)]
private func convolveByteImage(push: ByteKernelPush)
{
    let cell = Swag.Shader.globalInvocationId()
    if cell.x < cast(u32, push.width) and cell.y < cast(u32, push.height)
    {
        push.target[cell.y * cast(u32, push.width) + cell.x] = convolvedBytePixel!{false}(push, cast(s32, cell.x), cast(s32, cell.y))
    }
}

private func rgbKernelGroups(pixels: u32)->u32 => Math.min((pixels + 3) / 4, 4096_u32)

#[Swag.Shader.Compute(8, 8)]
private func convolvePackedRgb(push: ByteKernelPush)
{
    let cell = Swag.Shader.globalInvocationId()
    let width = cast(u32, push.width)
    let pixels = width * cast(u32, push.height)
    let groups = rgbKernelGroups(pixels)
    if cell.x >= groups
    {
        return
    }

    let group = cell.y * groups + cell.x
    let first = group * 4
    if first >= pixels
    {
        return
    }

    // Four RGB pixels occupy three words. Every output word has one writer, even
    // across a row boundary or at the unaligned end of the image.
    var colors: [4] u32
    for lane in 4_u32 where first + lane < pixels
    {
        let index = first + lane
        colors[lane] = convolvedBytePixel!{true}(push, cast(s32, index % width), cast(s32, index / width))
    }
    let word = group * 3
    push.target[word] = colors[0] | (colors[1] << 24)
    if first + 1 < pixels
    {
        push.target[word + 1] = (colors[1] >> 8) | (colors[2] << 16)
    }
    if first + 2 < pixels
    {
        push.target[word + 2] = (colors[2] >> 16) | (colors[3] << 8)
    }
}

private func byteKernelArgs(kernel: Image.Kernel, width, height: s32)->ByteKernelPush fail
{
    let values = cast([..] const s32, kernel)
    if values.count < 2
    {
        fail ImageProcessingError{"GPU convolution needs a predefined 3-by-3 or 5-by-5 kernel"}
    }

    let size = values[0]
    if (size != 3 and size != 5) or values.count != cast(u64, size * size + 2)
    {
        fail ImageProcessingError{"GPU convolution needs a predefined 3-by-3 or 5-by-5 kernel"}
    }

    var push = ByteKernelPush{width: width, height: height, size: size, divisor: values[1],
                              filterAlpha: kernelFiltersAlpha(values) ? 1_u32 : 0_u32}
    var magnitude: s64
    for weight, index in values[2 to]
    {
        magnitude += Math.abs(cast(s64, weight))
        push.weights[index] = weight
    }

    // The largest stock kernel has a weight sum of 159. Even with alpha,
    // the largest accumulated channel fits in a signed word.
    if magnitude > 159
    {
        fail ImageProcessingError{"GPU convolution exceeds the supported kernel weight sum"}
    }
    return push
}

internal func checkByteKernel(kernel: Image.Kernel, width, height: s32) fail
{
    if width > 8 * 65535 or height > 8 * 65535
    {
        fail ImageProcessingError{"GPU convolution exceeds the compute extent"}
    }
    discard try byteKernelArgs(kernel, width, height)
}

internal func recordByteKernelGpu(commands: *Gpu.CommandList, compute: *Gpu.ComputeContext,
                                  source, target: Gpu.Descriptor, kernel: Image.Kernel, width, height: s32) fail
    where ends commands.commands
{
    var push = try byteKernelArgs(kernel, width, height)
    push.source = try Gpu.Canvas.ConstElements!{u32}.fromDescriptor(source)
    push.target = try Gpu.Canvas.Elements!{u32}.fromDescriptor(target)
    try compute.dispatch(commands, convolveByteImage, push, cast(u32, width), cast(u32, height))
}

public impl Image
{
    // Convolves the image and returns the compute placement used.
    //
    // Cpu and Auto use the eager implementation. Gpu accepts the predefined kernels on
    // straight RGB8, BGR8, RGBA8 and BGRA8. A supplied hardware compute device is borrowed.
    // The GPU repeats the nearest border sample and preserves center alpha exactly. RGB8,
    // BGR8 and signed or unnormalized kernels match the CPU exactly. Nonnegative normalized
    // kernels with alpha stay within one color byte of the CPU. Failure leaves the input intact.
    mtd applyKernel(kernel: Kernel, placement: Swag.ComputePlacement, device: maybe *Gpu.VulkanDevice = null)->Swag.ComputePlacement fail
        where lends me
        where ends .pixels
        where ends .workingBuffer
        where waits
    {
        if placement != .Gpu
        {
            .applyKernel(kernel)
            return .Cpu
        }

        var result = try .kernelAppliedOnHardware(kernel, device)
        .applyWorkingImage(ref result)
        return .Gpu
    }

    // Returns a convolved copy and the compute placement used. The copy preserves image metadata.
    // See the fallible [[Pixel.Image.applyKernel]] overload for the precision and device contract.
    mtd withKernelApplied(kernel: Kernel, placement: Swag.ComputePlacement,
                          device: maybe *Gpu.VulkanDevice = null)->struct { image: Image, placement: Swag.ComputePlacement } fail
        where lends me
        where waits
    {
        if placement != .Gpu
        {
            return {.withKernelApplied(kernel), .Cpu}
        }

        var result = try .kernelAppliedOnHardware(kernel, device)
        result.metadata = .metadata
        return {#move result, .Gpu}
    }
}

impl Image
{
    private mtd const kernelAppliedOnHardware(kernel: Kernel, device: maybe *Gpu.VulkanDevice)->Image fail
        where waits
    {
        let push = try .packedByteKernelArgs(kernel)
        if let borrowed = device
        {
            if not borrowed.hasHardwareCompute()
            {
                fail ImageProcessingError{"Image convolution needs a hardware compute device"}
            }
            return try .convolveBytesGpu(push, borrowed)
        }

        let owned = try Gpu.VulkanDevice.open({requireHardwareCompute: true})
        defer Gpu.VulkanDevice.close(owned)
        return try .convolveBytesGpu(push, owned)
    }

    internal mtd const withByteKernelAppliedGpu(kernel: Kernel, device: Gpu.IDevice)->Image fail
        where waits
    {
        let push = try .packedByteKernelArgs(kernel)
        return try .convolveBytesGpu(push, device)
    }

    private mtd const packedByteKernelArgs(kernel: Kernel)->ByteKernelPush fail
    {
        try .checkPixelMapCompute()
        if not .hasStraightByteColors() or .width > 8 * 65535 or .height > 8 * 65535
        {
            fail ImageProcessingError{"GPU convolution requires straight packed byte colors within the compute extent"}
        }
        return try byteKernelArgs(kernel, .width, .height)
    }

    private mtd const convolveBytesGpu(push: ByteKernelPush, device: Gpu.IDevice)->Image fail
        where waits
    {
        if not .pixelFormat.hasAlpha()
        {
            return try .convolvePackedRgbGpu(push, device)
        }

        var result = .createSimilar(.width, .height)
        var compute: Gpu.ComputeContext
        try compute.open(device)
        defer compute.close()
        let bind = func|ref push|(source: Gpu.Canvas.ConstElements!{u32}, target: Gpu.Canvas.Elements!{u32})->ByteKernelPush
        {
            var args = push
            args.source = source
            args.target = target
            return args
        }

        try compute.dispatchTransformBytes(Swag.Shader.of!{ByteKernelPush}(convolveByteImage), .pixels.toSlice(),
                                           result.pixels.toSlice(), bind, cast(u32, push.width), cast(u32, push.height))
        return #move result
    }

    private mtd const convolvePackedRgbGpu(push: ByteKernelPush, device: Gpu.IDevice)->Image fail
        where waits
    {
        let input = try uploadPackedComputeSource(device, .pixels.toSlice())
        defer releaseImageComputeBuffer(device, input)
        var args = push
        args.source = try Gpu.Canvas.ConstElements!{u32}.fromDescriptor(input.descriptor)
        let bind = func|ref args|(target: Gpu.Canvas.Elements!{u32})->ByteKernelPush
        {
            var parameters = args
            parameters.target = target
            return parameters
        }

        let pixels = cast(u32, .width) * cast(u32, .height)
        let width = rgbKernelGroups(pixels)
        let height = ((pixels + 3) / 4 + width - 1) / width
        var result = .createSimilar(.width, .height)
        try result.writePackedCompute(Swag.Shader.of!{ByteKernelPush, .Compute}(convolvePackedRgb), bind, width, height, device)
        return #move result
    }
}
