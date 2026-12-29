#global private

using Core, Core.Math

private struct VisibilitySampleUpload
{
    source:      BufferHandle
    destination: GraphResource
}

impl IRenderPass for VisibilitySampleUpload
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, _: GraphItems)
    {
        commands.copyBufferToTexture(.source, 0, {graph.texture(.destination)})
    }
}

private func blockedX(value: f32)->f32
{
    let bits = cast #bit (u32, Math.abs(value))
    return cast(f32, cast #bit (s8, cast(u8, bits & 0xFF))) / 127
}

// The full filter graph keeps both textures through a shrink and a grow. The
// right receiver samples the old direction while a new placement starts fresh.
#[Swag.TestTag("integration.renderer.vulkan.visibilityresize")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not gpu.features().compute or not gpu.features().storageTextures
    {
        reportSkippedCase()
        return
    }

    let pipeline = expect gpu.createComputePipeline(TransparentVisibilityPass.filterDesc())
    defer gpu.destroyPipeline(pipeline)
    var graph: RenderGraph
    defer graph.release(gpu)
    let constants = Shading.TransparentFilterPush{clipToPrevious: columnsOf(Matrix4x4.createIdentity()), depthScale: 1, reach: 0.3}
    for width, frame in [7_u32, 3, 5]
    {
        let height = width - 1
        var source: Array!{Shading.F32x4}
        for y in height
        {
            for x in 2 * width
            {
                let storedX = frame == 0 and x >= width - 2 ? 127_u32 : 0_u32
                let guide = cast #bit (f32, 0x01000000_u32 | storedX)
                let name  = frame != 0 and x == 0 and y == 0 ? 43 : 42
                source.add(x < width ? cast(Shading.F32x4, [0.5, 2, name, guide]) : cast(Shading.F32x4, [1, 0, 0, 0]))
            }
        }

        let bytes = Swag.makeSlice(cast([*] const u8, source.toSlice().buffer), source.count * #sizeof(Shading.F32x4))
        let buffer = expect gpu.createBuffer({size: bytes.count, usage: .CopySource, memory: .Upload}, bytes)
        defer gpu.destroyBuffer(buffer)
        graph.begin()
        let uploadBuffer = graph.importBuffer("visibility sample bytes", buffer)
        let samples = graph.createTexture("visibility samples", {width: width * 2, height: height, format: .Rgba32Float, storage: true})
        let upload = graph.addPass("upload visibility samples", .Copy)
        graph.use(upload, uploadBuffer, .CopySource)
        graph.use(upload, samples, .CopyDest)
        var copy = VisibilitySampleUpload{buffer, samples}
        var filter = TransparentVisibilityPass{output: samples, constants: {size: [width, height]}}
        var dispatch: ScreenDispatch
        let output = filter.filter(ref graph, pipeline, constants, true, frame != 0, ref dispatch)
        let recorders: [2] IRenderPass = [ref copy, ref dispatch]
        expect graph.execute(gpu, recorders)
        let result = expect readTexture(gpu, {graph.texture(output)})
        let kept = blockedX(texelAt(result, width - 1, 0).x)
        let fresh = blockedX(texelAt(result, 0, 0).x)
        Swag.require(kept > 0.045 and fresh == 0,
                     Format.toString("width %: retained direction %, new receiver direction %", width, kept, fresh))
    }

    Swag.require(device.stats().stateMismatches == 0 and device.stats().validationMessages == 0)
}
