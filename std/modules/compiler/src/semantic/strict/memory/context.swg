#global internal
#global namespace Semantic

using Core

// What `Swag.getContext()` shows. The context of a thread stays at least as long as the function that runs, and no longer for sure:
// `System.pushContext` installs one that ends. So its address is one of a variable of the function, which holds nothing: what is read
// in it stays as long as before. Once the function installs a context itself, the address shows that one, until it installs another.

// Calls that install a context after which each one has no bit of its own in a set of [[Compiler.Semantic.MemoryChecker.installed]].
private const MaxInstalls = 63_u64

// The bit of a set for the context that the function was entered with.
private const EnteredContext = 1_u64

impl MemoryChecker
{
    // Finds, for each call that returns the context, which ones can be current there.
    private mtd readContexts()
    {
        let code = unwrap .code
        .installs.clear()
        for i in code.code.count where .callees[i] != NoValue and .signatures!.of(.callees[i]).context == .Installs
        {
            .installs.add(cast(u32, i))
        }

        if .installs.isEmpty()
        {
            return
        }

        // Sets at the start of each block, which grow until no path adds to them.
        var entered: Array!{u64}
        entered.resize(code.blocks.count)
        entered[0] = EnteredContext
        reset(ref .installed, code.code.count, 0_u64)

        var isChanged = true
        while isChanged
        {
            isChanged = false
            for ref block, b in code.blocks
            {
                var current = entered[b]
                var next    = 0_u64
                while next < .installs.count and .installs[next] < block.first
                {
                    next += 1
                }

                for at in block.first until block.first + block.count
                {
                    .installed[at] = current
                    if next < .installs.count and .installs[next] == at
                    {
                        next   += 1
                        current = 1_u64 << Math.min(next, MaxInstalls)
                    }
                }

                let after = successorsOf(ref code.code[block.first + block.count - 1])
                for successor in [after.first, after.second] where successor != NoValue
                {
                    if entered[successor] | current != entered[successor]
                    {
                        entered[successor] |= current
                        isChanged           = true
                    }
                }
            }
        }
    }

    // Binds the result of a call that returns the context to each one that can be current there.
    private mtd bindContext(at: u32, inst: *const IrInst)
    {
        if inst.dst == NoValue
        {
            return
        }

        let current = .installs.isEmpty() ? EnteredContext : .installed[at]
        if current & EnteredContext
        {
            .bind(inst.dst, .enteredContext(.callees[at]), 0)
        }

        for install, i in .installs where current & 1_u64 << Math.min(cast(u64, i) + 1, MaxInstalls)
        {
            let call  = ref .code!.code[install]
            let value = .code.arguments[call.b + cast(u32, call.imm) - 1]
            if .isAddress(value)
            {
                .bind(inst.dst, .regionOf[value], .shiftOf[value])
            }
        }
    }

    // Returns the region of the context that the function was entered with. It is after those of the variables.
    private mtd enteredContext(getter: u32)->u32
        where ends .graph.regions
    {
        if .contextRegion == NoValue
        {
            let type = .types.targetOf(.program!.functions[getter].returnType)
            .contextRegion = .graph.add(.Local, cast(u32, .code!.slots.count), type)
            .slotRegion.add(.contextRegion)
            .slotName.add(0)
        }

        return .contextRegion
    }

    // Returns whether a region is the one of the context that the function was entered with.
    private mtd const isEnteredContext(region: u32)->bool => .contextRegion != NoValue and .graph.find(region) == .graph.find(.contextRegion)

    // Refuses to keep that context: the function can have been entered with one that ends.
    private mtd reportContext(at: u32)
    {
        .report(.StrictErrEscapingView, at, {"type", String.from("Swag.Context")})
    }
}
