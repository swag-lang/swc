#global private

using Core, Gpu.Vulkan

var g_Refusal: VkResult     // What the refusing entry points return.

#[Swag.CallingConvention(.C)]
func refuseImage(_: VkDevice, _: maybe *const VkImageCreateInfo, _: maybe *const VkAllocationCallbacks, _: maybe *VkImage)->VkResult => g_Refusal

#[Swag.CallingConvention(.C)]
func refuseMemory(_: VkDevice, _: maybe *const VkMemoryAllocateInfo, _: maybe *const VkAllocationCallbacks, _: maybe *VkDeviceMemory)->VkResult => g_Refusal

impl DeviceTable
{
    // Replaces the entry points a streamed image needs from the driver's memory.
    mtd setImageEntries(create: PFN_vkCreateImage, allocate: PFN_vkAllocateMemory)
    {
        .vkCreateImage    = create
        .vkAllocateMemory = allocate
    }
}

// Prepares an image to the end, and reports whether the driver's refusal kept its kind.
func prepareImage(device: *VulkanDevice)->struct {ready, budget, native: bool}
{
    // Large enough to need its own allocation from the driver.
    let desc = TextureDesc{width: 8192, height: 4096, format: .Rgba8, mipmaps: false}
    let job  = unwrap device.prepareStreamedImage([desc, {}, {}])
    defer
    {
        job.work.wait()
        job.cancelled = true
        device.collectImagePreparations(true)
    }

    var result: #returntype
    for _ in 2
    {
        job.work.wait()
        catch { result.ready = try device.advanceStreamedImage(job) } as error
        {
            result.budget = error is GpuMemoryBudgetError
            result.native = error is ResultError
            break
        }
    }

    return result
}

// A driver without memory for a streamed image refuses it as the memory budget does, whether the
// image or its memory failed, and the next attempt works. A lost device stays an error of its own.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = expect VulkanDevice.open({validation: true, shaderFallbacks: false})
    defer
    {
        let messages = device.stats().validationMessages
        VulkanDevice.close(device)
        Swag.require(messages == 0, "the Vulkan validation layer reported messages")
    }
    Swag.require(prepareImage(device).ready)

    let createImage    = device.vkd.vkCreateImage
    let allocateMemory = device.vkd.vkAllocateMemory
    defer device.vkd.setImageEntries(createImage, allocateMemory)

    for refusal in [VkResult.VK_ERROR_OUT_OF_DEVICE_MEMORY, .VK_ERROR_DEVICE_LOST]
    {
        g_Refusal = refusal
        let lost = refusal == .VK_ERROR_DEVICE_LOST
        device.vkd.setImageEntries(ref refuseImage, allocateMemory)
        let image = prepareImage(device)
        device.vkd.setImageEntries(createImage, allocateMemory)
        Swag.require(not image.ready and image.budget == not lost and image.native == lost)

        device.vkd.setImageEntries(createImage, ref refuseMemory)
        let memory = prepareImage(device)
        device.vkd.setImageEntries(createImage, allocateMemory)
        Swag.require(not memory.ready and memory.budget == not lost and memory.native == lost)
    }

    Swag.require(prepareImage(device).ready, "the device does not recover from a refused image")
}
