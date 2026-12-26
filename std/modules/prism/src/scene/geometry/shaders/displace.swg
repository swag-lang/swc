#global internal
#global namespace Shading

struct DisplacePush
{
    vertices, heights, output, count: u32
    width, height:    u32
    meters, midlevel: f32
}

// Grid samples are at the endpoints of normalized UV. Each intermediate vertex reads a
// bilinearly interpolated height with clamp addressing.
func displacementHeight(values: [*] const f32, width, height: u32, uv: F32x2)->f32
{
    let at    = clamp(uv, splat2(0), splat2(1)) * cast(F32x2, [cast(f32, width - 1), cast(f32, height - 1)])
    let x     = cast(u32, at.x)
    let y     = cast(u32, at.y)
    let right = Swag.min(x + 1, width - 1)
    let down  = Swag.min(y + 1, height - 1)
    let fx    = at.x - cast(f32, x)
    let fy    = at.y - cast(f32, y)
    let a     = mix(values[y * width + x], values[y * width + right], fx)
    let b     = mix(values[down * width + x], values[down * width + right], fx)
    return mix(a, b, fy)
}

#[Swag.Shader(.Compute), Swag.Workgroup(64)]
func displaceVertices(push: DisplacePush)
{
    let index = Swag.Gpu.globalInvocationId().x
    if index >= push.count
    {
        return
    }

    let input   = bufferAt!{F32x4}(push.vertices)
    let heights = bufferAt!{f32}(push.heights)
    let output  = writableAt!{F32x4}(push.output)
    let vertex  = index * 3
    let height  = displacementHeight(heights, push.width, push.height, input[vertex + 2].xy)
    output[index] = input[vertex] + input[vertex + 1] * ((height - push.midlevel) * push.meters)
}
