#global internal
#global namespace Shading

// The two samples of a pixel that has none.
private const EmptyAlphaLayer = 0xFFFFFFFFFFFFFFFF_u64

struct AlphaClearPush
{
    layers:                   u32
    width:                    u32
    left, top, right, bottom: u32
}

// Empties the alpha layers of a rectangle.
#[Swag.Shader(.Compute), Swag.Workgroup(32, 2)]
func clearAlphaLayers(push: AlphaClearPush)
{
    let at = Swag.Gpu.globalInvocationId()
    let x  = at.x + push.left
    let y  = at.y + push.top
    if x < push.right and y < push.bottom
    {
        let layers = writableAt!{u64}(push.layers)
        let first  = (y * push.width + x) * 2
        layers[first]     = EmptyAlphaLayer
        layers[first + 1] = EmptyAlphaLayer
    }
}
