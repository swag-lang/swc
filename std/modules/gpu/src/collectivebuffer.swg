#global #[Swag.StrictSafety]
#global internal

// A device buffer with the storage descriptor shaders read it through.
struct CollectiveBuffer
{
    handle:     BufferHandle
    descriptor: Descriptor
}

impl CollectiveBuffer
{
    mtd const release(device: IDevice)
    {
        device.destroyDescriptor(.descriptor)
        device.destroyBuffer(.handle)
    }
}

func createCollectiveBuffer(device: IDevice, size: u64, usage: BufferUsage, data: [..] const u8 = [])->CollectiveBuffer fail
{
    let handle = try device.createBuffer({size: size, usage: usage}, data)
    defer #fail device.destroyBuffer(handle)
    let descriptor = try device.createBufferDescriptor(handle, 0, size)
    return {handle, descriptor}
}
