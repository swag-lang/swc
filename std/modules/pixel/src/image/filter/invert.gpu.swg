#global #[Swag.StrictSafety]

using Core

public impl Image
{
    // Inverts color channels using the requested placement and preserves alpha.
    //
    // Returns the placement that ran the operation. Auto currently uses the native CPU path.
    // Cpu and Auto use the same image formats as the eager [[Pixel.Image.invert]].
    // Gpu requires a compatible hardware adapter and a valid, straight RGBA8 or BGRA8 image
    // within the compute buffer and grid limits. A supplied device is borrowed until the
    // operation returns. With no device, Gpu opens and closes one for this operation.
    // If Gpu fails, the image retains its original pixels and metadata.
    mtd invert(placement: Swag.ComputePlacement, device: maybe *Gpu.VulkanDevice = null)->Swag.ComputePlacement fail
        where lends me
        where waits
    {
        if placement != .Gpu
        {
            .invert()
            return .Cpu
        }

        try .checkInvertGpu()
        if let borrowed = device
        {
            if not borrowed.hasHardwareCompute()
            {
                fail ImageProcessingError{"Image inversion needs a hardware compute device"}
            }
            try .invertGpu(borrowed)
        }
        else
        {
            let owned = try Gpu.VulkanDevice.open({requireHardwareCompute: true})
            defer Gpu.VulkanDevice.close(owned)
            try .invertGpu(owned)
        }
        return .Gpu
    }
}

// A requested image operation cannot run with the chosen placement.
public struct ImageProcessingError
{
    public using base: Swag.BaseError     // Error message and source location.
}

private struct InvertImagePush
{
    descriptor: u32
    width:      u32
    height:     u32
}

#[Swag.Shader(.Compute), Swag.Workgroup(8, 8)]
private func invertImageShader(push: InvertImagePush)
{
    let cell = Swag.Gpu.globalInvocationId()
    if cell.x >= push.width or cell.y >= push.height
    {
        return
    }

    let index = cell.y * push.width + cell.x
    let pixels = Swag.Gpu.buffer!{u32}(0, 2, push.descriptor)
    pixels[index] ^= InvertColorMask
}

impl Image
{
    private mtd const checkInvertGpu() fail
    {
        if not .isValid()
        {
            fail ImageProcessingError{"Image inversion needs valid packed pixels"}
        }
        if .alphaMode != .Straight or (.pixelFormat != .RGBA8 and .pixelFormat != .BGRA8)
        {
            fail ImageProcessingError{"GPU image inversion supports straight RGBA8 and BGRA8"}
        }

        // Stay within Vulkan's guaranteed minimum storage range and dispatch dimensions.
        if .byteCount > 128_u64 * 1024 * 1024 or .width > 8 * 65535 or .height > 8 * 65535
        {
            fail ImageProcessingError{"Image inversion exceeds the supported compute extent"}
        }
    }

    internal mtd invertGpu(device: Gpu.IDevice) fail
        where lends me
    {
        let bytes = .pixels.toSlice()
        let count = bytes.count
        let buffer = try device.createBuffer({size: count, usage: .Storage | .CopySource}, bytes)
        defer device.destroyBuffer(buffer)
        let readback = try device.createBuffer({size: count, usage: .CopyDest, memory: .Readback}, [])
        defer device.destroyBuffer(readback)
        let descriptor = try device.createBufferDescriptor(buffer, 0, count)
        defer device.destroyDescriptor(descriptor)
        let shader = Swag.shaderOf(invertImageShader)
        let pipeline = try device.createComputePipeline({shaders: {compute: shader}})
        defer device.destroyPipeline(pipeline)

        let width  = cast(u32, .width)
        let height = cast(u32, .height)
        var commands: Gpu.CommandList
        commands.barrier(Gpu.Barrier.ofBuffer(buffer, .AnyRead, .ShaderWrite))
        commands.setPipeline(pipeline)
        commands.setPushConstants(InvertImagePush{descriptor.index, width, height})
        commands.dispatchInvocations(shader, width, height)
        commands.barrier(Gpu.Barrier.ofBuffer(buffer, .ShaderWrite, .CopySource))
        commands.copyBuffer(buffer, 0, readback, 0, count)
        let lists: [1] *const Gpu.CommandList = [ref commands]
        try device.wait(try device.submit({lists: lists}))
        try device.invalidateBuffer(readback, 0, count)
        let result = try device.mapBuffer(readback)
        Slice.copy(bytes, result[until count])
    }
}
