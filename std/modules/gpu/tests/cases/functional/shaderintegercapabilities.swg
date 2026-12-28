#global private

using Core, Vulkan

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
