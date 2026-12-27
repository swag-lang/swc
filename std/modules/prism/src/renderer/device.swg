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
    let device: IDevice = try VulkanDevice.openObserved({validation: validation, shaderFallbacks: options.shaderFallbacks}, rendererStageCompiler(), onCompile, profile)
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
    func open(options: VulkanDeviceOptions = {})->*VulkanDevice fail => try openObserved(options, rendererStageCompiler(), null)
}

impl CpuDevice
{
    // Creates a CPU device.
    //
    // Fails when a creation of its null resources does. With `compileShaders` off, the device runs
    // from the shaders its cook tiers hold, and creating a pipeline whose shaders are in no tier
    // fails.
    func open(options: CpuDeviceOptions = {})->*CpuDevice fail => try open(options, rendererStageCompiler())

    // Creates a CPU device that checks its shaders, as the tests of the repository open it.
    func openTest()->*CpuDevice fail => try CpuDevice.open({checkShaders: true})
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
