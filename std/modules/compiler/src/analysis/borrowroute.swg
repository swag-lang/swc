#global #[Swag.StrictSafety]
#global internal

using Core

impl BorrowAnalyzer
{
    // Returns the functions that gave an address of what the mark `source` names to `value`, from the first one that
    // received it. The last one is left out, since the message is about what it gave.
    //
    // It is only for a message, and follows the values that one instruction gives.
    mtd routeOf(value: IrValue, source: u32)->Array!{u32}
    {
        const MaxSteps = 32
        let function = unwrap .function
        var route: Array!{u32}
        var next     = value
        for _ in MaxSteps
        {
            var at = NoValue
            for ref inst, i in function.code where inst.dst == next
            {
                at = cast(u32, i)
                break
            }

            if at == NoValue or not .leadsTo(next, source)
            {
                break
            }

            let inst = ref function.code[at]
            if inst.op != .Call
            {
                next = inst.a
                continue
            }

            route.insertAt(0, inst.a)
            next = NoValue
            for i in inst.imm
            {
                let argument = function.arguments[inst.b + i]
                if .leadsTo(argument, source)
                {
                    next = argument
                    break
                }
            }

            if next == NoValue
            {
                break
            }
        }

        if not route.isEmpty()
        {
            discard route.popBack()
        }

        return route
    }

    private mtd leadsTo(value: IrValue, source: u32)->bool
    {
        if value == NoValue or value >= (unwrap .function).values.count
        {
            return false
        }

        for place in .table.placesOf(.factOf(value)) where .holderOf(place.region) == source
        {
            return true
        }

        return false
    }
}
