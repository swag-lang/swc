#global private
#global #[Swag.StrictSafety]

using Core

alias F32x4 = #simd [4] f32

struct CpuSquare
{
    #[Swag.Shader.Position]
    position: F32x4

    #[Swag.Shader.PointSize]
    side: f32
}

// Places a square of 4 by 4 pixels on the right half of 8 by 4 pixels.
#[Swag.Shader.Vertex]
func cpuSquare()->CpuSquare => {position: [0.5, 0, 0, 1], side: 4}

#[Swag.Shader.Fragment]
func cpuColor()->F32x4 => [1, 0, 0, 1]

// A point covers the pixels of its square, and no other one.
#test
{
    let device = expect CpuDevice.open({checkShaders: true})
    defer CpuDevice.close(device)
    let gpu: IDevice = device
    Swag.require(gpu.features().maxPointSize >= 4)
    let target = expect gpu.createTarget({width: 8, height: 4})
    defer gpu.destroyTarget(target)
    let desc = PipelineDesc{shaders: {Swag.shaderOf(cpuSquare), Swag.shaderOf(cpuColor), name: "test.points"},
                            cullMode: .None, depthTest: false, attachments: {color: .Rgba8, samples: 1}, topology: .Points}
    let pipeline = expect gpu.createPipeline(desc)
    defer gpu.destroyPipeline(pipeline)
    var list: CommandList
    list.beginPass(target, {0, 0, 0, 1})
    list.setPipeline(pipeline)
    list.draw(1)
    list.endPass()
    let lists: [1] *const CommandList = [ref list]
    discard expect gpu.submit({lists: lists})
    let owned = expect device.target(target)
    let bytes = owned.colors[0].readBytes(0, 0)
    for pixel in 32
    {
        Swag.require(bytes[pixel * 4] == (pixel % 8 >= 4 ? 255 : 0))
    }
}
