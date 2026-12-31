#global #[Swag.StrictSafety]
#global internal
#global namespace Semantic

using Core

// Finds the functions that can call themselves again through others.
//
// No function sees this alone: two functions that both say `never recurses` can call each other. This is only computed for a
// program with this clause, in a time that follows the number of calls.
struct CallCircles
{
    private circles: Array!{u32}     // Circle of each function of the module, whose number is one of its functions
}

// Holds a function whose calls are being followed.
private struct OpenCall
{
    function: u32
    next:     u32     // The next instruction to look at
}

impl CallCircles
{
    // Tells whether a call from `caller` to `target` can come back to `caller`.
    mtd const contains(caller, target: u32)->bool => caller < .circles.count and .circles[caller] == .circles[target]

    // Reads all the calls of `module` that name their function.
    mtd build(module: *const IrModule)
        where ends .circles
    {
        var order:   Array!{u32}     // When each function was first met, from one
        var lowest:  Array!{u32}     // First function met that each one can come back to
        var pending: Array!{u32}     // Functions whose circle is not known yet
        var open:    Array!{OpenCall}
        let count = module.functions.count
        order.resize(count)
        lowest.resize(count)
        .circles.clear()
        for _ in count
        {
            .circles.add(NoValue)
        }

        var last = 0_u32
        for start in cast(u32, count) where order[start] == 0
        {
            var entered = start
            for
            {
                if entered != NoValue
                {
                    last += 1
                    order[entered]  = last
                    lowest[entered] = last
                    pending.add(entered)
                    open.add(OpenCall{function: entered})
                    entered = NoValue
                }

                let at   = open.backPtr()
                let code = ref module.functions[at.function].code
                while at.next < code.count and entered == NoValue
                {
                    let inst = ref code[at.next]
                    at.next += 1
                    if inst.op != .Call
                    {
                        continue
                    }

                    if order[inst.a] == 0
                    {
                        entered = inst.a
                    }
                    else if .circles[inst.a] == NoValue
                    {
                        lowest[at.function] = Math.min(lowest[at.function], order[inst.a])
                    }
                }

                if entered != NoValue
                {
                    continue
                }

                let function = open.popBack().function
                if lowest[function] == order[function]
                {
                    for
                    {
                        let member = pending.popBack()
                        .circles[member] = function
                        if member == function
                        {
                            break
                        }
                    }
                }

                if open.isEmpty()
                {
                    break
                }

                let caller = open.backPtr().function
                lowest[caller] = Math.min(lowest[caller], lowest[function])
            }
        }
    }
}
