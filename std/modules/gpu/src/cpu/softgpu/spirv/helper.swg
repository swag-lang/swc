#global #[Swag.StrictSafety]
#global namespace SoftGpu.Spirv

using Swag, Core

// Whether an invocation is a helper: `OpIsHelperInvocationEXT`, and the built-in variable
// `HelperInvocation` once a demotion has changed the answer.

impl Decoder
{
    // Returns the variable that holds the built-in `HelperInvocation`, or `NoValue`.
    mtd helperVariable()->u32
    {
        for id in cast(u32, .ids.count) where .decoValue(id, .BuiltIn, NoValue) == cast(u32, SpvBuiltIn.HelperInvocation)
        {
            return id
        }

        return NoValue
    }

    // Emits a demotion, after which a load of `HelperInvocation` reads true.
    mtd emitDemote()
        where ends any Module.code
        where ends any Module.sites
        where ends any Module.template
    {
        .usesDiscard = true
        .op(.Demote)
        let variable = .helperVariable()
        if variable != NoValue
        {
            let yes = .alloc(1)
            .mod.template[yes] = 1
            .emitCopy(.ids[variable].ptrW1, yes, 1)
        }
    }
}
