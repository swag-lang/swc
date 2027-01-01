#global public

using Core

// Options of [[Prism.openDevice]].
struct DeviceOptions
{
    public
    {
        validation:            bool            // Whether the device runs under the Khronos validation layer, which must be installed; `SWAG_PRISM_VALIDATION=1` sets it too.
        shaderFallbacks:       bool = true     // Whether a pipeline whose shaders are cooked nowhere draws with its fallback while they cook ([[Prism.VulkanDeviceOptions]]).
        adapterId:             Guid128         // Exact Vulkan UUID from [[Gpu.VulkanDevice.adapters]], or zero for automatic selection.
        preferredCoreFeatures: Gpu.VulkanCoreRequirements     // Capabilities preferred during automatic selection.
    }
}

// Opens the Vulkan device of the platform, the one backend of Prism.
//
// Fails with the reason when the system has no Vulkan loader or no Vulkan 1.3 device with the
// features Prism needs. The device may move between threads but is used from one at a time;
// release it with [[Prism.closeDevice]].
//
// With the environment variable `SWAG_PRISM_VALIDATION=1`, the device runs under the validation
// layer, and [[Prism.closeDevice]] stops the program when the layer reported anything: tests of
// code that opens its own device, such as [[Prism.View]], run validated this way.
func openDevice(options: DeviceOptions = {})->IDevice fail => try openObservedDevice(options, null)

internal func openObservedDevice(options: DeviceOptions, onCompile: maybe func||(), profile: maybe *ProfileSnapshot = null,
                                 startupValidation: maybe *Gpu.VulkanValidationReport = null)->IDevice fail
    where result from nothing
    where ends profile.startupWork
{
    let validation = options.validation or Env.variable("SWAG_PRISM_VALIDATION") == "1"
    let vulkan     = VulkanDeviceOptions{validation: validation, shaderFallbacks: options.shaderFallbacks, adapterId: options.adapterId,
                                         preferredCoreFeatures: options.preferredCoreFeatures}
    let device: IDevice = try openObservedVulkanDevice(vulkan, onCompile, profile, startupValidation: startupValidation)
    return device
}

// Opens the device that texture cooks encode on, which keeps its caches in `directory`, apart from those
// of a renderer. `requireHardware` refuses a software device, which is the processor again.
internal func openCookDevice(directory: string, validation, requireHardware: bool)->IDevice fail
{
    let device: IDevice = try openVulkanDevice({cacheDirectory: directory, validation: validation, shaderFallbacks: false,
                                                requireHardwareCompute: requireHardware})
    return device
}

// Releases a device opened by [[Prism.openDevice]] and every resource it owns.
func closeDevice(device: IDevice)
    where ends device
{
    switch device
    {
    case VulkanDevice as vulkan:
        let messages = vulkan.stats().validationMessages
        VulkanDevice.close(vulkan)
        if messages and Env.variable("SWAG_PRISM_VALIDATION") == "1"
        {
            Swag.panic(Errors.mkString(Format.toString("the graphics validation layer reported % messages", messages)), #curlocation)
        }
    }
}

// Opens a Vulkan device using Prism's runtime shader compiler and shader cache.
func openVulkanDevice(options: VulkanDeviceOptions = {})->*VulkanDevice fail => try openObservedVulkanDevice(options, null)

// Opens a software device using Prism's runtime shader compiler and shader cache.
func openCpuDevice(options: CpuDeviceOptions = {})->*CpuDevice fail
{
    let directory = options.cacheDirectory.count ? String.from(options.cacheDirectory) : defaultCacheDirectory()
    let cache     = openShaderStore(directory, options.bakedShaders, options.sharedShaders, options.compileShaders,
                                 options.compatibleShaderToolchains)
    return try CpuDevice.open(options, cache)
}

internal func shadersOf(device: *const VulkanDevice)->*ShaderCache
    => assume cast(*ShaderCache, unwrap device.shaderStore())
internal func shadersOf(device: *const CpuDevice)->*ShaderCache
    => assume cast(*ShaderCache, unwrap device.shaderStore())

impl ShaderCache
{
    // Opens the tiers of `options` with the eligible compiler identities.
    //
    // The enabled compiler can cook a missing stage under its own identity.
    mtd open(options: ShaderCacheOptions)
    {
        .open(options, rendererStageCompiler())
    }
}

// Opens a Vulkan device with Prism's cache and runtime shader compiler.
internal func openObservedVulkanDevice(options: VulkanDeviceOptions, onCompile: maybe func||(), profile: maybe *ProfileSnapshot = null,
                                       loader: maybe *const Gpu.VulkanLoader = null,
                                       startupValidation: maybe *Gpu.VulkanValidationReport = null)->*VulkanDevice fail
    where result from nothing
    where ends profile.startupWork
{
    let services = rendererDeviceServices(options, deviceProfile(profile), onCompile)
    if let report = startupValidation
    {
        return try VulkanDevice.openObserved(options, services.shaders, report, services.directory, services.profile, loader,
                                             pipelineStore: services.pipelines)
    }

    return try VulkanDevice.openObserved(options, services.shaders, services.directory, services.profile, loader, pipelineStore: services.pipelines)
}

// Returns the shaders that a Prism Vulkan device compiled, and those it compiles now. What a cook cache holds is in neither.
internal func shaderCompiles(device: IDevice)->struct {compiled: u64, compiling: u32}
{
    let stats = (assume cast(*VulkanDevice, device)).stats()
    return {stats.shaderCompiles, stats.compilingShaders}
}
