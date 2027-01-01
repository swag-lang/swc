#global public

using Core

// Supplies the runtime shader and Vulkan pipeline caches for an application's window device.
// The caches belong to that device. A profiler, if given, belongs to the application and must
// live through device teardown. The same factory can open another device with independent stores.
func windowDeviceServices(profile: maybe Gpu.IDeviceProfile = null)->Gpu.WindowDeviceServicesFactory
    where result keeps profile
{
    return func|profile|(options: Gpu.VulkanDeviceOptions)->Gpu.WindowDeviceServices fail
    {
        return rendererDeviceServices(options, profile)
    }
}

internal func rendererDeviceServices(options: Gpu.VulkanDeviceOptions, profile: maybe Gpu.IDeviceProfile, onCompile: maybe func||() = null)->Gpu.WindowDeviceServices
{
    var directory = options.cacheDirectory.count ? String.from(options.cacheDirectory) : defaultCacheDirectory()
    let started   = profile ? Gpu.deviceProfileNow() : 0
    let shaders   = openShaderStore(directory, options.bakedShaders, options.sharedShaders, options.compileShaders,
                                 options.compatibleShaderToolchains)
    shaders.profileCapture = profile
    shaders.setCompileObserver(onCompile)
    discard (profile?.startup("Open cooked shader cache", started) orelse 0)
    let pipelines = openPipelineStore(directory, shaders.cookCache())
    return {shaders: shaders, pipelines: pipelines, profile: profile, directory: #move directory}
}
