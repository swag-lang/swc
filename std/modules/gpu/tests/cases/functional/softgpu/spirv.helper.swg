#global namespace SoftGpu.SoftGpuTests
#global #[Swag.StrictSafety]

using Swag, Core

// A lane that is demoted becomes a helper: both forms of the question answer it, its derivatives go on, and it writes
// nothing any more. A lane that starts as a helper is one from the beginning.
#test
{
    var module = loadModule("helper.spv", checked: true)
    var binds  = TestBindings{}
    let seen   = binds.addZeroBuffer(0, 0, 0, 4)
    let x      = [1.0, -2.0, 4.0, 8.0]
    var quad   = Gpu.SoftGpu.Spirv.FragmentQuad{}
    for l in 4
    {
        quad.inputs[l].varyings[0] = bits(x[l])
        quad.inputs[l].helper      = l == 2
    }

    module.runFragmentQuad(unwrap module.entry("main"), ref binds, ref quad)
    requireNoFault(ref module)
    let before = [0.0, 0.0, 1.0, 0.0]
    let after  = [0.0, 1.0, 1.0, 0.0]
    for l in 4
    {
        let out = ref quad.outputs[l]
        Swag.require(colorF(out, 0, 0) == before[l])
        Swag.require(colorF(out, 0, 1) == before[l])
        Swag.require(colorF(out, 0, 2) == after[l])
        Swag.require(colorF(out, 0, 3) == 1)
        Swag.require(out.discarded == (l == 1))
    }

    // Two lanes are left to write.
    Swag.require(binds.word(seen, 0) == 2)
    Swag.require(binds.word(seen, 1) == 2)
}
