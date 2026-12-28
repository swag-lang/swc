#global #[Swag.StrictSafety]

using Core

private struct PackedInvertPush
{
    source, target: u32
    sampleCount:    u32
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

impl Image
{
    internal mtd invertPackedGpu(device: Gpu.IDevice) fail
        where lends me
    {
        let bytes = .pixels.toSlice()
        let count = bytes.count
        let fullWords = count & ~3_u64
        let padded = (count + 3) & ~3_u64
        let input = try createImageComputeBuffer(device, padded, bytes[until fullWords])
        defer releaseImageComputeBuffer(device, input)
        if fullWords < count
        {
            var tail: [4] u8
            Slice.copy(tail[until count - fullWords], bytes[fullWords to])
            try device.writeBuffer(input.handle, fullWords, tail)
        }

        let output = try createImageComputeBuffer(device, padded)
        defer releaseImageComputeBuffer(device, output)
        let readback = try device.createBuffer({size: padded, usage: .CopyDest, memory: .Readback}, [])
        defer device.destroyBuffer(readback)

        var compute: Gpu.ComputeContext
        try compute.open(device)
        defer compute.close()
        let words = cast(u32, padded / 4)
        let gridWidth  = Math.min(words, 4096_u32)
        let gridHeight = (words + gridWidth - 1) / gridWidth
        let bits = cast(u32, .pixelFormat.bitDepth())
        let push = PackedInvertPush{source: input.descriptor.index, target: output.descriptor.index,
                                    sampleCount: cast(u32, count / (bits / 8)), gridWidth: gridWidth,
                                    bits: bits, channels: cast(u32, .pixelFormat.channels()),
                                    hasAlpha: .pixelFormat.hasAlpha() ? 1_u32 : 0_u32,
                                    premultiplied: .alphaMode == .Premultiplied ? 1_u32 : 0_u32}
        var commands: Gpu.CommandList
        commands.barrier(Gpu.Barrier.ofBuffer(output.handle, .AnyRead, .ShaderWrite))
        try compute.dispatch(ref commands, invertPackedImage, push, gridWidth, gridHeight)
        commands.barrier(Gpu.Barrier.ofBuffer(output.handle, .ShaderWrite, .CopySource))
        commands.copyBuffer(output.handle, 0, readback, 0, padded)
        try device.wait(try device.submit({lists: [ref commands]}))
        try device.invalidateBuffer(readback, 0, padded)
        let mapped = try device.mapBuffer(readback)
        Slice.copy(bytes, mapped[until count])
    }
}
