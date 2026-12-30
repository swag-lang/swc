#global internal

using Core

// Tells what the functions of a module do with the addresses that they receive.
//
// A variable whose address is given to a function that does not keep it is only accessed by that call.
// Only the first parameters are described; the others can do anything.
struct ParameterUses
{
    uses: Array!{ParameterUse}

    private
    {
        links:     Array!{ParameterLink}
        firstLink: Array!{u32}     // Links of each function
    }
}

// What a function does with its first parameters, one bit for each.
struct ParameterUse
{
    kept:    u64 = Swag.U64.Max     // The address goes where something can find it after the call
    read:    u64 = Swag.U64.Max     // The memory there is read
    written: u64 = Swag.U64.Max     // The memory there is written
}

// A parameter that a function gives to another one.
private struct ParameterLink
{
    callee: u32
    from:   u64     // Bits of the parameters of the caller
    into:   u32     // Parameter of the callee
}

// Reads what a function does with its parameters, and keeps its memory from one function to the next.
struct ParameterFinder
{
    private
    {
        origins: Array!{u64}     // Parameters that each value can be an address from
        links:   Array!{ParameterLink}
        use:     ParameterUse
    }
}

private const MaxDescribed = 64_u32

impl ParameterUses
{
    // Reads every function of `module`, with at most `workers` threads.
    mtd find(module: *const IrModule, workers: u32)
        where ends .firstLink
        where ends .links
        where ends .uses
    {
        let count = module.functions.count
        var parts: Array!{Array!{ParameterLink}}
        parts.resize((count + GroupSize - 1) / GroupSize)
        .uses.resize(count)
        .firstLink.clear()
        .firstLink.resize(count + 1)
        forEachGroup(count, workers, func|me, module, ref parts|(start, end: u64)
        {
            var finder: ParameterFinder
            for i in start until end
            {
                me.firstLink[i] = cast(u32, finder.links.count)
                finder.run(ref module.functions[i])
                me.uses[i] = finder.use
            }

            parts[start / GroupSize] = #move finder.links
        })

        .links.clear()
        for ref part, group in parts
        {
            for i in group * GroupSize until Math.min((group + 1) * GroupSize, count)
            {
                .firstLink[i] += cast(u32, .links.count)
            }

            .links.add(part.toSlice())
        }

        .firstLink[count] = cast(u32, .links.count)
        .spread()
    }

    // Makes room for the functions of `module`, about which nothing is known yet.
    mtd start(module: *const IrModule)
        where ends .uses
    {
        .uses.clear()
        .uses.resize(module.functions.count)
    }

    // Reads the final code of function `index`. The functions of other cycles that it calls were read before it.
    mtd describe(function: *const IrFunction, index: u32, links: *const CallOrder, finder: *ParameterFinder)
        where ends finder.links
        where ends finder.origins
    {
        finder.links.clear()
        finder.run(function)
        for link in finder.links
        {
            let isKnown = links.cycleOf[link.callee] != links.cycleOf[index]
            let callee  = isKnown ? .uses[link.callee] : ParameterUse{}
            let bit     = 1_u64 << link.into
            finder.use.kept    |= callee.kept & bit ? link.from : 0
            finder.use.read    |= callee.read & bit ? link.from : 0
            finder.use.written |= callee.written & bit ? link.from : 0
        }

        .uses[index] = finder.use
    }

    // A function does what those that it gives its parameters to do.
    private mtd spread()
    {
        var changed = true
        while changed
        {
            changed = false
            for ref use, i in .uses
            {
                for at in .firstLink[i] until .firstLink[i + 1]
                {
                    let link   = .links[at]
                    let callee = .uses[link.callee]
                    let bit    = 1_u64 << link.into
                    let was    = use
                    use.kept    |= callee.kept & bit ? link.from : 0
                    use.read    |= callee.read & bit ? link.from : 0
                    use.written |= callee.written & bit ? link.from : 0
                    changed     = changed or
                                  use.kept != was.kept or
                                  use.read != was.read or
                                  use.written != was.written
                }
            }
        }
    }

    // Returns what a call does with the address that it gives as argument `index`.
    #[Swag.Inline]
    mtd const ofArgument(inst: *const IrInst, index: u64)->struct {isKept, isRead, isWritten: bool}
    {
        if inst.op != .Call or index >= MaxDescribed
        {
            return {true, true, true}
        }

        let use = ref .uses[inst.a]
        let bit = 1_u64 << index
        return {use.kept & bit != 0, use.read & bit != 0, use.written & bit != 0}
    }
}

private impl ParameterFinder
{
    mtd run(function: *const IrFunction)
    {
        .use = {}
        if function.code.isEmpty() or function.isReplaced
        {
            return
        }

        .use = {0, 0, 0}
        if not .findOrigins(function)
        {
            return
        }

        for ref inst in function.code
        {
            .visit(function, inst)
        }
    }

    // Finds the parameters that each value can lead to, and returns false when none of them can be an address.
    //
    // Any value that is computed from an address can lead to it.
    mtd findOrigins(function: *const IrFunction)->bool
    {
        var hasAddress = false
        for i in Math.min(function.paramCount, MaxDescribed) where function.values[i] == .I64
        {
            hasAddress = true
            break
        }

        if not hasAddress
        {
            return false
        }

        reset(ref .origins, function.values.count, 0)
        for i in Math.min(function.paramCount, MaxDescribed) where function.values[i] == .I64
        {
            .origins[i] = 1_u64 << i
        }

        var changed = true
        while changed
        {
            changed = false
            for ref inst in function.code where writesValue(inst)
            {
                let origin = originOf(ref .origins, inst)
                if origin & ~.origins[inst.dst]
                {
                    .origins[inst.dst] |= origin
                    changed = true
                }
            }
        }

        return true
    }

    mtd visit(function: *const IrFunction, inst: *const IrInst)
    {
        let traits = traitsOf(inst)
        let a      = traits & .ReadsA ? originOf(ref .origins, inst.a) : 0
        let b      = traits & .ReadsB ? originOf(ref .origins, inst.b) : 0
        switch inst.op
        {
        case .Load:
            .use.read |= a

        case .Store:
            .use.written |= a
            .use.kept    |= b

        case .MemCopy:
            .use.written |= a
            .use.read    |= b

        case .MemZero:
            .use.written |= a

        case .MemEqual:
            .use.read |= a | b

        case .Call:
            for value, i in rangeOf(ref function.arguments, inst.b, inst.imm) where .origins[value]
            {
                if i >= MaxDescribed
                {
                    .use.kept |= .origins[value]
                }
                else
                {
                    .links.add({inst.a, .origins[value], cast(u32, i)})
                }
            }

        case .Prefetch, .Branch:
            break

        default:
            if not isComputed(inst)
            {
                var all = a | b
                all |= traits & .ReadsImm ? originOf(ref .origins, cast(u32, inst.imm)) : 0
                if traits & .ReadsList
                {
                    for value in rangeOf(ref function.arguments, inst.b, inst.imm)
                    {
                        all |= .origins[value]
                    }
                }

                .use.kept    |= all
                .use.read    |= all
                .use.written |= all
            }
        }
    }
}

// Tells whether `inst` only computes a value, without an access to memory.
#[Swag.Inline]
func isComputed(inst: *const IrInst)->bool => not (traitsOf(inst.op) & (.LoadsMemory | .Effect))

// Returns the bits of `origins` that the operands of `inst` have, when its result can tell an address from them.
private func originOf(origins: *const Array!{u64}, inst: *const IrInst)->u64
{
    let traits = traitsOf(inst.op)
    if not isComputed(inst) or traits & .Compares
    {
        return 0
    }

    var result = 0_u64
    result |= traits & .ReadsA ? originOf(origins, inst.a) : 0
    result |= traits & .ReadsB ? originOf(origins, inst.b) : 0
    result |= traits & .ReadsImm ? originOf(origins, cast(u32, inst.imm)) : 0
    return result
}

// Some operations on vectors leave an operand out.
#[Swag.Inline]
private func originOf(origins: *const Array!{u64}, value: u32)->u64 => value == NoValue ? 0 : origins[value]
