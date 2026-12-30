#global #[Swag.StrictSafety]
#global internal
#global namespace Semantic

using Core

// Tells the errors that only follow from another one.

// Returns whether the code written since `first` calls a function whose own code is wrong.
//
// What the result of such a call is used for says nothing.
func callsFailed(body: *Body, first = 0_u64)->bool
{
    let program = body.program
    var called: Array!{u32}
    for i in first until body.builder.target.code.count
    {
        let inst = ref body.builder.target.code[i]
        if inst.op == .Call and not called.contains(inst.a)
        {
            called.add(inst.a)
        }
    }

    for target in called
    {
        let index = program.owners[target]
        if program.function(index).bodyState == .Waiting and program.quiet == 0
        {
            lowerFunction(program, index)
        }

        if program.function(index).bodyState == .Failed
        {
            return true
        }
    }

    return false
}
