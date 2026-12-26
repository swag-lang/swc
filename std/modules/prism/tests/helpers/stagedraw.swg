#global internal

using Core, Core.Math

// How [[StageTrial.draw]] draws.
struct StageDraw
{
    desc:     PipelineDesc     // The formats of its attachments are those of the target.
    vertices: u32     = 3
    width:    u32     = 16
    height:   u32     = 16
    clear:    Vector4 = {0.25, 0.5, 0.75, 1}
}

impl StageTrial
{
    // Draws with a pipeline into a target of its own, and keeps its colors, its depth and every buffer.
    //
    // The colors are floats of 32 bits, unless the attachments of the pipeline ask for another format.
    mtd draw!{T}(draw: StageDraw, push: T, place: func||(*T, [..] const u32))
    {
        let device = openStageDevice()
        defer CpuDevice.close(device)
        let gpu:      IDevice = device
        let readback: ITargetTexelReadback = device
        var desc = draw.desc
        if desc.attachments.color == .Rgba8
        {
            desc.attachments.color = .Rgba32Float
        }

        desc.attachments.samples = 1
        desc.attachments.depth   = true
        desc.pushConstantBytes   = cast(u32, #sizeof(T))
        let work      = .createWork(gpu)
        let target    = expect gpu.createTarget({width: draw.width, height: draw.height, format: desc.attachments.color, sampled: true, sampledDepth: true})
        var constants = push
        place(ref constants, work.tables.toSlice())
        var list: CommandList
        list.beginPass(target, draw.clear)
        list.setPipeline(expect gpu.createPipeline(desc))
        list.setPushConstants(constants)
        list.draw(draw.vertices)
        list.endPass()
        discard expect submitList(gpu, ref list)
        .keepTexels(expect readback.readTargetTexels(target), desc.attachments.color)
        .results.add(readImage(device, expect gpu.createTargetDepthDescriptor(target), draw.width, draw.height))
        .keepBuffers(gpu, ref work)
    }
}
