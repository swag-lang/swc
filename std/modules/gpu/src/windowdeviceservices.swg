#global #[Swag.StrictSafety]
#global public

using Core

// Services supplied by the host that owns a new window device.
// Opening the device takes ownership of the stores. A pipeline store that borrows a shader store
// is released first. The host keeps the optional profiler alive until device teardown completes.
struct WindowDeviceServices
{
    public
    {
        shaders:   maybe IShaderStore
        pipelines: maybe IPipelineStore
        profile:   maybe IDeviceProfile
        directory: String
    }
}

// Supplies fresh services for one window device. Called after checking the first native window.
alias WindowDeviceServicesFactory = func||(VulkanDeviceOptions)->WindowDeviceServices fail
