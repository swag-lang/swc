#global private
#global if #os == Swag.TargetOs.Linux

using Core

struct DeviceProfileProbe
{
    startup:  Swag.AtomicValue!{u64}
    finished: Swag.AtomicValue!{u64}
}

impl Gpu.IDeviceProfile for DeviceProfileProbe
{
    mtd impl startup(_: string, _: u64)->u64
    {
        discard .startup.add(1)
        return Gpu.deviceProfileNow()
    }

    mtd impl begin(name: string, pipeline: bool)->Gpu.DeviceProfileWork
    {
        return {me, 1, Gpu.deviceProfileNow(), name, pipeline}
    }

    mtd impl finish(_: Gpu.DeviceProfileWork, _: string, _: Gpu.ProxyBuildSample)
    {
        discard .finished.add(1)
    }
}

// The first window opens the application's only device with Prism's Cook and profile services.
#[Swag.TestTag("integration.renderer.vulkan.window")]
#test
{
    Swag.require(Env.variable("SWAG_TEST_ISOLATED_X11") == "1", "native GUI integration requires an isolated X11 server")
    let directory = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("prism-window-device-%", Guid128.random()))
    defer catch Directory.delete(directory, recurse: true)
    var profile:  DeviceProfileProbe
    let observer: Gpu.IDeviceProfile = ref profile
    var make  = Prism.windowDeviceServices(observer)
    var opens = 0
    var app:      Gui.Application
    expect app.useVulkan({validation: true, cacheDirectory: directory, shaderFallbacks: false},
                         services: func|ref make, ref opens|(options: Gpu.VulkanDeviceOptions)->Gpu.WindowDeviceServices fail
                         {
                             opens += 1
                             return try make(options)
                         })
    discard expect app.createSurface(40, 40, 240, 160, .NoShadow)
    let backend = unwrap app.vulkanDevice()
    discard expect app.createSurface(370, 40, 260, 180, .NoShadow)
    Swag.require(app.vulkanDevice() == backend and opens == 1)
    Swag.require(profile.startup.load() > 0)

    let device: Gpu.IDevice = backend
    const Stage = #run testStage("windowCompute", "#[Swag.Shader(.Compute), Swag.Workgroup(1)] func windowCompute() {}\n")
    let pipeline = expect device.createComputePipeline({shaders: {compute: Stage, name: "test.window.compute"}})
    defer device.destroyPipeline(pipeline)
    var list: Gpu.CommandList
    list.setPipeline(pipeline)
    list.dispatch(1)
    expect device.wait(expect device.submit({lists: [ref list]}))
    Swag.require(backend.stats().shaderCompiles == 1)
    Swag.require(profile.finished.load() > 0)
    Swag.require(backend.stats().validationMessages == 0)
}
