#global #[Swag.StrictSafety]
#global internal
#global namespace Shading

// The push constants of the shader of the depth range of each tile.
struct StreamingDepthPush
{
    tables: U32x4     // Depth texture, actual mip extent packed into two u16 fields, output buffer, then the level plus one, or zero for a depth without ranges.
    size:   U32x4     // Source width, source height, tile side and grid width.
}

private groupshared var DepthRanges: [64] F32x2

// Returns the range that covers two.
private func widened(range, other: F32x2)->F32x2 => [Swag.min(range.x, other.x), Swag.max(range.y, other.y)]

// Writes the nearest and the farthest depth of each tile of a frame.
#[Swag.Shader.Compute(8, 8)]
func reduceStreamingDepth(push: StreamingDepthPush)
{
    let level   = Swag.max(cast(s32, push.tables.w) - 1, 0)
    let extent  = push.tables.w ? cast(U32x2, [push.tables.y & 0xFFFF, push.tables.y >> 16]) : push.size.xy
    let last    = extent - 1
    let written = writableAt!{F32x2}(push.tables.z)
    if push.size.z == 1
    {
        let tile = Swag.Shader.globalInvocationId().xy
        if Swag.vecAll(tile < push.size.xy)
        {
            written[tile.y * push.size.w + tile.x] = fetchTexel(push.tables.x, cast(S32x2, Swag.min(tile, last)), level).xy
        }

        return
    }

    let group        = Swag.Shader.workgroupId().xy
    let local        = Swag.Shader.localInvocationId().xy
    let first        = group * push.size.z
    let end          = Swag.min(first + push.size.z, push.size.xy)
    let lane         = Swag.Shader.localInvocationIndex()
    var range: F32x2 = [1, 0]
    var y            = first.y + local.y
    while y < end.y
    {
        var x = first.x + local.x
        while x < end.x
        {
            let depth = fetchTexel(push.tables.x, cast(S32x2, Swag.min(cast(U32x2, [x, y]), last)), level).xy
            range = widened(range, [depth.x, push.tables.w == 0 ? depth.x : depth.y])
            x     += 8
        }

        y += 8
    }

    DepthRanges[lane] = range
    var stride = 32_u32
    while stride > 0
    {
        Swag.Shader.workgroupBarrier()
        if lane < stride
        {
            range = widened(range, DepthRanges[lane + stride])
            DepthRanges[lane] = range
        }

        stride >>= 1
    }

    if lane == 0
    {
        written[group.y * push.size.w + group.x] = DepthRanges[0]
    }
}
