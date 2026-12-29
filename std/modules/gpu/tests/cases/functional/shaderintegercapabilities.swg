#global private
#global #[Swag.StrictSafety]

using Core, Vulkan

// An admission profile checks the complete capability, including its enabling prerequisites.
#test
{
    var core: VkPhysicalDeviceFeatures
    var features12 = VkPhysicalDeviceVulkan12Features{shaderBufferInt64Atomics: VK_TRUE, drawIndirectCount: VK_TRUE}
    let atomics = VulkanCoreRequirements.BufferInt64Atomics | .SharedInt64Atomics
    let both    = atomics | .IndirectCount
    Swag.require(missingVulkanCoreRequirement(.None, ref core, ref features12) == "")
    Swag.require(missingVulkanCoreRequirement(.ShaderInt64, ref core, ref features12) == "shaderInt64")
    Swag.require(missingVulkanCoreRequirement(both, ref core, ref features12) == "shaderBufferInt64Atomics")

    core.shaderInt64 = VK_TRUE
    Swag.require(missingVulkanCoreRequirement(both, ref core, ref features12) == "shaderSharedInt64Atomics")
    features12.shaderSharedInt64Atomics = VK_TRUE
    core.multiDrawIndirect = VK_TRUE
    Swag.require(missingVulkanCoreRequirement(both, ref core, ref features12) == "multi-draw indirect count")
    core.drawIndirectFirstInstance = VK_TRUE
    Swag.require(missingVulkanCoreRequirement(both, ref core, ref features12) == "")
}

// Each supported preference counts once, before the existing discrete-device tie breaker.
#test
{
    let preferred   = VulkanCoreRequirements.BufferInt64Atomics | .IndirectCount
    let discrete    = VkPhysicalDeviceType.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU
    let integrated  = VkPhysicalDeviceType.VK_PHYSICAL_DEVICE_TYPE_INTEGRATED_GPU
    var core: VkPhysicalDeviceFeatures
    var features12  = VkPhysicalDeviceVulkan12Features{shaderBufferInt64Atomics: VK_TRUE, drawIndirectCount: VK_TRUE}
    let unsupported = preferred & supportedVulkanCoreFeatures(ref core, ref features12)
    Swag.require(not unsupported)
    Swag.require(vulkanAdapterRank(discrete, unsupported) > vulkanAdapterRank(integrated, unsupported))

    core.shaderInt64 = VK_TRUE
    let one = preferred & supportedVulkanCoreFeatures(ref core, ref features12)
    Swag.require(one == .BufferInt64Atomics)
    Swag.require(vulkanAdapterRank(integrated, one) > vulkanAdapterRank(discrete, unsupported))
    Swag.require(vulkanAdapterRank(discrete, one) > vulkanAdapterRank(integrated, one))

    core.multiDrawIndirect         = VK_TRUE
    core.drawIndirectFirstInstance = VK_TRUE
    let both = preferred & supportedVulkanCoreFeatures(ref core, ref features12)
    Swag.require(both == preferred)
    Swag.require(vulkanAdapterRank(integrated, both) > vulkanAdapterRank(discrete, one))
}

#test
{
    // Compute-only 64-bit integer support must survive without any atomic support.
    let integerWords = [0x07230203_u32, 0x00010600, 0, 1, 0,
                        0x00020011, 1, 0x00020011, 11]
    let atomicWords = [0x07230203_u32, 0x00010600, 0, 1, 0,
                       0x00020011, 1, 0x00020011, 11, 0x00020011, 12]
    var core = VkPhysicalDeviceFeatures{shaderInt64: VK_TRUE}
    var features12: VkPhysicalDeviceVulkan12Features
    var caps: DeviceFeatures
    readVulkanShaderIntegerFeatures(ref caps, ref core, ref features12)
    Swag.require(caps.shaderInt64)
    Swag.require(not caps.fragmentInt64Atomics and not caps.bufferInt64Atomics and not caps.sharedInt64Atomics)
    expect checkShaderIntegerCapabilities(integerWords, caps)
    requireError(try checkShaderIntegerCapabilities(atomicWords, caps), Errors.BadParameterError,
                 "The shader requires 64-bit integer atomics")

    features12.shaderBufferInt64Atomics = VK_TRUE
    readVulkanShaderIntegerFeatures(ref caps, ref core, ref features12)
    Swag.require(caps.shaderInt64 and caps.bufferInt64Atomics)
    Swag.require(not caps.fragmentInt64Atomics and not caps.sharedInt64Atomics)
    expect checkShaderIntegerCapabilities(atomicWords, caps)

    core.fragmentStoresAndAtomics = VK_TRUE
    readVulkanShaderIntegerFeatures(ref caps, ref core, ref features12)
    Swag.require(caps.fragmentInt64Atomics and caps.bufferInt64Atomics)

    features12.shaderBufferInt64Atomics = VK_FALSE
    features12.shaderSharedInt64Atomics = VK_TRUE
    readVulkanShaderIntegerFeatures(ref caps, ref core, ref features12)
    Swag.require(caps.sharedInt64Atomics and not caps.bufferInt64Atomics and not caps.fragmentInt64Atomics)
    expect checkShaderIntegerCapabilities(atomicWords, caps)

    core.shaderInt64 = VK_FALSE
    readVulkanShaderIntegerFeatures(ref caps, ref core, ref features12)
    requireError(try checkShaderIntegerCapabilities(integerWords, caps), Errors.BadParameterError,
                 "The shader requires 64-bit integers")
    Swag.require(not caps.shaderInt64 and not caps.bufferInt64Atomics and not caps.sharedInt64Atomics)
}
