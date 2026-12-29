#global public

using Core

// Supplies the runtime shader and Vulkan pipeline caches for an application's window device.
// The caches belong to that device. A profiler, if given, belongs to the application and must
// live through device teardown. The same factory can open another device with independent stores.
//
// A driver reads its whole pipeline cache when the device opens. Name the program in `pipelineOwner`
// to give it a pipeline cache that holds its own pipelines only. Empty selects the cache that the
// programs share. The text must outlive the factory. Cooked shaders are shared either way.
func windowDeviceServices(profile: maybe Gpu.IDeviceProfile = null, pipelineOwner: string = "")->Gpu.WindowDeviceServicesFactory
    where result keeps profile
    where result keeps pipelineOwner
{
    return func|profile, pipelineOwner|(options: Gpu.VulkanDeviceOptions)->Gpu.WindowDeviceServices fail
    {
        return rendererDeviceServices(options, profile, pipelineOwner: pipelineOwner)
    }
}

internal func rendererDeviceServices(options: Gpu.VulkanDeviceOptions, profile: maybe Gpu.IDeviceProfile, onCompile: maybe func||() = null, pipelineOwner: string = "")->Gpu.WindowDeviceServices
{
    var directory = options.cacheDirectory.count ? String.from(options.cacheDirectory) : defaultCacheDirectory()
    let started   = profile ? Gpu.deviceProfileNow() : 0
    let shaders   = openShaderStore(directory, options.bakedShaders, options.sharedShaders, options.compileShaders,
                                 options.compatibleShaderToolchains)
    shaders.profileCapture = profile
    shaders.setCompileObserver(onCompile)
    discard (profile?.startup("Open cooked shader cache", started) orelse 0)
    let pipelines = openPipelineStore(directory, shaders.cookCache(), pipelineOwner)
    return {shaders: shaders, pipelines: pipelines, profile: profile, directory: #move directory}
}
