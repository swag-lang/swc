#global private
#global namespace Vulkan
#global #[Swag.StrictSafety]

using Core

tls var queryImageFormats: maybe PFN_vkGetPhysicalDeviceImageFormatProperties2

impl InstanceTable
{
    mtd setAttachmentProbe(query: PFN_vkGetPhysicalDeviceImageFormatProperties2)
    {
        .vkGetPhysicalDeviceImageFormatProperties2 = query
    }
}

// Simulates a device that supports four framebuffer samples, but only one for an
// integer attachment or for depth sampled by shaders.
#[Swag.CallingConvention(.C)]
func limitAttachmentSamples(physical: VkPhysicalDevice, info: maybe *const VkPhysicalDeviceImageFormatInfo2,
                            properties: maybe *VkImageFormatProperties2)->VkResult
{
    let result = (unwrap queryImageFormats)(physical, info, properties)
    if result == .VK_SUCCESS and info and properties and
       (info.format == .VK_FORMAT_R32_UINT or
        (info.format == .VK_FORMAT_D32_SFLOAT and (info.usage & .VK_IMAGE_USAGE_SAMPLED_BIT) != 0))
    {
        properties.imageFormatProperties.sampleCounts = .VK_SAMPLE_COUNT_1_BIT
    }

    return result
}

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = expect VulkanDevice.open({validation: true, shaderFallbacks: false})
    defer VulkanDevice.close(device)
    if (expect device.chosenTarget({width: 63, height: 24, samples: 4, format: .Rgba16Float})).samples != 4
    {
        return
    }

    queryImageFormats = device.vki.vkGetPhysicalDeviceImageFormatProperties2
    device.vki.setAttachmentProbe(ref limitAttachmentSamples)
    defer device.vki.setAttachmentProbe(unwrap queryImageFormats)
    device.describe()

    let pipeline = expect device.pipelineState({attachments: {color: .Rgba16Float, colorCount: 2, extraColors: [.R32Uint, .Rgba8, .Rgba8], samples: 4}})
    Swag.require(pipeline.variants.count == 1 and pipeline.variants[0].samples == 1)

    let gpu: IDevice = device
    let selection: ITargetSelection = device
    for width in [32_u32, 63]
    {
        let desc = TargetDesc{width: width, height: 24, samples: 4, format: .Rgba16Float, colorCount: 2, extraFormats: [.R32Uint, .Rgba8, .Rgba8]}
        let target = expect gpu.createTarget(desc)
        defer gpu.destroyTarget(target)
        let actual = expect gpu.targetDesc(target)
        let selected = expect selection.selectTarget(desc)
        Swag.require(actual.samples == selected.samples and actual.colorCount == selected.colorCount)
        Swag.require(actual.samples == 1, Format.toString("the mixed HDR and integer target used % samples", actual.samples))
        Swag.require((expect gpu.targetMemory(desc)).size == (expect gpu.targetMemory(actual)).size)

        let sampled = expect gpu.createTarget({width: width, height: 24, samples: 4, format: .Rgba16Float, sampledDepth: true})
        defer gpu.destroyTarget(sampled)
        Swag.require((expect gpu.targetDesc(sampled)).samples == 1)
        let depth = expect gpu.createTargetDepthDescriptor(sampled)
        defer gpu.destroyDescriptor(depth)

        let ordinary = expect gpu.createTarget({width: width, height: 24, samples: 4, format: .Rgba16Float})
        defer gpu.destroyTarget(ordinary)
        Swag.require((expect gpu.targetDesc(ordinary)).samples == 4)
    }

    Swag.require(device.stats().validationMessages == 0)
}
