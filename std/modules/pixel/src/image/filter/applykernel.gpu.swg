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

#[Swag.Shader.Compute(8, 8)]
private func convolveByteImage(push: ByteKernelPush)
{
    let cell = Swag.Shader.globalInvocationId()
    if cell.x >= cast(u32, push.width) or cell.y >= cast(u32, push.height)
    {
        return
    }

    let x           = cast(s32, cell.x)
    let y           = cast(s32, cell.y)
    let radius      = push.size / 2
    let filterAlpha = push.filterAlpha != 0
    let source      = push.source.items()
    let target      = push.target.items()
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
            let sample  = source[cast(u32, sourceRow + sourceX)]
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
    let center = source[index]
    if filterAlpha
    {
        if coverage == 0
        {
            target[index] = center
            return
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
    target[index] = (center & 0xFF000000_u32) | low | (green << 8) | (high << 16)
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
    // straight RGBA8 and BGRA8 and needs a hardware compute device. If supplied, the device
    // is borrowed for this call.
    // The GPU repeats the nearest border sample and preserves center alpha exactly.
    // Signed or unnormalized kernels match the CPU exactly. Nonnegative normalized kernels'
    // color channels are within one byte of the CPU. Failure leaves the input intact.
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
        try .checkStraightColorCompute()
        let push = try byteKernelArgs(kernel, .width, .height)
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
        try .checkStraightColorCompute()
        let push = try byteKernelArgs(kernel, .width, .height)
        return try .convolveBytesGpu(push, device)
    }

    private mtd const convolveBytesGpu(push: ByteKernelPush, device: Gpu.IDevice)->Image fail
        where waits
    {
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
}
