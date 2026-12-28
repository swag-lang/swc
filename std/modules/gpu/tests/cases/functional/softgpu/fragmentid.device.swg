#global private

using Core

alias F32x2 = #simd [2] f32
alias F32x4 = #simd [4] f32

struct ScreenVertex
{
    #[Swag.Shader.Position]
    position: F32x4
}

struct IdCorner
{
    position: F32x2
}

#[Swag.Shader.Vertex]
func placeId(#[Swag.Shader.StageInput] corner: IdCorner)->ScreenVertex
{
    return {[corner.position.x + cast(f32, Swag.Shader.instanceIndex()), corner.position.y, 0, 1]}
}

#[Swag.Shader.Fragment]
func paintId()->F32x4 => [cast(f32, Swag.Shader.primitiveIndex() + 1) / 255, 0, 0, 1]

// On the CPU device, the triangles of every instance of a draw count from zero, whether its rows are shaded by one
// thread or by several.
#test
{
    let device = expect CpuDevice.open({checkShaders: true})
    defer CpuDevice.close(device)
    let gpu: IDevice = device

    // Four triangles over the left half of the target, in rows; the second instance covers the right half.
    var vertices: Array!{f32}
    for row in 2
    {
        let y = cast(f32, row) - 1
        let strip: [12] f32 = [-1, y, 0, y, -1, y + 1, 0, y, 0, y + 1, -1, y + 1]
        vertices.add(strip)
    }

    let attributes: [1] VertexAttribute = [VertexAttribute{0, .Float2, 0, 0}]
    let pipeline = expect gpu.createPipeline({shaders: {Swag.shaderOf(placeId), Swag.shaderOf(paintId), name: "test.fragmentIds"},
                                              attributes: attributes, cullMode: .None, depthTest: false})
    let bytes           = Swag.makeSlice(cast([*] const u8, vertices.storage()), vertices.count * 4)
    let buffer          = expect gpu.createBuffer({size: bytes.count, usage: .Vertex}, bytes)
    let words: [12] u32 = [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11]
    let indices         = expect gpu.createBuffer({size: 48, usage: .Index}, Swag.makeSlice(cast([*] const u8, words.buffer), 48))
    let target          = expect gpu.createTarget({width: 64, height: 64})
    for threads in [false, true]
    {
        device.threads = threads
        var list: CommandList
        list.beginPass(target, {0, 0, 0, 1})
        list.setPipeline(pipeline)
        list.setVertexBuffer(0, buffer, 8)
        list.setIndexBuffer(indices, .U32)
        list.drawIndexed(12, instances: 2)
        list.endPass()
        let lists: [1] *const CommandList = [ref list]
        discard expect gpu.submit({lists: lists})

        let image = expect gpu.readTargetTexels(target)
        Swag.require(image.format == .Rgba8 and image.width == 64 and image.height == 64)
        var seen: [5] u32
        for y in 64
        {
            for x in 32
            {
                let left  = (y * 64 + x) * 4
                let right = left + 32 * 4
                for channel in 4
                {
                    Swag.require(image.bytes[left + channel] == image.bytes[right + channel])
                }

                Swag.require(image.bytes[left + 1] == 0 and image.bytes[left + 2] == 0)
                seen[image.bytes[left]] += 1
            }
        }

        // Each triangle covers half of its square of 32 pixels, give or take the diagonal.
        Swag.require(seen[0] == 0)
        for id in 1 until 5
        {
            Swag.require(seen[id] >= 32 * 31 / 2 and seen[id] <= 32 * 33 / 2)
        }
    }

    gpu.destroyTarget(target)
    gpu.destroyBuffer(indices)
    gpu.destroyBuffer(buffer)
    gpu.destroyPipeline(pipeline)
}
