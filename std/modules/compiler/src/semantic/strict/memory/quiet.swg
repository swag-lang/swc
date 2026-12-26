#global internal
#global namespace Semantic

using Core

// Functions that run no closure. A function that receives a closure can run it during the call. One whose code only calls functions that it
// names keeps it: a signal that adds a handler, or a list that grows.

// Holds which functions of the module run no closure, by their bodies and by the ones of what they call.
struct QuietCalls
{
    known:   MarkTable        // By function of the module: one when it runs none, two when it can run one
    met:     RegionVisits     // Functions that a search met
    pending: Array!{u32}      // These
}

impl MemoryChecker
{
    // Returns whether no call that a function of the module leads to can run a closure that its caller gave.
    mtd isSilentCall(target: u32)->bool
    {
        let quiet = ref .quiet
        let known = quiet.known.find(target)
        if known != Swag.U64.Max
        {
            return known == 1
        }

        // The answer is kept for the next functions: it is no part of the work of this one, which would then depend on their order.
        let steps = .graph.steps
        defer .graph.steps = steps
        quiet.pending.clear()
        quiet.met.start(.program!.module.functions.count)
        discard quiet.met.add(target)
        quiet.pending.add(target)
        var step = 0_u64
        while step < quiet.pending.count
        {
            let function = quiet.pending[step]
            step += 1
            if not .readCalls(function)
            {
                quiet.known.set(target, 2)
                return false
            }
        }

        for function in quiet.pending
        {
            quiet.known.set(function, 1)
        }

        return true
    }

    // Lists the functions that a body calls. Returns false when it can run a closure itself, or leads to one that is known to.
    //
    // A call through an address runs what nobody knows, unless it asks an allocator. A function of the system can run what the program gave
    // to it before. Who only stores or gives a function runs nothing: what runs it is a call too, which is read here when it is part of
    // the work of this function.
    private mtd readCalls(function: u32)->bool
    {
        let program = unwrap .program
        let quiet   = ref .quiet
        let code    = ref program.module.functions[function].code
        for ref inst, i in code
        {
            switch inst.op
            {
            case .CallIndirect:
                if not asksAllocator(program, function, cast(u32, i))
                {
                    return false
                }

            case .CallHost:
                return false

            case .Call:
                let callee = .signatures!.calledBy(inst)
                if callee != NoValue and (not .canGiveCode(callee) or isReleaseOfClosure(program, callee))
                {
                    continue
                }

                if not canReturn(ref program.module.functions[inst.a])
                {
                    // What stops the program changes nothing for its caller.
                    continue
                }

                let known = quiet.known.find(inst.a)
                if known == 2
                {
                    return false
                }

                if known == Swag.U64.Max and quiet.met.add(inst.a)
                {
                    quiet.pending.add(inst.a)
                }

            default:
                break
            }
        }

        return true
    }

    // Returns whether an argument of a function can lead to a closure, or to an address without a type.
    private mtd canGiveCode(function: u32)->bool
    {
        let program = unwrap .program
        let info    = ref program.functions[function]
        if info.kind != .Normal or info.isClosure
        {
            // It does not list all that it receives: what the compiler writes for the end of a value, or what a closure captured.
            return true
        }

        for ref param in rangeOf(ref program.params, info.firstParam, info.paramCount)
        {
            if .hasCode(param.type) or .types.leadsToUnknown(param.type)
            {
                return true
            }
        }

        return false
    }
}

// Returns whether an instruction calls a method of `Swag.IAllocator`. An allocator belongs to the runtime, whoever writes it.
private func asksAllocator(program: *const Program, function, at: u32)->bool
{
    for ref mark in program.marksOf(function).methods where mark.at == at
    {
        return isOfAllocator(program, mark.function)
    }

    return false
}

// Returns whether a function moves or releases what a closure captured: its calls through an address do not run the closure.
func isReleaseOfClosure(program: *const Program, function: u32)->bool
{
    let info = ref program.functions[function]
    if info.symbol == 0 or not isClosureParam(program, info.receiver)
    {
        return false
    }

    let name = program.names.get(program.symbols[info.symbol].name)
    return name == "opDrop" or name == "opPostMove"
}

// Returns whether the caller of a function can go on after it.
private func canReturn(function: *const IrFunction)->bool
{
    for ref inst in function.code where inst.op == .Return
    {
        return true
    }

    return function.code.isEmpty()
}
