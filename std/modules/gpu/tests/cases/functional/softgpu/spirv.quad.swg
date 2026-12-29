#global namespace SoftGpu.SoftGpuTests
#global #[Swag.StrictSafety]

using Swag, Core

// Fine derivatives pair the lanes of a row or a column, coarse ones use the first lane.
#test
{
    let quad = runQuad("deriv.spv", [1.0, 2.0, 4.0, 8.0])
    let dx   = [1.0, 1.0, 4.0, 4.0]
    let dy   = [3.0, 6.0, 3.0, 6.0]
    for l in 4
    {
        let out = ref quad.outputs[l]
        Swag.require(colorF(out, 0, 0) == dx[l])
        Swag.require(colorF(out, 0, 1) == dy[l])
        Swag.require(colorF(out, 0, 2) == dx[l] + dy[l])
        Swag.require(colorF(out, 0, 3) == 1.0)
        Swag.require(colorF(out, 1, 0) == 3.0)
        Swag.require(colorF(out, 1, 1) == dx[l])
        Swag.require(colorF(out, 1, 2) == dy[l])
        Swag.require(colorF(out, 1, 3) == 4.0)
    }
}

// A lane that discards still takes part in the derivatives of the others, which SPIR-V leaves undefined.
#test
{
    let quad = runQuad("disc.spv", [1.0, -2.0, 4.0, 8.0], undefined: true)
    Swag.require(not quad.outputs[0].discarded)
    Swag.require(quad.outputs[1].discarded)
    Swag.require(colorF(quad.outputs[0], 0, 0) == -3.0)
    Swag.require(colorF(quad.outputs[0], 0, 1) == 3.0)
    Swag.require(colorF(quad.outputs[2], 0, 0) == 4.0)
    Swag.require(colorF(quad.outputs[3], 0, 1) == 10.0)
    Swag.require(colorF(quad.outputs[3], 0, 2) == 16.0)
}
