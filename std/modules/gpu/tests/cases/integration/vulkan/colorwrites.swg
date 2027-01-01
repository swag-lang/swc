#global private
#global #[Swag.StrictSafety]

using Core

alias F32x2 = #simd [2] f32
alias F32x4 = #simd [4] f32

struct MaskCorner { position: F32x2 }
struct MaskVertex { #[Swag.Shader.Position] position: F32x4 }
struct MaskColors { first: F32x4, second: F32x4 }

#[Swag.Shader.Vertex]
func maskVertex(#[Swag.Shader.StageInput] input: MaskCorner)->MaskVertex
{
    return {[input.position.x, input.position.y, 0, 1]}
}

#[Swag.Shader.Fragment]
func maskColors()->MaskColors => {[1, 0, 0, 1], [0, 1, 0, 1]}

// A Vulkan pipeline preserves the first attachment while writing another, then may write it.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = expect VulkanDevice.open({validation: true, shaderFallbacks: false})
    defer VulkanDevice.close(device)
    let gpu: IDevice = device
    if not gpu.features().independentColorWrites
    {
        return
    }

    let vertices: [6] f32 = [-1, -1, 3, -1, -1, 3]
    let buffer = expect gpu.createBuffer({size: #sizeof(vertices), usage: .Vertex}, Slice.asBytes(vertices))
    defer gpu.destroyBuffer(buffer)
    let target = expect gpu.createTarget({width: 2, height: 2, colorCount: 2, extraFormats: [.Rgba8, .Rgba8, .Rgba8]})
    defer gpu.destroyTarget(target)
    let attributes: [1] VertexAttribute = [{0, .Float2, 0, 0}]
    var desc = PipelineDesc{shaders: {Swag.shaderOf(maskVertex), Swag.shaderOf(maskColors), name: "test.colorWrites"},
                            attributes: attributes, cullMode: .None, depthTest: false,
                            attachments: {color: .Rgba8, samples: 1, colorCount: 2, extraColors: [.Rgba8, .Rgba8, .Rgba8]}}
    desc.attachmentWriteMasks = [.None, .All, .All, .All]
    let preserve = expect gpu.createPipeline(desc)
    defer gpu.destroyPipeline(preserve)
    desc.attachmentWriteMasks = [.All, .None, .All, .All]
    let write = expect gpu.createPipeline(desc)
    defer gpu.destroyPipeline(write)

    for pipeline, index in [preserve, write]
    {
        var list: CommandList
        list.beginPass(target, {0, 0, 0, 1})
        list.setPipeline(pipeline)
        list.setVertexBuffer(0, buffer, 8)
        list.draw(3)
        list.endPass()
        let lists: [1] *const CommandList = [ref list]
        discard expect gpu.submit({lists: lists})
        let image = expect gpu.readTargetTexels(target)
        for pixel in 4
        {
            let at = pixel * 4
            Swag.require(image.bytes[at] == (index == 0 ? 0 : 255) and image.bytes[at + 1] == 0 and image.bytes[at + 2] == 0)
        }
    }
    Swag.require(device.stats().validationMessages == 0)
}
