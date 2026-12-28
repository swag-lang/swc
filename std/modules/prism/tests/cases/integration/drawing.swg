#global private

using Core, Core.Math

// A recorded clear and draw reaches the target and reads back in Pixel.Image row order.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device

    // One triangle covering the left half of the target, below the diagonal.
    let corners: [6] f32 = [-1, -1, 0, -1, -1, 1]
    let vertices         = expect gpu.createBuffer(BufferDesc{size: #sizeof(corners), usage: .Vertex}, Swag.makeSlice(cast([*] const u8, ref corners[0]), #sizeof(corners)))
    let target           = expect gpu.createTarget({width: 32, height: 32, samples: 4})

    let attributes: [1] VertexAttribute = [{location: 0, format: .Float2, slot: 0}]
    let pipeline = expect gpu.createPipeline({shaders: {PlaceSwag, PaintSwag, name: "test.PaintSwag"},
                                              attributes: attributes,
                                              pushConstantBytes: cast(u32, #sizeof(Vector4)),
                                              cullMode: .None})

    var commands: CommandList
    commands.beginPass(target, {0, 0, 1, 1})
    commands.setPipeline(pipeline)
    commands.setVertexBuffer(0, vertices, 8)
    commands.setPushConstants(Vector4{1, 0, 0, 1})
    commands.draw(3)
    commands.endPass()
    discard expect submitList(gpu, ref commands)

    let image = expect Prism.readTarget(gpu, target)
    Swag.require(image.width == 32 and image.height == 32)
    Swag.require(image.pixelColor(4, 28).argb == Pixel.Argb.Red)
    Swag.require(image.pixelColor(28, 4).argb == Pixel.Argb.Blue)

    // Four samples resolve the edge of the triangle to intermediate colors.
    var mixed = 0
    for y in 32
    {
        for x in 32
        {
            let color = image.pixelColor(x, y)
            if color.r > 0 and color.b > 0
            {
                mixed += 1
            }
        }
    }

    Swag.require(mixed > 0)
}
