#global #[Swag.StrictSafety]

using Core, Core.Math.Simd

private const KeyOutCutoffWords = 256_u32 * 256 / 16

private struct KeyOutPush
{
    pixels:        Gpu.Canvas.Elements!{u32}
    cutoffs:       Gpu.Canvas.ConstElements!{u32}
    ground, axis:  S32x3
    foreground:    u32
    length:        u32
    width, height: u32
}

private func keyOutRationalCutoff(length, alpha, output: u32)->u32
{
    return (output * length + alpha - 1) / alpha
}

private func keyOutNativeCutoff(push: KeyOutPush, alpha, output: u32)->u32
{
    let index = alpha * 256 + output
    let shift = 2 * (index % 16)
    let adjustment = (push.cutoffs[index / 16] >> shift) & 3
    return keyOutRationalCutoff(push.length, alpha, output) + adjustment - 1
}

private func keyOutAlphaOnDevice(push: KeyOutPush, projection: s32, alpha: u32)->u32
{
    if projection <= 0 or alpha == 0
    {
        return 0
    }

    let dot = cast(u32, projection)
    if dot > push.length
    {
        return alpha
    }

    let candidate = dot * alpha / push.length
    if candidate > 0 and dot < keyOutNativeCutoff(push, alpha, candidate)
    {
        return candidate - 1
    }
    if candidate < alpha and dot >= keyOutNativeCutoff(push, alpha, candidate + 1)
    {
        return candidate + 1
    }
    return candidate
}

#[Swag.Shader.Compute(8, 8)]
private func keyOutImageShader(push: KeyOutPush)
{
    let cell = Swag.Shader.globalInvocationId()
    if push.length == 0 or cell.x >= push.width or cell.y >= push.height
    {
        return
    }

    let index = cell.y * push.width + cell.x
    let pixel = push.pixels[index]
    let sample: S32x3 = [cast(s32, pixel & 255), cast(s32, (pixel >> 8) & 255), cast(s32, (pixel >> 16) & 255)]
    let delta = sample - push.ground
    let dot   = delta.x * push.axis.x + delta.y * push.axis.y + delta.z * push.axis.z
    let alpha = keyOutAlphaOnDevice(push, dot, pixel >> 24)
    push.pixels[index] = push.foreground | (alpha << 24)
}

private func makeKeyOutCutoffs(length: u32)->Array!{u32}
{
    var result: #returntype
    if length == 0
    {
        result.resize(1)
        return #move result
    }

    // The byte-channel dot product is an exact integer. The native reciprocal
    // and two multiplications can shift an alpha cutoff by less than one dot
    // product unit at the maximum squared length of 195,075.
    let inverseLength = 1.0_f32 / cast(f32, length)
    result.resize(KeyOutCutoffWords)
    for alpha in 1_u32 until 256_u32
    {
        for output in 1_u32 to alpha
        {
            let at = keyOutRationalCutoff(length, alpha, output)
            var adjustment = 1_u32
            if keyOutByteAlpha(cast(f32, at), inverseLength, cast(u8, alpha)) < output
            {
                adjustment = 2
            }
            else if keyOutByteAlpha(cast(f32, at - 1), inverseLength, cast(u8, alpha)) >= output
            {
                adjustment = 0
            }

            let index = alpha * 256 + output
            result[index / 16] |= adjustment << (2 * (index % 16))
        }
    }
    return #move result
}

private func keyOutByteChannels(color: Color, blueFirst: bool)->S32x3
{
    return blueFirst ? [cast(s32, color.b), cast(s32, color.g), cast(s32, color.r)] :
                       [cast(s32, color.r), cast(s32, color.g), cast(s32, color.b)]
}

public impl Image
{
    // Projects a two-color mark onto its declared foreground and returns the compute placement used.
    //
    // Cpu and Auto use the eager implementation. Gpu accepts straight RGBA8 and BGRA8.
    // The device uses the same byte color and alpha threshold as the CPU, including the native
    // rounding at integer projection boundaries. If supplied, the hardware compute device is
    // borrowed for this call. Failure leaves the previous pixels intact.
    mtd keyOutGround(ground, foreground: Color, placement: Swag.ComputePlacement,
                     device: maybe *Gpu.VulkanDevice = null)->Swag.ComputePlacement fail
        where lends me
        where waits
    {
        if placement != .Gpu
        {
            .keyOutGround(ground, foreground)
            return .Cpu
        }

        try .checkStraightColorCompute()
        if let borrowed = device
        {
            if not borrowed.hasHardwareCompute()
            {
                fail ImageProcessingError{"Image keying needs a hardware compute device"}
            }
            try .keyOutOnDevice(ground, foreground, borrowed)
        }
        else
        {
            let owned = try Gpu.VulkanDevice.open({requireHardwareCompute: true})
            defer Gpu.VulkanDevice.close(owned)
            try .keyOutOnDevice(ground, foreground, owned)
        }
        return .Gpu
    }
}

impl Image
{
    internal mtd keyOutByteGpu(ground, foreground: Color, device: Gpu.IDevice) fail
        where lends me
        where waits
    {
        try .checkStraightColorCompute()
        try .keyOutOnDevice(ground, foreground, device)
    }

    private mtd keyOutOnDevice(ground, foreground: Color, device: Gpu.IDevice) fail
        where lends me
        where waits
    {
        let blueFirst = .pixelFormat == .BGRA8
        let back = keyOutByteChannels(ground, blueFirst)
        let front = keyOutByteChannels(foreground, blueFirst)
        let axis = front - back
        let length = cast(u32, axis.x * axis.x + axis.y * axis.y + axis.z * axis.z)
        let foregroundBytes = cast(u32, front.x) | (cast(u32, front.y) << 8) | (cast(u32, front.z) << 16)

        let cutoffs = makeKeyOutCutoffs(length)
        let bytes = Slice.asBytes(cutoffs.toSlice())
        let table = try createImageComputeBuffer(device, bytes.count, bytes)
        defer releaseImageComputeBuffer(device, table)
        let push = KeyOutPush{cutoffs: try Gpu.Canvas.ConstElements!{u32}.fromDescriptor(table.descriptor),
                              ground: back, axis: axis, length: length, foreground: foregroundBytes,
                              width: cast(u32, .width), height: cast(u32, .height)}
        let bind = func|push|(pixels: Gpu.Canvas.Elements!{u32})->KeyOutPush
        {
            var args = push
            args.pixels = pixels
            return args
        }

        var compute: Gpu.ComputeContext
        try compute.open(device)
        defer compute.close()
        try compute.dispatchBufferBytes(Swag.Shader.of!{KeyOutPush}(keyOutImageShader), .pixels.toSlice(), bind, push.width, push.height)
    }
}
