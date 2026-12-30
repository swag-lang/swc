#global #[Swag.StrictSafety]
#global namespace SoftGpu.SoftGpuTests

using Swag, Core, Gpu.SoftGpu.Spirv

// A later overlap refuses the whole rewrite. Copying an overlapping word to itself is safe.
#test
{
    var module: Gpu.SoftGpu.Spirv.Module
    let copy   = cast(u32, Ins.Copy1)
    let before = [copy, 8, 2, copy, 9, 4]
    module.code.add(before)

    var ids: Array!{IdInfo}
    ids.add({slot: 8, defPos: 0, defEnd: 6, defCopies: true})
    var decoder = Decoder{words: before, mod: ref module, ids: #move ids}

    let refused = decoder.retargetDefinition(0, 4, 2)
    Swag.require(not refused)
    requireWords(module.code.toSlice(), before)

    let accepted = decoder.retargetDefinition(0, 3, 2)
    Swag.require(accepted)
    requireWords(module.code.toSlice(), [copy, 3, 2, copy, 4, 4])
}
