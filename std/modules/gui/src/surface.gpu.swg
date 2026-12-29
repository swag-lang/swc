#global internal

using Core, Core.Math.Simd

private struct PresentPoint
{
    #[Swag.Shader.Position]
    position: F32x4
}

private struct PresentConstants
{
    source: u32
}

#[Swag.Shader.Vertex]
private func presentVertex()->PresentPoint
{
    let index = Swag.Shader.vertexIndex()
    return {position: [index == 1 ? 3.0_f32 : -1.0_f32, index == 2 ? 3.0_f32 : -1.0_f32, 0, 1]}
}

#[Swag.Shader.Fragment]
private func presentFragment(push: PresentConstants)->F32x4
{
    let texture = Swag.Shader.texture2D(0, 0, push.source)
    let pixel   = cast(S32x2, Swag.Shader.fragmentPosition().xy)
    return Swag.Shader.fetch(texture, pixel)
}

public impl Application
{
    // Configures Vulkan window presentation before creating the first surface.
    //
    // The first window opens the device on the application thread. The application owns the
    // device and shares it with subsequent surfaces. Creating a surface fails if Vulkan cannot
    // open the device or present to the window.
    // An application that makes no call to this method gets a device without ray queries, which
    // opens faster.
    // With `services`, the first window asks the factory for the device's stores and optional profiler.
    mtd useVulkan(options: Gpu.VulkanDeviceOptions = {}, services: maybe Gpu.WindowDeviceServicesFactory = null) fail
        where .vulkanServices keeps services
    {
        if .mainSurface or .renderer != null or .vulkanRequested
        {
            fail Errors.BadParameterError{"select Vulkan before selecting a renderer or creating a surface"}
        }

        .vulkanRequested = true
        .vulkanOptions   = options
        .vulkanServices  = services
    }

    // Borrows the Vulkan device after the application has opened its first Vulkan surface.
    //
    // The device belongs to the application thread. Submit graphics work there and keep borrowed
    // resources within the application's lifetime.
    mtd vulkanDevice()->maybe *Gpu.VulkanDevice => .vulkan

    // Reports whether this application creates and manages desktop windows.
    mtd const usesNativeWindows()->bool => .vulkanRequested or .renderer == null
}

impl Application
{
    mtd closeVulkan()
    {
        if let backend = .vulkan
        {
            let device: Gpu.IDevice = backend
            for pipeline in .vulkanPresentPipelines where pipeline.isValid()
            {
                device.destroyPipeline(pipeline)
            }

            if let renderer = .rendererGpu
            {
                .renderer    = null
                .rendererGpu = null
                Memory.delete(renderer)
            }

            Gpu.VulkanDevice.close(backend)
            .vulkan = null
        }
    }

    mtd vulkanPresentPipeline(format: Gpu.TextureFormat)->Gpu.PipelineHandle fail
    {
        let index    = format == .Bgra8 ? 0 : 1
        let pipeline = .vulkanPresentPipelines[index]
        if pipeline.isValid()
        {
            return pipeline
        }

        let device: Gpu.IDevice = unwrap .vulkan
        let created = try device.createPipeline({
            cullMode: .None, depthTest: false, depthWrite: false,
            attachments: {color: format, depth: false},
            shaders: {name: "GUI window", vertex: Swag.shaderOf(presentVertex), fragment: Swag.shaderOf(presentFragment)}})
        .vulkanPresentPipelines[index] = created
        return created
    }
}

impl Surface
{
    mtd openVulkanOutput() fail
    {
        #static if #os == Swag.TargetOs.Linux
        {
            let window = try .xcbDrawable()
        }
        else
        {
            let window = .win32Handle()
        }

        if let device = .app.vulkan
        {
            try .vulkanOutput.open(device, window, transparent: true)
            return
        }

        let device = try Gpu.VulkanDevice.openForWindow(window, .app.vulkanOptions, .app.vulkanServices)
        defer #fail Gpu.VulkanDevice.close(device)
        var initial  = try Pixel.RenderGpu.create(device)
        let renderer = Memory.new!{Pixel.RenderGpu}()
        deref renderer = #move initial
        defer #fail Memory.delete(renderer)

        try .vulkanOutput.open(device, window, transparent: true)
        .app.vulkan      = device
        .app.rendererGpu = renderer
        .app.renderer    = renderer
    }

    // Samples the retained GUI picture directly into the acquired native color image.
    mtd presentVulkanTarget(target: *const Pixel.RenderTarget)->bool fail
    {
        if .rc.width <= 0 or .rc.height <= 0
        {
            return false
        }

        var list: Gpu.CommandList
        let width  = cast(u32, .rc.width)
        let height = cast(u32, .rc.height)
        let frame  = try .vulkanOutput.beginFrame(ref list, width, height)
        if not frame.color.texture.isValid()
        {
            return false
        }

        defer #fail catch .vulkanOutput.cancelFrame()
        if frame.width != width or frame.height != height
        {
            try .vulkanOutput.cancelFrame()
            return false
        }

        let pipeline = try .app.vulkanPresentPipeline(frame.format)
        let renderer = unwrap .app.rendererGpu
        let source   = try renderer.textureDescriptor(target.colorBuffer)
        list.beginTexturePass(frame.color, {})
        list.setPipeline(pipeline)
        list.setPushConstants(PresentConstants{source.index})
        list.draw(3)
        list.endPass()
        discard try .vulkanOutput.present(ref list)
        return true
    }
}
