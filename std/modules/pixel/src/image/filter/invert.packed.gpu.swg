#global #[Swag.StrictSafety]

using Core

private struct PackedInvertPush
{
    source, target: u32
    sampleCount:    u32
    wordCount:      u32
    gridWidth:      u32
    bits:           u32
    channels:       u32
    hasAlpha:       u32
    premultiplied:  u32
}

#[Swag.Shader.Compute(8, 8)]
private func invertPackedImage(push: PackedInvertPush)
{
    let cell = Swag.Shader.globalInvocationId()
    if cell.x >= push.gridWidth
    {
        return
    }

    let perWord = 32 / push.bits
    let index   = cell.y * push.gridWidth + cell.x
    let first   = index * perWord
    if first >= push.sampleCount
    {
        return
    }

    let source = Swag.Shader.readBuffer!{u32}(0, 2, push.source)
    let target = Swag.Shader.buffer!{u32}(0, 2, push.target)
    let mask   = (1_u32 << push.bits) - 1
    let word   = source[index]
    var output: u32
    for lane in perWord
    {
        let sample  = first + lane
        if sample < push.sampleCount
        {
            let channel = sample % push.channels
            let shift   = lane * push.bits
            let value   = (word >> shift) & mask
            var encoded = value
            if push.hasAlpha == 0 or channel + 1 != push.channels
            {
                if push.premultiplied != 0
                {
                    // In stored integer units, unassociate, invert and reassociate
                    // reduces to alpha minus the sample, then saturates at zero.
                    let alphaAt = sample + (push.channels - 1 - channel)
                    let alpha   = (source[alphaAt / perWord] >> ((alphaAt % perWord) * push.bits)) & mask
                    encoded = alpha - Math.min(alpha, value)
                }
                else
                {
                    encoded = mask - value
                }
            }

            output |= encoded << shift
        }
    }

    target[index] = output
}

// Only signed zero and finite positive samples up to one are valid. Ordered
// positive bit patterns let the validation share the same logic for both layouts.
private func validNormalizedSample(bits, sign, one: u32)->bool
{
    return bits == sign or bits <= one
}

private func unpackInvertFloat(bits: u32, half: bool)->f32
{
    return half ? halfBitsToFloat(bits) : cast #bit(f32, bits)
}

private func packInvertFloat(value: f32, half: bool)->u32
{
    return half ? floatToHalfBits(value) : cast #bit(u32, value)
}

#[Swag.Shader.Compute(8, 8), Swag.Shader.StrictFloat32]
private func invertFloatingImage(push: PackedInvertPush)
{
    let cell = Swag.Shader.globalInvocationId()
    if cell.x >= push.gridWidth
    {
        return
    }

    let index = cell.y * push.gridWidth + cell.x
    if index >= push.wordCount
    {
        return
    }

    let half    = push.bits == 16
    let perWord = half ? 2_u32 : 1_u32
    let mask    = half ? 0xFFFF_u32 : 0xFFFFFFFF_u32
    let sign    = half ? 0x8000_u32 : 0x80000000_u32
    let one     = half ? 0x3C00_u32 : 0x3F800000_u32
    let source  = Swag.Shader.readBuffer!{u32}(0, 2, push.source)
    let target  = Swag.Shader.buffer!{u32}(0, 2, push.target)
    let word    = source[index]
    var output: u32
    var invalid = false

    for lane in perWord
    {
        let sample = index * perWord + lane
        if sample >= push.sampleCount
        {
            break
        }

        let channel = sample % push.channels
        let shift   = lane * push.bits
        let value   = (word >> shift) & mask
        var encoded = value
        if not validNormalizedSample(value, sign, one)
        {
            invalid = true
        }
        else if push.hasAlpha == 0 or channel + 1 != push.channels
        {
            if push.premultiplied == 0
            {
                encoded = packInvertFloat(1.0 - unpackInvertFloat(value, half), half)
            }
            else
            {
                let alphaAt = sample + (push.channels - 1 - channel)
                let alpha   = (source[alphaAt / perWord] >> ((alphaAt % perWord) * push.bits)) & mask
                if not validNormalizedSample(alpha, sign, one) or (value & ~sign) > (alpha & ~sign)
                {
                    invalid = true
                }
                else
                {
                    // In stored units alpha * (1 - value / alpha) becomes alpha - value.
                    // Preserve the sign of a zero alpha without dividing by it.
                    encoded = alpha & ~sign == 0 ? alpha :
                              packInvertFloat(unpackInvertFloat(alpha, half) - unpackInvertFloat(value, half), half)
                }
            }
        }

        output |= encoded << shift
    }

    target[index] = output
    if invalid
    {
        discard Swag.Shader.atomicOr(ref target[push.wordCount], 1)
    }
}

internal func supportsInvertFloat(device: Gpu.IDevice)->bool
{
    let features = device.features()
    return features.float32Rte and features.float32DenormPreserve and features.float32SignedZeroInfNanPreserve
}

impl Image
{
    internal mtd invertPackedGpu(device: Gpu.IDevice) fail
        where lends me
    {
        let bytes = .pixels.toSlice()
        let count = bytes.count
        let fullWords = count & ~3_u64
        let padded = (count + 3) & ~3_u64
        let floating = .pixelFormat.isFloat()
        if floating and not supportsInvertFloat(device)
        {
            fail ImageProcessingError{"GPU float inversion needs strict 32-bit floating-point controls"}
        }
        let outputBytes = floating ? padded + 4 : padded
        let input = try createImageComputeBuffer(device, padded, bytes[until fullWords])
        defer releaseImageComputeBuffer(device, input)
        if fullWords < count
        {
            var tail: [4] u8
            Slice.copy(tail[until count - fullWords], bytes[fullWords to])
            try device.writeBuffer(input.handle, fullWords, tail)
        }

        let output = try createImageComputeBuffer(device, outputBytes)
        defer releaseImageComputeBuffer(device, output)
        if floating
        {
            try device.writeBuffer(output.handle, padded, [0_u8, 0, 0, 0])
        }
        let readback = try device.createBuffer({size: outputBytes, usage: .CopyDest, memory: .Readback}, [])
        defer device.destroyBuffer(readback)

        var compute: Gpu.ComputeContext
        try compute.open(device)
        defer compute.close()
        let words = cast(u32, padded / 4)
        let gridWidth  = Math.min(words, 4096_u32)
        let gridHeight = (words + gridWidth - 1) / gridWidth
        let bits = cast(u32, .pixelFormat.bitDepth())
        let push = PackedInvertPush{source: input.descriptor.index, target: output.descriptor.index,
                                    sampleCount: cast(u32, count / (bits / 8)), wordCount: words,
                                    gridWidth: gridWidth,
                                    bits: bits, channels: cast(u32, .pixelFormat.channels()),
                                    hasAlpha: .pixelFormat.hasAlpha() ? 1_u32 : 0_u32,
                                    premultiplied: .alphaMode == .Premultiplied ? 1_u32 : 0_u32}
        var commands: Gpu.CommandList
        commands.barrier(Gpu.Barrier.ofBuffer(output.handle, .AnyRead, .ShaderWrite))
        if floating
        {
            try compute.dispatch(ref commands, invertFloatingImage, push, gridWidth, gridHeight)
        }
        else
        {
            try compute.dispatch(ref commands, invertPackedImage, push, gridWidth, gridHeight)
        }
        commands.barrier(Gpu.Barrier.ofBuffer(output.handle, .ShaderWrite, .CopySource))
        commands.copyBuffer(output.handle, 0, readback, 0, outputBytes)
        try device.wait(try device.submit({lists: [ref commands]}))
        try device.invalidateBuffer(readback, 0, outputBytes)
        let mapped = try device.mapBuffer(readback)
        if floating and Slice.loadAt!{u32}(mapped, padded) != 0
        {
            fail ImageProcessingError{"GPU float inversion needs finite samples in [0, 1] and premultiplied colors no greater than alpha"}
        }
        Slice.copy(bytes, mapped[until count])
    }
}
