#global private

using Core

// A host can opt into forwarding just this extra service without exposing the concrete backend.
struct PreparingDeviceProxy
{
    using base:  DeviceProxy
    preparation: Gpu.IPipelinePreparation
}

impl IDevice for PreparingDeviceProxy {}

impl Gpu.IPipelinePreparation for PreparingDeviceProxy
{
    mtd impl canCookStage()->bool => .preparation.canCookStage()
    mtd impl prepareGraphics(desc: PipelineDesc)       => .preparation.prepareGraphics(desc)
    mtd impl prepareCompute(desc: ComputePipelineDesc) => .preparation.prepareCompute(desc)
}

func verifyStartup(device: IDevice, prepare = true)
{
    let renderer = expect Renderer.create(device, {preparePipelines: prepare})
    Swag.require(renderer.toneMapPipeline.isValid() and renderer.backgroundPipeline.isValid())
}

// A fresh backend has no prepared jobs. The base proxy supports normal creation and forwards no
// startup service. The opt-in proxy should queue the same fixed jobs as the device exposed directly.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    var expected: u32
    for viaProxy in [false, true]
    {
        let device = openTestDevice()
        defer closeTestDevice(device)
        let gpu: IDevice = device
        let service      = expect cast(Gpu.IPipelinePreparation, gpu)
        Swag.require(service.canCookStage())
        var plain                       = DeviceProxy{device: gpu}
        var forwarded                   = PreparingDeviceProxy{base: {device: gpu}, preparation: service}
        let withoutPreparation: IDevice = ref plain
        let withPreparation:    IDevice = ref forwarded
        Swag.require(not (withoutPreparation is Gpu.IPipelinePreparation))
        Swag.require(withPreparation is Gpu.IPipelinePreparation)
        Swag.require(not (withPreparation is VulkanDevice))

        verifyStartup(withoutPreparation)
        verifyStartup(withPreparation, prepare: false)
        Swag.require(device.stats().preparedPipelines == 0)

        verifyStartup(viaProxy ? withPreparation : gpu)
        device.waitForShaderCooks()
        let prepared = device.stats().preparedPipelines
        Swag.require(prepared > 0)
        if viaProxy
        {
            Swag.require(prepared == expected)
        }
        else
        {
            expected = prepared
        }
    }
}
