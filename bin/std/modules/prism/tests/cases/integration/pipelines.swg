#global private

using Core, Core.Math

// A triangle that covers the viewport at the near plane, whatever the depth image holds.
const CoverVertex = """
    #version 450
    void main()
    {
        vec2 corner = vec2((gl_VertexIndex << 1) & 2, gl_VertexIndex & 2);
        gl_Position = vec4(corner * 2.0 - 1.0, -1.0, 1.0);
    }
    """

const CoverFragment = """
    #version 450
    PRISM_PUSH_CONSTANTS { vec4 color; } push;
    layout(location = 0) out vec4 fragment;
    void main() { fragment = push.color; }
    """

// Clears `target`, then draws `pipeline` in `color` in a pass resumed over it, and returns the
// color of its center.
func drawCover(gpu: IDevice, target: TargetHandle, pipeline: PipelineHandle, color: Vector4)->Pixel.Color
{
    var commands: CommandList
    commands.beginPass(target, {0, 0, 1, 1})
    commands.endPass()
    orderPasses(ref commands, target)
    commands.resumePass(target)
    commands.setPipeline(pipeline)
    commands.setPushConstants(color)
    commands.draw(3)
    commands.endPass()
    discard assume submitList(gpu, ref commands)
    let image = assume gpu.readTarget(target)
    return image.pixelColor(8, 8)
}

// Pipelines created one after the other from the same shaders, which differ only by their depth
// test, each draw in a resumed pass, and the first still draws after the others: the case of the
// probe debug views (std.prism.023), whose second pipeline seemed to draw nothing.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    let target       = expect gpu.createTarget({width: 16, height: 16})
    defer gpu.destroyTarget(target)

    let tested = expect gpu.createPipeline({shaders: {CoverVertex, CoverFragment, name: "test.CoverFragment"}, cullMode: .None, pushConstantBytes: 16})
    let open   = expect gpu.createPipeline({shaders: {CoverVertex, CoverFragment, name: "test.CoverFragment"}, cullMode: .None, depthTest: false, pushConstantBytes: 16})
    let always = expect gpu.createPipeline({shaders: {CoverVertex, CoverFragment, name: "test.CoverFragment"}, cullMode: .None, depthCompare: .Always, pushConstantBytes: 16})
    defer gpu.destroyPipeline(tested)
    defer gpu.destroyPipeline(open)
    defer gpu.destroyPipeline(always)

    Swag.require(drawCover(gpu, target, tested, {1, 0, 0, 1}).argb == Pixel.Argb.Red)
    Swag.require(drawCover(gpu, target, open, {0, 1, 0, 1}).argb == Pixel.Argb.Lime)
    Swag.require(drawCover(gpu, target, always, {1, 1, 0, 1}).argb == Pixel.Argb.Yellow)
    Swag.require(drawCover(gpu, target, tested, {1, 1, 1, 1}).argb == Pixel.Argb.White)
}
