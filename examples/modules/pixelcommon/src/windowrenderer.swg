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

// Owns a Pixel painter target and presents it to the example's Env.Window.
#[Swag.NoCopy]
public struct WindowRenderer
{
    public width:  s32
    public height: s32

    backend:   maybe *Gpu.VulkanDevice
    output:    Gpu.VulkanWindow
    paint:     maybe *Pixel.RenderGpu
    context:   Pixel.RenderContext
    target:    Pixel.RenderTarget
    pipelines: [2] Gpu.PipelineHandle
}

public impl WindowRenderer
{
    mtd open(window: *Env.Window) fail
    {
        #static if #os == Swag.TargetOs.Linux
        {
            let native = try window.xcbDrawable()
        }
        else
        {
            let native = cast(Win32.HWND, window.nativeRenderHandle())
        }

        let backend = try Gpu.VulkanDevice.openForWindow(native)
        .backend = backend
        defer #fail .close()

        try .output.open(backend, native)
        var initial = try Pixel.RenderGpu.create(backend)
        let paint   = Memory.new!{Pixel.RenderGpu}()
        deref paint = #move initial
        .paint = paint

        // Painting binds the client-sized target explicitly, so the base context needs only one pixel.
        let renderer = .renderer()
        .context = try renderer.createContext(1, 1)
    }

    mtd close()
    {
        let backend = .backend
        if not backend
        {
            return
        }

        .output.close()

        if let paint = .paint
        {
            let renderer: Pixel.IRenderer = paint
            renderer.deleteRenderTarget(ref .target)
            renderer.deleteContext(ref .context)
            Memory.delete(paint)
            .paint = null
        }

        let device: Gpu.IDevice = backend
        for ref pipeline in .pipelines where pipeline.isValid()
        {
            device.destroyPipeline(deref pipeline)
            deref pipeline = {}
        }

        Gpu.VulkanDevice.close(backend)
        .backend = null
    }

    mtd renderer()->Pixel.IRenderer => unwrap .paint

    mtd begin()->bool fail
    {
        if .width <= 0 or .height <= 0
        {
            return false
        }

        let renderer = .renderer()
        if .target.colorBuffer.width != .width or .target.colorBuffer.height != .height
        {
            let replacement = renderer.createRenderTarget(.width, .height)
            if not replacement.colorBuffer.isValid()
            {
                fail Pixel.RenderResourceError{"could not allocate the example's painter target"}
            }

            renderer.deleteRenderTarget(ref .target)
            .target = replacement
        }

        renderer.begin(.context)
        renderer.bindRenderTarget(ref .target)
        return true
    }

    mtd end()
    {
        let renderer = .renderer()
        renderer.unbindRenderTarget()
        renderer.end()
    }

    mtd present()->bool fail
    {
        var list: Gpu.CommandList
        let width  = cast(u32, .width)
        let height = cast(u32, .height)
        let frame  = try .output.beginFrame(ref list, width, height)
        if not frame.color.texture.isValid()
        {
            return false
        }

        defer #fail catch .output.cancelFrame()
        if frame.width != width or frame.height != height
        {
            try .output.cancelFrame()
            return false
        }

        let pipeline = try .presentPipeline(frame.format)
        let source   = try (unwrap .paint).textureDescriptor(.target.colorBuffer)
        list.beginTexturePass(frame.color, {})
        list.setPipeline(pipeline)
        list.setPushConstants(PresentConstants{source.index})
        list.draw(3)
        list.endPass()
        discard try .output.present(ref list)
        return true
    }
}

private impl WindowRenderer
{
    mtd presentPipeline(format: Gpu.TextureFormat)->Gpu.PipelineHandle fail
    {
        let index = format == .Bgra8 ? 0 : 1
        if not .pipelines[index].isValid()
        {
            let device: Gpu.IDevice = unwrap .backend
            .pipelines[index] = try device.createPipeline({
                cullMode: .None, depthTest: false, depthWrite: false,
                attachments: {color: format, depth: false},
                shaders: {name: "Pixel example window", vertex: Swag.shaderOf(presentVertex), fragment: Swag.shaderOf(presentFragment)}})
        }

        return .pipelines[index]
    }
}
