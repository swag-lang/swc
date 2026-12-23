#global namespace SoftGpu.Spirv

using Swag, Core

// Whether an invocation is a helper: `OpIsHelperInvocationEXT`, and the built-in variable
// `HelperInvocation` once a demotion has changed the answer.

impl Decoder
{
    // Returns the variable that holds the built-in `HelperInvocation`, or `NoValue`.
    mtd helperVariable()->u32
    {
        for deco in .decos
        {
            if deco.member == WholeId and
               deco.kind == cast(u32, SpvDeco.BuiltIn) and
               deco.value == cast(u32, SpvBuiltIn.HelperInvocation)
            {
                return deco.target
            }
        }

        return NoValue
    }

    // Emits a demotion, after which a load of `HelperInvocation` reads true.
    mtd emitDemote()
    {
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
