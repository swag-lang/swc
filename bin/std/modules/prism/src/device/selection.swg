#global public

using Core

// Options of [[Prism.openDevice]].
struct DeviceOptions
{
    public
    {
        validation:      bool            // Whether the device runs under the Khronos validation layer, which must be installed; `SWAG_PRISM_VALIDATION=1` sets it too.
        shaderFallbacks: bool = true     // Whether a pipeline whose shaders are cooked nowhere draws with its fallback while they cook ([[Prism.VulkanDeviceOptions]]).
        shaderCompiler:  maybe Vulkan.Shader.ICompiler     // Application compiler borrowed until the device closes. Null uses normal shaderc discovery.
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

internal func openObservedDevice(options: DeviceOptions, onCompile: maybe func||(), profile: maybe *ProfileSnapshot = null)->IDevice fail
{
    let validation      = options.validation or Env.variable("SWAG_PRISM_VALIDATION") == "1"
    let device: IDevice = try VulkanDevice.openObserved({validation: validation, shaderFallbacks: options.shaderFallbacks,
                                                         shaderCompiler: options.shaderCompiler},
                                                        onCompile,
                                                        profile)
    return device
}

// Releases a device opened by [[Prism.openDevice]] and every resource it owns.
func closeDevice(device: IDevice)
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
