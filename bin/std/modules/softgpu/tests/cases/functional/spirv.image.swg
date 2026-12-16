#global namespace SoftGpuTests

using Swag, Core

// Image fetches and size queries reach the texture that the bindings return for the descriptor.
// The sampler of this module is a temporary stub, so only exact operations are checked here.
#test
{
    var texture: SoftGpu.Texture
    texture.dimension = .Texture2D
    texture.width     = 4
    texture.height    = 2
    texture.levels    = 1
    texture.allocate()
    for y in 2
    {
        for x in 4
        {
            texture.storeFloat(cast(u32, x), cast(u32, y), 0, 0, 0, 0, {cast(f32, x), cast(f32, y), 0.5, 1.0})
        }
    }

    var module = loadModule("texfetch.spv")
    let entry  = unwrap module.entry("main")
    var binds  = TestBindings{}
    binds.boundTexture = ref texture
    var quad = SoftGpu.Spirv.FragmentQuad{}
    for l in 4
    {
        quad.inputs[l].varyings[0] = cast(u32, l)
        quad.inputs[l].varyings[1] = cast(u32, l & 1)
        quad.inputs[l].varyings[2] = 3
    }

    let itf: SoftGpu.Spirv.IBindings = ref binds
    module.runFragmentQuad(entry, itf, ref quad)
    for l in 4
    {
        let out = ref quad.outputs[l]
        Swag.require(colorF(out, 1, 0) == cast(f32, l))
        Swag.require(colorF(out, 1, 1) == cast(f32, l & 1))
        Swag.require(colorF(out, 1, 2) == 0.5)
        Swag.require(colorF(out, 1, 3) == 1.0)
        Swag.require(out.colors[8] == 4)
        Swag.require(out.colors[9] == 2)
        Swag.require(out.colors[10] == 1)
        Swag.require(out.colors[11] == 7)
    }
}
