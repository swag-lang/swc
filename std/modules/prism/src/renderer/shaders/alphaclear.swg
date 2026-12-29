#global #[Swag.StrictSafety]
#global internal
#global namespace Shading

struct AlphaClearPush
{
    layers: Elements!{u64}
    width:  u32
    left, top, right, bottom: u32
}

// Empties the alpha layers of a rectangle.
#[Swag.Shader.Compute(32, 2)]
func clearAlphaLayers(push: AlphaClearPush)
{
    let at = Swag.Shader.globalInvocationId()
    let x  = at.x + push.left
    let y  = at.y + push.top
    if x < push.right and y < push.bottom
    {
        let layers = push.layers.items()
        let first  = (y * push.width + x) * 2
        layers[first]     = EmptyAlphaLayer
        layers[first + 1] = EmptyAlphaLayer
    }
}
