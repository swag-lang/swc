#global private
#global #[Swag.StrictSafety]

using Core

// The device keeps its scalar settings after the caller's shader settings have ended.
#test
{
    let adapter = Guid128.fromBytes([1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0])
    var settings: VulkanDeviceSettings
    scope
    {
        let shaderPath = String.from("transient-shader-path")
        let toolchains:   [1] string = [shaderPath]
        with var options: VulkanDeviceOptions
        {
            .validation                 = true
            .rayQueries                 = false
            .shaderFallbacks            = false
            .memoryBudget               = 4096
            .renderMemoryReserve        = 1024
            .requireHardwareCompute     = true
            .adapterId                  = adapter
            .requiredQueues             = .DedicatedTransfer
            .requiredCoreFeatures       = .ShaderInt64
            .preferredCoreFeatures      = .IndirectCount
            .cacheDirectory             = shaderPath
            .bakedShaders               = shaderPath
            .sharedShaders              = shaderPath
            .compatibleShaderToolchains = toolchains
        }

        settings = VulkanDeviceSettings.from(options)
    }

    Swag.require(settings.validation and not settings.rayQueries and not settings.shaderFallbacks)
    Swag.require(settings.memoryBudget == 4096 and settings.renderMemoryReserve == 1024)
    Swag.require(settings.requireHardwareCompute and settings.adapterId == adapter)
    Swag.require(settings.requiredQueues == .DedicatedTransfer)
    Swag.require(settings.requiredCoreFeatures == .ShaderInt64 and settings.preferredCoreFeatures == .IndirectCount)
}
