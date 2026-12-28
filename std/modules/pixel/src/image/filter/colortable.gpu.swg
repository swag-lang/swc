#global #[Swag.StrictSafety]

using Core

private struct ColorTablePush
{
    pixels: Gpu.Canvas.Elements!{u32}
    table:  u32
    width:  u32
    height: u32
    channelWords: u32
}

#[Swag.Shader.Compute(8, 8)]
private func applyColorTableShader(push: ColorTablePush)
{
    let cell = Swag.Shader.globalInvocationId()
    if cell.x >= push.width or cell.y >= push.height
    {
        return
    }

    let index = cell.y * push.width + cell.x
    let word  = push.pixels[index]
    let table = Swag.Shader.readBuffer!{u32}(0, 2, push.table)
    var result = word & 0xFF000000_u32
    for channel in 3_u32
    {
        let shift  = 8 * channel
        let sample = (word >> shift) & 255
        let mapped = (table[channel * push.channelWords + sample / 4] >> (8 * (sample % 4))) & 255
        result |= mapped << shift
    }
    push.pixels[index] = result
}

impl Image
{
    internal mtd const checkStraightByteColorFormat() fail
    {
        if .alphaMode != .Straight or (.pixelFormat != .RGBA8 and .pixelFormat != .BGRA8)
        {
            fail ImageProcessingError{"This GPU image operation supports straight RGBA8 and BGRA8"}
        }
    }

    internal mtd const checkStraightColorCompute() fail
    {
        if not .isValid()
        {
            fail ImageProcessingError{"Image compute needs valid packed pixels"}
        }
        try .checkStraightByteColorFormat()

        // Stay within Vulkan's guaranteed minimum storage range and dispatch dimensions.
        if .byteCount > 128_u64 * 1024 * 1024 or .width > 8 * 65535 or .height > 8 * 65535
        {
            fail ImageProcessingError{"Image compute exceeds the supported extent"}
        }
    }

    internal mtd applyColorTableOnHardware(table: *const ([256] u8), device: maybe *Gpu.VulkanDevice) fail
        where lends me
        where waits
    {
        try .applyColorTableBytesOnHardware(Slice.asBytes(deref table), 0, device)
    }

    internal mtd applyColorTableBytesOnHardware(table: [..] const u8, channelWords: u32, device: maybe *Gpu.VulkanDevice) fail
        where lends me
        where waits
    {
        try .checkStraightColorCompute()
        if let borrowed = device
        {
            if not borrowed.hasHardwareCompute()
            {
                fail ImageProcessingError{"Image color adjustment needs a hardware compute device"}
            }
            try .applyColorTableBytesGpu(borrowed, table, channelWords)
        }
        else
        {
            let owned = try Gpu.VulkanDevice.open({requireHardwareCompute: true})
            defer Gpu.VulkanDevice.close(owned)
            try .applyColorTableBytesGpu(owned, table, channelWords)
        }
    }

    internal mtd applyColorTableGpu(device: Gpu.IDevice, table: *const ([256] u8)) fail
        where lends me
        where waits
    {
        try .applyColorTableBytesGpu(device, Slice.asBytes(deref table), 0)
    }

    internal mtd applyColorTableBytesGpu(device: Gpu.IDevice, tableBytes: [..] const u8, channelWords: u32) fail
        where lends me
        where waits
    {
        let buffer = try device.createBuffer({size: tableBytes.count, usage: .Storage}, tableBytes)
        defer device.destroyBuffer(buffer)
        let descriptor = try device.createBufferDescriptor(buffer, 0, tableBytes.count)
        defer device.destroyDescriptor(descriptor)

        var compute: Gpu.ComputeContext
        try compute.open(device)
        defer compute.close()
        let width  = cast(u32, .width)
        let height = cast(u32, .height)
        let bind = func|width, height, descriptor, channelWords|(pixels: Gpu.Canvas.Elements!{u32})->ColorTablePush => {pixels, descriptor.index, width, height, channelWords}
        try compute.dispatchBufferBytes(Swag.Shader.of!{ColorTablePush}(applyColorTableShader), .pixels.toSlice(), bind, width, height)
    }
}

internal func recordColorTableGpu(commands: *Gpu.CommandList, compute: *Gpu.ComputeContext,
                                  pixels, table: Gpu.Descriptor, width, height: u32) fail
    where ends commands.commands
{
    let elements = try Gpu.Canvas.Elements!{u32}.fromDescriptor(pixels)
    try compute.dispatch(commands, applyColorTableShader, ColorTablePush{elements, table.index, width, height, 0}, width, height)
}
