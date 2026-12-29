#global namespace SoftGpu.SoftGpuTests
#global #[Swag.StrictSafety]

using Swag, Core

// Copies larger than 256 words: one OpCopyMemory of 400 words, and phis that exchange two arrays of 200
// words three times.
#test
{
    var input: [400] u32
    for i in 400
    {
        input[i] = i * 7 + 1
    }

    let got = runWords("large-copy.spv", input, 600)
    for i in 400
    {
        Swag.require(got[i] == input[i])
    }

    for i in 200
    {
        Swag.require(got[400 + i] == input[200 + i])
    }
}

// The scratch memory of a run holds the largest copy of its module: words beyond it would be
// written over the heap, which the results alone do not always show.
#test
{
    var module = loadModule("large-copy.spv", checked: true)
    var binds  = TestBindings{}
    discard binds.addZeroBuffer(0, 0, 0, 400)
    discard binds.addZeroBuffer(0, 1, 0, 600)
    module.runCompute(unwrap module.entry("main"), ref binds, [1, 1, 1])
    Swag.require(module.machine.tmp.count >= 400)
    Swag.require(module.machine.tmpUnset.count >= 400)
}
