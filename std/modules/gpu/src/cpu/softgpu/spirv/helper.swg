#global #[Swag.StrictSafety]
#global namespace SoftGpu.Spirv

using Swag, Core

// Whether an invocation is a helper: `OpIsHelperInvocationEXT`, and the built-in variable
// `HelperInvocation` once a demotion has changed the answer.

// Returns the variable that holds the built-in `HelperInvocation`, or `NoValue`.
func findHelperVariable(count: u32, heads: [..] const u32, decorations: [..] const Deco)->u32
{
    for id in count
    {
        let deco = findDecoration(heads, decorations, id, .BuiltIn)
        if deco and deco.value == cast(u32, SpvBuiltIn.HelperInvocation)
        {
            return id
        }
    }

    return NoValue
}

impl Decoder
{
    // Emits a demotion, after which a load of `HelperInvocation` reads true.
    mtd emitDemote()
        where ends any Module.code
        where ends any Module.sites
        where ends any Module.template
    {
        .usesDiscard = true
        .op(.Demote)
        let variable = findHelperVariable(cast(u32, .ids.count), .decoHead.toSlice(), .decos.toSlice())
        if variable != NoValue
        {
            let yes = .alloc(1)
            .mod.template[yes] = 1
            .emitCopy(.ids[variable].ptrW1, yes, 1)
        }
    }
}
