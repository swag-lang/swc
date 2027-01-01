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

    // Returns a base level in top-first BC7 order, or empty when the CPU should encode it.
    mtd tryEncode(image: Pixel.Image)->Array!{u8}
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
                let blocks = try .encoder.encodeBc7(image)
                result.add(blocks.data())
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
