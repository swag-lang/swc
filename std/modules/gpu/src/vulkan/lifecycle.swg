#global public
#global #[Swag.StrictSafety]

using Core, Vulkan

impl VulkanDevice
{
    // Opens a headless Vulkan device using shader code compiled with the program.
    //
    // The device takes ownership of `pipelineStore`. A failed opening releases the store.
    func open(options: VulkanDeviceOptions = {}, pipelineStore: maybe IPipelineStore = null)->*VulkanDevice fail
        where waits
        where result keeps pipelineStore
            => try openObserved(options, null, pipelineStore: pipelineStore)

    // Opens a headless Vulkan device and copies the diagnostics received through initialization.
    //
    // Set [[Gpu.VulkanDeviceOptions.validation]] to enable diagnostics. The supplied snapshot is
    // replaced on each attempt and remains available if opening the device raises a startup error.
    func open(options: VulkanDeviceOptions, startupValidation: *VulkanValidationReport, pipelineStore: maybe IPipelineStore = null)->*VulkanDevice fail
        where waits
        where ends startupValidation
        where result keeps pipelineStore
            => try openObserved(options, null, startupValidation, pipelineStore: pipelineStore)

    // Opens a Vulkan device with the specified stores and optional loader and observer.
    //
    // The device takes ownership of the supplied stores. The observer and loader must remain
    // valid until [[Gpu.VulkanDevice.close]].
    func openObserved(options: VulkanDeviceOptions, shaderCache: maybe IShaderStore, directory: string = "", profile: maybe IDeviceProfile = null, loader: maybe *const Loader = null, pipelineStore: maybe IPipelineStore = null)->*VulkanDevice fail
        where waits
        where result keeps shaderCache
        where result keeps profile
        where result keeps loader
        where result keeps pipelineStore
            => try openWithPresentation(options, shaderCache, directory, profile, loader, pipelineStore)

    // Opens a device with the specified stores, observer and loader and copies its startup validation report.
    //
    // The report is available after both a successful and a failed initialization.
    func openObserved(options: VulkanDeviceOptions, shaderCache: maybe IShaderStore, startupValidation: *VulkanValidationReport, directory: string = "", profile: maybe IDeviceProfile = null, loader: maybe *const Loader = null, pipelineStore: maybe IPipelineStore = null)->*VulkanDevice fail
        where waits
        where ends startupValidation
        where result keeps shaderCache
        where result keeps profile
        where result keeps loader
        where result keeps pipelineStore
            => try openWithPresentation(options, shaderCache, directory, profile, loader, pipelineStore, startupValidation: startupValidation)

    // Waits for the device, then releases every resource, the device and the instance.
    //
    // Any remaining view of the device or its resources expires when it closes.
    func close(device: *VulkanDevice)
        where waits
        where ends device
        where drops VulkanDevice
    {
        Memory.delete(device)
    }
}
