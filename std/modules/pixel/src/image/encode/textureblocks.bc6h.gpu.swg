#global #[Swag.StrictSafety]

using Core, Core.Math.Simd

public impl GpuTextureEncoder
{
    // Encodes an image into unsigned or signed BC6H HDR blocks on the borrowed device.
    //
    // The image is converted to RGBAF16 sample values and alpha is ignored. Finite RGB values
    // are clamped to the half-float range; unsigned blocks clamp negative values to zero.
    // NaNs become zero. Blocks use the single-subset mode and repeat texels at incomplete edges.
    // The result is top-down. This call waits for the device and fails for an empty image,
    // an unopened encoder, or an image exceeding the device's storage-buffer limit.
    mtd encodeBc6h(image: Image, signed: bool = false)->CompressedTextureSource fail
        where waits
    {
        if let device = .device
        {
            return try .encodeBc6hOn(device, image, signed)
        }

        fail ImageProcessingError{"the texture encoder must be open before it encodes"}
    }
}

private struct Bc6hPush
{
    source:      Gpu.Canvas.ConstElements!{u32}
    destination: Gpu.Canvas.Elements!{u32}
    width:       u32
    height:      u32
    signed:      u32
}

impl GpuTextureEncoder
{
    private mtd encodeBc6hOn(device: Gpu.IDevice, image: Image, signed: bool)->CompressedTextureSource fail
        where waits
    {
        let format = signed ? CompressedTextureFormat.BC6HSigned : .BC6HUnsigned
        let outputSize = try compressedBlockByteCount(format, image.width, image.height)
        var converted: Image
        var source = ref image
        if image.pixelFormat != .RGBAF16
        {
            converted = image.convertedSamplesTo(.RGBAF16)
            source = ref converted
        }

        let pixels = source.pixels.toSlice()
        let limit = device.features().maxStorageBufferBytes
        if pixels.count > limit or outputSize > limit
        {
            fail ImageProcessingError{"the image exceeds the storage buffers of the device"}
        }

        defer #fail .buffers.release(device)
        try .buffers.prepare(device, pixels, outputSize)
        let input = .buffers.input
        let output = .buffers.output
        let readback = .buffers.readback
        let width = cast(u32, image.width)
        let height = cast(u32, image.height)
        let push = Bc6hPush{try Gpu.Canvas.ConstElements!{u32}.fromDescriptor(input.descriptor),
                            try Gpu.Canvas.Elements!{u32}.fromDescriptor(output.descriptor),
                            width, height, signed ? 1 : 0}
        var commands: Gpu.CommandList
        commands.barrier(Gpu.Barrier.ofBuffer(output.handle, .AnyRead, .ShaderWrite))
        try .compute.dispatch(ref commands, fitBc6hBlock, push, (width + 3) / 4, (height + 3) / 4)
        commands.barrier(Gpu.Barrier.ofBuffer(output.handle, .ShaderWrite, .CopySource))
        commands.copyBuffer(output.handle, 0, readback, 0, outputSize)
        commands.barrier(Gpu.Barrier.ofBuffer(output.handle, .CopySource, .AnyRead))
        let lists: [1] *const Gpu.CommandList = [ref commands]
        try device.wait(try device.submit({queue: .Compute, lists: lists}))
        try device.invalidateBuffer(readback, 0, outputSize)
        let mapped = try device.mapBuffer(readback)
        var result = CompressedTextureSource.encodedLevel(image, format)
        result.blocks.add(mapped[until outputSize])
        if .buffers.inputBytes + .buffers.outputBytes > Hardware.freeMemoryShare(0, 64)
        {
            .buffers.release(device)
        }

        return result
    }
}

#[Swag.Shader.Compute(8, 8)]
private func fitBc6hBlock(push: Bc6hPush)
{
    let at          = Swag.Shader.globalInvocationId().xy
    let size: U32x2 = [push.width, push.height]
    let grid        = (size + 3) / 4
    if Swag.vecAny(at >= grid)
    {
        return
    }

    let source = push.source.items()
    var texels: [16] S32x4
    for i in 16_u32
    {
        let corner: U32x2 = [i % 4, i / 4]
        let point         = Swag.min(at * 4 + corner, size - 1)
        let offset        = ((push.height - 1 - point.y) * push.width + point.x) * 2
        let rg            = source[offset]
        let ba            = source[offset + 1]
        texels[i] = [bc6hSample(rg & 0xFFFF, push.signed), bc6hSample(rg >> 16, push.signed), bc6hSample(ba & 0xFFFF, push.signed), 0]
    }

    var bits: BlockWriter
    fitBc6hTexels(ref texels, push.signed, ref bits)
    let output = push.destination.items()
    let offset = (at.y * grid.x + at.x) * 4
    for word in 4_u32
    {
        output[offset + word] = bits.words[word]
    }
}
