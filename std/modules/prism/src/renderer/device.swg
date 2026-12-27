#global public

using Core

// Options of [[Prism.openDevice]].
struct DeviceOptions
{
    public
    {
        validation:      bool            // Whether the device runs under the Khronos validation layer, which must be installed; `SWAG_PRISM_VALIDATION=1` sets it too.
        shaderFallbacks: bool = true     // Whether a pipeline whose shaders are cooked nowhere draws with its fallback while they cook ([[Prism.VulkanDeviceOptions]]).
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
//
// With `SWAG_PRISM_SHADER_SOURCES`, the folder of the module Prism, the device draws with the shader files of this folder and
// follows their changes ([[Prism.VulkanDeviceOptions.shaderSources]]).
func openDevice(options: DeviceOptions = {})->IDevice fail => try openObservedDevice(options, null)

internal func openObservedDevice(options: DeviceOptions, onCompile: maybe func||(), profile: maybe *ProfileSnapshot = null)->IDevice fail
    where result from nothing
    where ends profile.startupWork
{
    let validation      = options.validation or Env.variable("SWAG_PRISM_VALIDATION") == "1"
    let device: IDevice = try openVulkanDevice({validation: validation, shaderFallbacks: options.shaderFallbacks}, onCompile, profile)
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

impl VulkanDevice
{
    // Creates a Vulkan device.
    //
    // Fails when the system has no Vulkan loader, no device with the features Prism needs, or,
    // with `validation`, no validation layer. With `compileShaders` off, the device runs from the
    // shaders its tiers hold, among them the baked set, and creating a pipeline whose shaders are
    // in no tier fails, unless it names fallback shaders a tier holds.
    func open(options: VulkanDeviceOptions = {})->*VulkanDevice fail => try openVulkanDevice(options, null)

    // Returns the cache of the cooked shaders of the device.
    mtd shaders()->*ShaderCache => assume cast(*ShaderCache, unwrap .shaderCache)
}

impl CpuDevice
{
    // Creates a CPU device.
    //
    // Fails when a creation of its null resources does. With `compileShaders` off, the device runs
    // from the shaders its cook tiers hold, and creating a pipeline whose shaders are in no tier
    // fails.
    func open(options: CpuDeviceOptions = {})->*CpuDevice fail
    {
        let directory = options.cacheDirectory.count ? String.from(options.cacheDirectory) : defaultCacheDirectory()
        let cache     = openShaderStore(directory, options.bakedShaders, options.sharedShaders, options.compileShaders)
        return try open(options, cache)
    }

    // Creates a CPU device that checks its shaders, as the tests of the repository open it.
    func openTest()->*CpuDevice fail => try CpuDevice.open({checkShaders: true})

    // Returns the cache of the cooked shaders of the device.
    mtd shaders()->*ShaderCache => assume cast(*ShaderCache, unwrap .shaderCache)
}

impl ShaderCache
{
    // Opens the tiers of `options` and reads the compiler identities from the local ones.
    //
    // With `compile` off, only the tiers answer.
    mtd open(options: ShaderCacheOptions)
    {
        .open(options, rendererStageCompiler())
    }
}

// Opens a Vulkan device with Prism's cache and runtime shader compiler.
internal func openVulkanDevice(options: VulkanDeviceOptions, onCompile: maybe func||(), profile: maybe *ProfileSnapshot = null, loader: maybe *const VulkanLoader = null)->*VulkanDevice fail
    where result from nothing
    where ends profile.startupWork
{
    let directory = options.cacheDirectory.count ? String.from(options.cacheDirectory) : defaultCacheDirectory()
    let started   = profile ? snapshotNow() : 0
    let cache     = openShaderStore(directory, options.bakedShaders, options.sharedShaders, options.compileShaders)
    cache.profileCapture = profile
    cache.setCompileObserver(onCompile)
    discard (profile?.recordStartupWork("Open cooked shader cache", started) orelse 0)
    let pipelineStore = openPipelineStore(directory, cache.cookCache())
    return try VulkanDevice.openObserved(options, cache, directory, deviceProfile(profile), loader, pipelineStore: pipelineStore)
}

// Returns the number of shader compilations performed by a Prism Vulkan device.
internal func shaderCompileCount(device: IDevice)->u64
{
    let vulkan = assume cast(*VulkanDevice, device)
    return vulkan.shaderCache?.counts().compiled orelse 0
}
