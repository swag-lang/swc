#global #[Swag.StrictSafety]
#global internal

using Core

// Starts each vector that is written lane by lane from its first lane.
//
// The first lane is written in something: a value that nothing defines, or the vector of the turn before in a loop. When
// every lane of it is written before anything reads them, what it holds is lost. A vector that starts from its first lane
// then only depends on its lanes, and can go out of a loop with them.
struct VectorStarter
{
    private
    {
        reads:   Array!{u32}     // Number of reads of each value
        readers: Array!{u32}     // Instruction of the last read
    }
}

impl VectorStarter
{
    mtd run(function: *IrFunction, definitions: *const Definitions)
        where ends .readers
        where ends .reads
    {
        var hasReads = false
        for ref inst, at in function.code where inst.op == .Insert
        {
            if inst.a != inst.dst or definitions.writes[inst.dst] != 1
            {
                if not hasReads
                {
                    .countReads(function)
                    hasReads = true
                }

                if not .isCovered(function, definitions, cast(u32, at))
                {
                    continue
                }
            }

            inst.op     = .Spread
            inst.a      = inst.b
            inst.b      = NoValue
            inst.detail = 0
        }
    }
}

private impl VectorStarter
{
    mtd countReads(function: *IrFunction)
    {
        reset(ref .reads, function.values.count, 0)
        reset(ref .readers, function.values.count, NoValue)
        for ref inst, at in function.code
        {
            visitReads(function, inst)
            {
                let value = deref operand
                .reads[value]   += 1
                .readers[value] = cast(u32, at)
            }
        }
    }

    // Tells whether the lanes that the insertion at `first` keeps are all written before something reads them.
    mtd const isCovered(function: *const IrFunction, definitions: *const Definitions, first: u32)->bool
    {
        var at      = first
        var written = 0_u32
        let whole   = (1_u32 << laneCount(function.code[first].type)) - 1
        for
        {
            let inst = ref function.code[at]
            written |= 1_u32 << cast(u32, inst.detail)
            if written == whole
            {
                return true
            }

            if definitions.writes[inst.dst] != 1 or .reads[inst.dst] != 1
            {
                return false
            }

            let next   = .readers[inst.dst]
            let reader = ref function.code[next]
            if reader.op != .Insert or reader.a != inst.dst
            {
                return false
            }

            at = next
        }
    }
}
