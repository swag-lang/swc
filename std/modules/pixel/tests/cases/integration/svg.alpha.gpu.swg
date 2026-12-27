#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

using Swag, Core

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = expect Gpu.VulkanDevice.open({validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    var backend = expect RenderGpu.create(device)
    let renderer: IRenderer = ref backend
    var context = expect renderer.createContext(null, 96, 80)
    defer renderer.deleteContext(ref context)
    renderer.setCurrentContext(context)
    renderer.init()
    assertSvgMaskRaster(renderer, 256, "white")
    assertSvgMaskRaster(renderer, 256, "black")

    for mode in ["meet", "slice", "none"]
    {
        let fileName = Format.toString("svg.root.aspect.%.svg", mode)
        let source   = expect File.readAllText(getTestFixturePath(fileName.toString()))
        let drawing  = expect Svg.Drawing.parse(source.toString())
        let gpu      = drawing.rasterize(renderer, 96, 48, 2)
        let cpu      = drawing.rasterize(96, 48, 2)
        Swag.require(gpu.isValid() and cpu.isValid())
        for y in 48
        {
            for x in 96
            {
                let expected = cpu.pixelColor(x, y)
                let actual   = gpu.pixelColor(x, y)
                Swag.require(expected.a ? actual == expected : actual.a == 0)
            }
        }
    }

    Swag.require(device.stats().validationMessages == 0)
}
