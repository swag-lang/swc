#global internal

using Core, Core.Math

// The device that encodes textures for the cooks, opened by the first one. Loader workers never submit commands to
// the renderer's device, which has its own resources and submission thread.
#[Swag.NoCopy]
struct TextureCookDevice
{
    mutex:      Swag.Mutex     // Serializes the cooks on the device.
    opened:     bool
    validation: bool
    device:     maybe *VulkanDevice
    encoder:    Pixel.GpuTextureEncoder
}

impl TextureCookDevice
{
    mtd opDrop()
    {
        if let device = .device
        {
            .encoder.close()
            VulkanDevice.close(device)
        }
    }

    // Returns a base level in top-first block order, or empty when the CPU should encode it.
    mtd tryEncode(image: Pixel.Image, format: TextureFormat = .Bc7)->Array!{u8}
    {
        .mutex.lock()
        defer .mutex.unlock()
        if not .opened
        {
            .opened = true
            catch .open() { return {} }
        }

        var result: #returntype
        if .device
        {
            catch
            {
                switch format
                {
                case .Bc4:
                    let red = try .encoder.encodeBc4(image)
                    result.add(red.data())
                case .Bc5:
                    result = try .encoder.encodeNormalPlanes(image)
                case .Bc7:
                    let blocks = try .encoder.encodeBc7(image)
                    result.add(blocks.data())
                default: break
                }
            }
        }

        return result
    }

    private mtd open() fail
    {
        let directory = Path.combine(defaultCacheDirectory(), "texture-cook-vulkan")
        let device    = try openVulkanDevice({cacheDirectory: directory, validation: .validation, shaderFallbacks: false})
        defer #fail VulkanDevice.close(device)
        try .encoder.open(device)
        .device = device
    }
}
