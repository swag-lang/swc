#global private
#global namespace Vulkan
#global #[Swag.StrictSafety]

using Core

// The loader reports its version, and the selected device exposes the Vulkan 1.3 features
// the engine is built on, queried through one chain of feature structures.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    var context = createTestContext()

    var properties: VkPhysicalDeviceProperties
    context.vki.vkGetPhysicalDeviceProperties(context.physical, ref properties)
    Swag.require(properties.apiVersion >= VK_API_VERSION_1_3)
    Console.printf("vulkan device: % (Vulkan %.%.%)\n",
                   Gpu.Vulkan.toString(properties.deviceName),
                   Gpu.Vulkan.apiVersionMajor(properties.apiVersion),
                   Gpu.Vulkan.apiVersionMinor(properties.apiVersion),
                   Gpu.Vulkan.apiVersionPatch(properties.apiVersion))

    var features11: VkPhysicalDeviceVulkan11Features
    var features12: VkPhysicalDeviceVulkan12Features
    var features13: VkPhysicalDeviceVulkan13Features
    var features:   VkPhysicalDeviceFeatures2
    features.pNext   = ref features11
    features11.pNext = ref features12
    features12.pNext = ref features13
    context.vki.vkGetPhysicalDeviceFeatures2(context.physical, ref features)

    Swag.require(features13.dynamicRendering == VK_TRUE)
    Swag.require(features13.synchronization2 == VK_TRUE)
    Swag.require(features13.maintenance4 == VK_TRUE)
    Swag.require(features12.timelineSemaphore == VK_TRUE)
    Swag.require(features12.bufferDeviceAddress == VK_TRUE)
    Swag.require(features12.descriptorIndexing == VK_TRUE)
    Swag.require(features11.shaderDrawParameters == VK_TRUE)

    // Device commands resolve through the device table, and promoted commands under their core name.
    Swag.require(context.vkd.vkCmdBeginRendering != null)
    Swag.require(context.vkd.vkCmdPipelineBarrier2 != null)
    Swag.require(context.vkd.vkQueueSubmit2 != null)
    Swag.require(context.vkd.vkGetBufferDeviceAddress != null)

    let extensions = expect Gpu.Vulkan.enumerate!{VkExtensionProperties}(func|enumerateExtensions = context.vki.vkEnumerateDeviceExtensionProperties, physical = context.physical|(count: *u32, items: maybe [*] VkExtensionProperties)->VkResult => enumerateExtensions(physical, null, count, items))
    Swag.require(extensions.count > 0)
    context.requireValid()
}

// The loader of the process is loaded once: every call returns the same one, and it reports
// the version a loader of its own reports.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let first  = expect Gpu.Vulkan.Loader.process()
    let second = expect Gpu.Vulkan.Loader.process()
    Swag.require(first == second)
    let own = expect Gpu.Vulkan.Loader.load()
    Swag.require(first.instanceVersion() == own.instanceVersion())
}
