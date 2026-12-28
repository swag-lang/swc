#global #[Swag.StrictSafety]

using Core

public impl Image
{
    // Turns the image upright from an EXIF Orientation using the requested placement.
    //
    // Returns the placement used. Cpu and Auto use the eager [[Pixel.Image.orient]] implementation.
    // Gpu requires a valid packed image and a hardware compute device. It preserves the encoded
    // pixel samples exactly and updates their geometry and EXIF metadata as the eager call does.
    // A device supplied by the caller is borrowed for this call. Otherwise Gpu opens and closes one.
    // Failed GPU processing leaves the image pixels, geometry and metadata intact.
    mtd orient(orientation: u32, placement: Swag.ComputePlacement, device: maybe *Gpu.VulkanDevice = null, keepWorkingBuffer = true)->Swag.ComputePlacement fail
        where lends me
        where ends .pixels
        where ends .workingBuffer
        where waits
    {
        if placement != .Gpu
        {
            .orient(orientation, keepWorkingBuffer)
            return .Cpu
        }

        if not .isValid() or .byteCount > 128_u64 * 1024 * 1024
        {
            fail ImageProcessingError{"GPU orientation needs valid packed pixels within the compute buffer limit"}
        }

        if let borrowed = device
        {
            if not borrowed.hasHardwareCompute()
            {
                fail ImageProcessingError{"Image orientation needs a hardware compute device"}
            }
            try .orientGpu(orientation, borrowed, keepWorkingBuffer)
        }
        else
        {
            let owned = try Gpu.VulkanDevice.open({requireHardwareCompute: true})
            defer Gpu.VulkanDevice.close(owned)
            try .orientGpu(orientation, owned, keepWorkingBuffer)
        }
        return .Gpu
    }
}

private struct OrientImagePush
{
    source:      u32
    target:      u32
    width:       u32
    height:      u32
    targetWidth: u32
    pixelBytes:  u32
    bytes:       u32
    gridWidth:   u32
    orientation: u32
}

// Both row indices count from the top while applying the EXIF mapping.
private func orientationSource(push: OrientImagePush, targetPixel: u32)->u32
{
    let x = targetPixel % push.targetWidth
    let y = (push.orientation >= 5 and push.orientation <= 8 ? push.width : push.height) - 1 - targetPixel / push.targetWidth
    let right = push.width - 1
    let bottom = push.height - 1
    var sx = x
    var sy = y
    switch push.orientation
    {
    case 2:
        sx = right - x
    case 3:
        sx = right - x
        sy = bottom - y
    case 4:
        sy = bottom - y
    case 5:
        sx = y
        sy = x
    case 6:
        sx = y
        sy = bottom - x
    case 7:
        sx = right - y
        sy = bottom - x
    case 8:
        sx = right - y
        sy = x
    }
    return (bottom - sy) * push.width + sx
}

#[Swag.Shader.Compute(8, 8)]
private func orientImageShader(push: OrientImagePush)
{
    let cell = Swag.Shader.globalInvocationId()
    if cell.x >= push.gridWidth
    {
        return
    }

    // One invocation writes a whole storage word. Three-byte pixels can span two words.
    let index = cell.y * push.gridWidth + cell.x
    let offset = index * 4
    if offset >= push.bytes
    {
        return
    }

    let source = Swag.Shader.readBuffer!{u32}(0, 2, push.source)
    let target = Swag.Shader.buffer!{u32}(0, 2, push.target)
    if push.pixelBytes % 4 == 0
    {
        let pixel = orientationSource(push, offset / push.pixelBytes)
        let from = pixel * push.pixelBytes + offset % push.pixelBytes
        target[index] = source[from / 4]
        return
    }

    var word: u32
    for lane in 4_u32
    {
        let byteIndex = offset + lane
        if byteIndex < push.bytes
        {
            let pixel = orientationSource(push, byteIndex / push.pixelBytes)
            let from  = pixel * push.pixelBytes + byteIndex % push.pixelBytes
            let sample = (source[from / 4] >> ((from % 4) * 8)) & 255
            word |= sample << (lane * 8)
        }
    }
    target[index] = word
}

impl Image
{
    internal mtd orientGpu(orientation: u32, device: Gpu.IDevice, keepWorkingBuffer = true) fail
        where lends me
        where ends .pixels
        where ends .workingBuffer
    {
        let bytes = .byteCount
        let storageBytes = (bytes + 3) & ~3_u64
        let pixels = .pixels.toSlice()
        let fullWords = bytes & ~3_u64
        let input = try device.createBuffer({size: storageBytes, usage: .Storage}, pixels[until fullWords])
        defer device.destroyBuffer(input)
        if fullWords < bytes
        {
            var tail: [4] u8
            Slice.copy(tail[until bytes - fullWords], pixels[fullWords to])
            try device.writeBuffer(input, fullWords, tail)
        }
        let output = try device.createBuffer({size: storageBytes, usage: .Storage | .CopySource}, [])
        defer device.destroyBuffer(output)
        let readback = try device.createBuffer({size: storageBytes, usage: .CopyDest, memory: .Readback}, [])
        defer device.destroyBuffer(readback)
        let source = try device.createBufferDescriptor(input, 0, storageBytes)
        defer device.destroyDescriptor(source)
        let target = try device.createBufferDescriptor(output, 0, storageBytes)
        defer device.destroyDescriptor(target)

        var compute: Gpu.ComputeContext
        try compute.open(device)
        defer compute.close()

        let transposed = orientation >= 5 and orientation <= 8
        let width  = transposed ? .height : .width
        let height = transposed ? .width : .height
        let wordCount = cast(u32, storageBytes / 4)
        let gridWidth = Math.min(wordCount, 4096_u32)
        let gridHeight = (wordCount + gridWidth - 1) / gridWidth
        let push = OrientImagePush{source.index, target.index, cast(u32, .width), cast(u32, .height),
                                   cast(u32, width), cast(u32, .bytesPerPixel), cast(u32, bytes), gridWidth, orientation}
        var commands: Gpu.CommandList
        commands.barrier(Gpu.Barrier.ofBuffer(output, .AnyRead, .ShaderWrite))
        try compute.dispatch(ref commands, orientImageShader, push, gridWidth, gridHeight)
        commands.barrier(Gpu.Barrier.ofBuffer(output, .ShaderWrite, .CopySource))
        commands.copyBuffer(output, 0, readback, 0, storageBytes)
        let lists: [1] *const Gpu.CommandList = [ref commands]
        try device.wait(try device.submit({lists: lists}))
        try device.invalidateBuffer(readback, 0, storageBytes)
        let mapped = try device.mapBuffer(readback)

        var result = .takeWorkingImage(width, height, .pixelFormat)
        Slice.copy(result.pixels.toSlice(), mapped[until bytes])
        .applyWorkingImage(ref result)
        if orientation >= 2 and orientation <= 8
        {
            Exif.resetOrientation(ref .metadata)
        }
        if not keepWorkingBuffer
        {
            .freeWorkingBuffer()
        }
    }
}
